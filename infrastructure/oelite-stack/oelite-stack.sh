#!/bin/bash
# OElite Shared Local Infrastructure Manager
# Single entrypoint for managing the shared stack on this machine.
# Usage: ./oelite-stack.sh {up|down|init|health|status|logs|clean}
set -e

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR"

cmd="${1:-help}"

# Parse global flags (must come before subcommands)
WITH_UI=1
shift_extra_args() {
  shift
}
for arg in "$@"; do
  case "$arg" in
    --no-ui)  WITH_UI=0 ;;
  esac
done

# Generate the keyfile for MongoDB if not present
ensure_keyfile() {
  if [ ! -f .mongo.key ]; then
    # Fail-closed containment (#183 validation incident): a missing keyfile in
    # a directory whose shared containers already exist would produce a NEW
    # keyfile and silently alter the cluster's internal auth. Refuse instead.
    if docker ps -a --format '{{.Names}}' 2>/dev/null | grep -qx 'oelite-mongos'; then
      echo "ERROR: .mongo.key is missing but the shared stack containers already exist." >&2
      echo "Generating a new keyfile would recreate the cluster with different" >&2
      echo "credential material. Restore the canonical keyfile from the main" >&2
      echo "checkout; do not create a new one." >&2
      return 1
    fi
    echo "[keyfile] Generating MongoDB cluster keyfile..."
    openssl rand -base64 756 > .mongo.key
    chmod 400 .mongo.key
  fi
}

# Ensure .env exists with random credentials (first run only)
ensure_secrets() {
  if [ ! -f .env ] || [ ! -s .env ]; then
    # Fail-closed containment (#183 validation incident): generating a fresh
    # .env while the shared containers already exist recreates them with NEW
    # random credentials and invalidates every consumer's rotated credentials.
    if docker ps -a --format '{{.Names}}' 2>/dev/null | grep -qx 'oelite-mongos'; then
      echo "ERROR: .env is missing but the shared stack containers already exist." >&2
      echo "Generating new credentials would recreate them with different secrets" >&2
      echo "and break every consumer. Restore the canonical .env (e.g. from the" >&2
      echo "main checkout) instead of creating a new one." >&2
      return 1
    fi
    echo "[secrets] Generating .env with random credentials..."
    ./scripts/generate-secrets.sh
  fi
}

# Build compose profile args (UIs are opt-in via --profile ui)
compose_profile_args() {
  if [ "$WITH_UI" -eq 1 ]; then
    echo "--profile ui"
  fi
}

# Wait (read-only polling) for one MongoDB init one-shot container to finish.
# Never attaches, never stops anything: an operator interrupt during a wait
# cannot take down a running project container (issue #183). Fails closed on a
# non-zero exit code, an unexpected state, a missing container, or a timeout.
wait_init_job() {
  local name="$1" timeout="${2:-300}" interval=2
  local waited=0 state exit_code
  while :; do
    if state="$(docker inspect -f '{{.State.Status}}' "$name" 2>/dev/null)"; then
      case "$state" in
        exited|dead)
          exit_code="$(docker inspect -f '{{.State.ExitCode}}' "$name" 2>/dev/null || echo 1)"
          if [ "$exit_code" = "0" ]; then
            echo "[init] $name completed OK"
            return 0
          fi
          echo "ERROR: init job $name exited with code $exit_code (fail closed)." >&2
          docker logs --tail 20 "$name" >&2 2>/dev/null || true
          return 1
          ;;
        running|created)
          ;;
        *)
          echo "ERROR: init job $name is in unexpected state '$state' (fail closed)." >&2
          return 1
          ;;
      esac
    else
      echo "ERROR: init job container $name not found — the detached init start did not create it (fail closed)." >&2
      return 1
    fi
    if [ "$waited" -ge "$timeout" ]; then
      echo "ERROR: init job $name did not complete within ${timeout}s (fail closed)." >&2
      return 1
    fi
    sleep "$interval"
    waited=$((waited + interval))
  done
}

# ---------------------------------------------------------------------------
# Canonical-checkout guard (#183 validation incident, 2026-11-26).
# A linked git worktree shares this directory's Docker Compose project name but
# does NOT carry the gitignored .env / .mongo.key. Running a stack-mutating
# command from a worktree therefore generated fresh random credentials and
# recreated EVERY shared container with them — silently invalidating the live
# stack's rotated credentials and breaking all consumers. Refuse up front;
# read-only commands (health/status/logs) remain allowed anywhere.
# ---------------------------------------------------------------------------
canonical_checkout_guard() {
  local git_dir common_dir
  git_dir="$(git rev-parse --git-dir 2>/dev/null)" || return 0
  common_dir="$(git rev-parse --git-common-dir 2>/dev/null)" || return 0
  [ -n "$git_dir" ] && [ -n "$common_dir" ] || return 0
  if [ "$(cd "$git_dir" 2>/dev/null && pwd -P)" != "$(cd "$common_dir" 2>/dev/null && pwd -P)" ]; then
    echo "ERROR: refusing to run '$cmd' from a git worktree." >&2
    echo "The shared stack is a single Docker Compose project; a worktree has no" >&2
    echo "gitignored .env/.mongo.key, so running this here would regenerate" >&2
    echo "credentials and recreate the shared containers, breaking the live stack." >&2
    echo "Run it from the canonical checkout instead:" >&2
    echo "  (cd <main-checkout>/infrastructure/oelite-stack && ./oelite-stack.sh $cmd ...)" >&2
    exit 1
  fi
}

case "$cmd" in
  up|down|clean|secrets|repair-rabbitmq|mongo-auth)
    canonical_checkout_guard
    ;;
  init)
    # Dry-run is non-mutating and allowed anywhere; a real init is not.
    case " $* " in
      *" --dry-run "*|*" -d "*) ;;
      *) canonical_checkout_guard ;;
    esac
    ;;
esac

case "$cmd" in
  egress-deny)
    shift
    if [ -z "${1:-}" ]; then
      echo "Usage: $0 egress-deny {on|off|status|verify-clean} <container> [fqdn]"
      echo "Test-only egress deny harness (issue #222): blocks an fqdn INSIDE a named"
      echo "container's network namespace. Never touches host /etc/hosts, host firewall,"
      echo "or any other container — zero blast radius outside the named test container."
      exit 1
    fi
    ./scripts/egress-deny.sh "$@"
    ;;

  up)
    ensure_keyfile
    ensure_secrets
    echo "Starting OElite shared infrastructure..."
    docker compose -f docker-compose.shared.yml $(compose_profile_args) up -d
    echo ""
    echo "Waiting for health checks..."
    sleep 30
    ./scripts/health-check.sh || true
    echo ""
    if [ "$WITH_UI" -eq 1 ]; then
      echo "Run './oelite-stack.sh up --no-ui' to skip debug UIs (saves 1.75 GiB RAM)."
    else
      echo "Run './oelite-stack.sh up' to include debug UIs."
    fi
    echo "Run './oelite-stack.sh init' to initialize MongoDB sharding and per-project DBs."
    ;;

  init)
    # Issue #182: --dry-run|-d rehearses the init plan without executing or
    # mutating anything (fail-closed pre-window gate for rotation runbooks).
    DRY_RUN=0
    shift
    while [ $# -gt 0 ]; do
      case "$1" in
        --dry-run|-d) DRY_RUN=1 ;;
        *)
          echo "ERROR: unknown init flag: $1 (supported: --dry-run | -d)" >&2
          exit 2
          ;;
      esac
      shift
    done
    if [ "$DRY_RUN" -eq 1 ]; then
      # Value-free: names/commands only, never env or credential material.
      # Deliberately BEFORE ensure_keyfile/ensure_secrets so a rehearsal cannot
      # create .mongo.key or .env (nothing is mutated at all, per #182 AC-2).
      echo "[dry-run] init plan — nothing is executed, nothing is mutated:"
      echo "[dry-run]   1. docker compose -f docker-compose.shared.yml --profile init up -d"
      echo "[dry-run]      then wait (in order) for: csrs-init -> shard-init -> add-shard-init"
      echo "[dry-run]   2. ./scripts/init-clickhouse-users.sh   (fail-closed: non-zero exit aborts init)"
      echo "[dry-run]   3. no container is stopped; no volume or credential material is touched"
      exit 0
    fi
    ensure_keyfile
    ensure_secrets
    echo "Running one-time init (MongoDB CSRS → shard → add-shard)..."
    # Issue #183: start DETACHED. The previous attached `up` never returned on a
    # live stack (silently skipping ClickHouse verification) and interrupting it
    # stopped every running project container. The explicit waits below keep an
    # interrupt scoped to the init polling only.
    # Issue #183 AC-3: never let an operator interrupt during the detached start
    # propagate to the compose client — SIGINT/SIGTERM to an attached `up` is
    # what stopped every project container in the incident. The detached start
    # is fast and idempotent; the trap keeps an interrupt scoped to the
    # calling shell instead of the containers.
    ( trap '' INT TERM HUP; docker compose -f docker-compose.shared.yml --profile init up -d )
    # Wait for the MongoDB sharding one-shots IN ORDER, each gated on the
    # previous one's successful completion; fail closed on error or timeout.
    wait_init_job oelite-csrs-init
    wait_init_job oelite-shard-init
    wait_init_job oelite-add-shard-init
    echo ""
    # Issue #183: run unconditionally and fail closed with a printed reason —
    # never a silent skip of ClickHouse credential provisioning/verification.
    if ! ./scripts/init-clickhouse-users.sh; then
      echo "" >&2
      echo "ERROR: ClickHouse user provisioning/verification FAILED (non-zero exit)." >&2
      echo "Init aborts here: the admin credential is NOT verified and project users" >&2
      echo "may be unprovisioned. Resolve the reported cause, then re-run" >&2
      echo "'./oelite-stack.sh init'." >&2
      exit 1
    fi
    echo ""
    echo "Init complete. Run './oelite-stack.sh health' to verify."
    echo ""
    echo "Per-project databases/vhosts/buckets are created by each project during onboarding."
    echo "See scripts/init-per-project-dbs.sh, init-rabbitmq.sh, and init-minio.sh."
    echo "If a project's RabbitMQ auth fails (ACCESS_REFUSED), repair it with:"
    echo "  ./oelite-stack.sh repair-rabbitmq <project-slug>"
    echo "The repair requires RABBITMQ_PROJECT_PASSWORD in the stack .env —"
    echo "no default password is constructed (fail-closed; #186)."
    ;;

  repair-rabbitmq)
    if [ ! -f .env ] || [ ! -s .env ]; then
      echo "ERROR: stack .env not found in $(pwd). Run './oelite-stack.sh up' first —" >&2
      echo "the broker's superuser is seeded from it and the repair needs those credentials." >&2
      exit 1
    fi
    shift
    if [ -z "${1:-}" ]; then
      echo "Usage: ./oelite-stack.sh repair-rabbitmq <project-slug>   e.g. ./oelite-stack.sh repair-rabbitmq hermes" >&2
      exit 1
    fi
    echo "Repairing RabbitMQ vhost/user/permissions for project: $1"
    echo "(Idempotent — recreates the vhost, re-syncs the per-project user password"
    echo " to the stack .env RABBITMQ_PROJECT_PASSWORD value, and re-grants vhost"
    echo " permissions. Fails closed when RABBITMQ_PROJECT_PASSWORD is absent.)"
    echo ""
    # Read ONLY the required names from the stack .env with anchored,
    # single-name reads; the whole file is not sourced and no value is ever
    # printed. Absent/empty names are reported by NAME only (fail-closed, #186).
    env_read() {
      grep -E "^$1=" ./.env | head -n 1 | cut -d= -f2-
    }
    RABBITMQ_DEFAULT_USER="$(env_read RABBITMQ_DEFAULT_USER)"
    RABBITMQ_DEFAULT_PASS="$(env_read RABBITMQ_DEFAULT_PASS)"
    RABBITMQ_PROJECT_PASSWORD="$(env_read RABBITMQ_PROJECT_PASSWORD)"
    export RABBITMQ_DEFAULT_USER RABBITMQ_DEFAULT_PASS RABBITMQ_PROJECT_PASSWORD
    if [ -z "$RABBITMQ_DEFAULT_USER" ]; then
      echo "ERROR: RABBITMQ_DEFAULT_USER is required in the stack .env (no default is constructed; #186)" >&2
      exit 1
    fi
    if [ -z "$RABBITMQ_DEFAULT_PASS" ]; then
      echo "ERROR: RABBITMQ_DEFAULT_PASS is required in the stack .env (no default is constructed; #186)" >&2
      exit 1
    fi
    if [ -z "$RABBITMQ_PROJECT_PASSWORD" ]; then
      echo "ERROR: RABBITMQ_PROJECT_PASSWORD is required in the stack .env (no default is constructed; #186)" >&2
      exit 1
    fi
    RABBIT_HOST="${RABBIT_HOST:-localhost}" ./scripts/init-rabbitmq.sh "$1"
    echo "Repair complete. Re-authentication as oelite_$1 should now succeed."
    ;;

  down)
    echo "Stopping OElite shared infrastructure (preserves volumes)..."
    docker compose -f docker-compose.shared.yml down
    ;;

  mongo-auth)
    # Dedicated authorization-enabled MongoDB (port 27100, profile mongo-auth).
    # Canonical-checkout guard already ran above.
    shift
    action="${1:-up}"
    case "$action" in
      up)
        ensure_secrets
        echo "Starting dedicated authorization-enabled MongoDB (oelite-mongo-auth, port 27100)..."
        echo "(Opt-in profile — the sharded cluster on 27017 is not touched.)"
        docker compose -f docker-compose.shared.yml --profile mongo-auth up -d oelite-mongo-auth
        echo "Waiting for authorization-enabled health check..."
        waited=0
        while :; do
          status="$(docker inspect -f '{{if .State.Health}}{{.State.Health.Status}}{{else}}{{.State.Status}}{{end}}' oelite-mongo-auth 2>/dev/null || echo missing)"
          [ "$status" = "healthy" ] && break
          if [ "$status" = "missing" ] || [ "$status" = "exited" ] || [ "$status" = "dead" ]; then
            echo "ERROR: oelite-mongo-auth did not start (state: $status, fail closed)." >&2
            docker logs --tail 30 oelite-mongo-auth >&2 2>/dev/null || true
            exit 1
          fi
          if [ "$waited" -ge 180 ]; then
            echo "ERROR: oelite-mongo-auth did not become healthy within 180s (fail closed)." >&2
            exit 1
          fi
          sleep 2
          waited=$((waited + 2))
        done
        ./tests/test-mongo-auth.sh
        echo ""
        echo "Admin URI shape (value from .env — never printed here):"
        echo "  mongodb://<MONGO_ROOT_USER>:<MONGO_ROOT_PASSWORD>@localhost:27100/?authSource=admin"
        echo "Test DB: apex_it   |   authSource: admin   |   port: 27100"
        echo "Export the real value for the Apex least-privilege test:"
        echo "  export APEX_TEST_MONGODB_ADMIN_CONNECTION_STRING='mongodb://<root-user>:<root-pass>@localhost:27100/?authSource=admin'"
        ;;
      down)
        docker compose -f docker-compose.shared.yml --profile mongo-auth rm -sf oelite-mongo-auth mongo-auth-keyfile
        echo "Stopped oelite-mongo-auth (named volume oelite-mongo-auth-data preserved)."
        ;;
      status)
        docker compose -f docker-compose.shared.yml --profile mongo-auth ps oelite-mongo-auth mongo-auth-keyfile
        ;;
      env)
        echo "Admin URI shape (replace placeholders from the stack .env):"
        echo "  mongodb://<MONGO_ROOT_USER>:<MONGO_ROOT_PASSWORD>@localhost:27100/?authSource=admin"
        echo "Test DB: apex_it   |   authSource: admin   |   port: 27100"
        ;;
      *)
        echo "Usage: ./oelite-stack.sh mongo-auth {up|down|status|env}" >&2
        exit 2
        ;;
    esac
    ;;

  clean)
    echo "WARNING: This will DELETE all OElite data volumes."
    echo "Your .env and .mongo.key credentials are preserved (gitignored)."
    read -p "Type 'yes' to continue: " confirm
    if [ "$confirm" = "yes" ]; then
      docker compose -f docker-compose.shared.yml down -v
      echo "Cleaned."
    else
      echo "Aborted."
    fi
    ;;

  health)
    ./scripts/health-check.sh
    ;;

  secrets)
    echo "[stack] 'secrets' delegates to generate-secrets.sh --rotate, which"
    echo "[stack] refuses to silently rotate OPENSEARCH_PASSWORD and prints the"
    echo "[stack] live-rotation runbook instead (#136/#137). Follow the printed"
    echo "[stack] runbook; a bare restart does NOT pick up .env changes for the"
    echo "[stack] first-init-only seeded OpenSearch admin."
    ./scripts/generate-secrets.sh --rotate
    ;;

  status)
    docker compose -f docker-compose.shared.yml ps
    ;;

  logs)
    docker compose -f docker-compose.shared.yml logs -f "${2:-}"
    ;;

  cluster)
    ENV_NAME="${2:-}"
    ACTION="${3:-}"
    if [ -z "$ENV_NAME" ]; then
      echo "Usage: ./oelite-stack.sh cluster <ENV> [kubectl|health|audit|kubeconfig-path] [args...]"
      echo ""
      echo "Available environments:"
      for d in clusters/*/; do
        env_name="$(basename "$d")"
        echo "  - $env_name"
      done
      exit 1
    fi
    KC_DIR="clusters/$ENV_NAME/kubeconfig"
    if [ ! -d "$KC_DIR" ]; then
      echo "[ERR] No kubeconfig dir for env '$ENV_NAME' (expected $KC_DIR/). Available: "
      ls -1 clusters/ 2>/dev/null | sed 's/^/  - /'
      exit 1
    fi
    # Resolve the single kubeconfig file (any name) inside the kubeconfig/ dir.
    KC_FILE=""
    count=0
    for f in "$KC_DIR"/*; do
      # Skip dotfiles and .DS_Store
      [ -e "$f" ] || continue
      base="$(basename "$f")"
      case "$base" in .*) continue ;; esac
      [ -f "$f" ] || continue
      KC_FILE="$f"
      count=$((count+1))
    done
    if [ "$count" -eq 0 ]; then
      echo "[ERR] No kubeconfig found in $KC_DIR/"
      exit 1
    fi
    if [ "$count" -gt 1 ]; then
      echo "[WARN] Multiple kubeconfig files in $KC_DIR/; using first ($KC_FILE)."
      echo "       Standard: exactly ONE kubeconfig per environment."
      ls -1 "$KC_DIR" | grep -v '^\.'
    fi
    export KUBECONFIG="$(pwd)/$KC_FILE"

    case "$ACTION" in
      kubectl|run|"")
        # Either 'kubectl' subcommand or run the action itself as kubectl args
        if [ "$ACTION" = "kubectl" ] || [ -z "$ACTION" ]; then
          kubectl "${@:4}" 2>/dev/null || exec kubectl "${@:4}"
        else
          # Treat ACTION as first kubectl arg: e.g. `cluster UAT get pods`
          kubectl "$ACTION" "${@:4}" 2>/dev/null || exec kubectl "$ACTION" "${@:4}"
        fi
        ;;
      health)
        echo "=== Cluster: $ENV_NAME ($KUBECONFIG) ==="
        echo "--- Nodes ---"
        kubectl get nodes -o wide
        echo "--- All Pods (non-Completed) ---"
        kubectl get pods -A -o custom-columns='NS:.metadata.namespace,NAME:.metadata.name,READY:.status.containerStatuses[*].ready,STATUS:.status.phase,RESTARTS:.status.containerStatuses[*].restarts,AGE:.metadata.creationTimestamp' 2>/dev/null | head -60
        echo "--- OElite infra Pods (statefulset: mongo/clickhouse/opensearch/rabbitmq/kafka/redis) ---"
        kubectl get pods -A -o wide | grep -Ei 'mongo|clickhouse|kafka|opensearch|rabbit|redis|zookeeper' || echo "(none found)"
        echo "--- Non-Ready / Error Pods ---"
        kubectl get pods -A --no-headers 2>/dev/null | awk '$4!="Running" && $4!="Completed" && $4!="" {print}' | head -20 || true
        ;;
      audit)
        echo "=== Resource audit: $ENV_NAME ==="
        echo "--- Node Allocatable / Requests ---"
        kubectl top nodes 2>/dev/null || kubectl describe nodes | grep -A 8 "Allocated resources"
        echo "--- Top Pods (default ns infra) ---"
        kubectl top pods -n default 2>/dev/null | head -30 || echo "(metrics-server unavailable or no metrics)"
        echo "--- Per-namespace CPU/Mem requests ---"
        for ns in default cert-manager ingress-nginx metallb-system; do
          kubectl get pods -n "$ns" -o json 2>/dev/null \
            | jq -r '.items[] | select(.spec.containers) | .metadata.name as $n | .spec.containers[] | [.name, (.resources.requests.cpu // "-"), (.resources.requests.memory // "-"), (.resources.limits.memory // "-")] | @tsv' 2>/dev/null \
            | awk -v ns="$ns" 'BEGIN{cpu=0;mem=0} {cpu+=$2; mem+=$3} END{if(NR>0) print ns": "NR" pods"}'
        done
        ;;
      kubeconfig-path)
        echo "$KUBECONFIG"
        ;;
      *)
        echo "Unknown cluster action '$ACTION'. Use: kubectl|health|audit|kubeconfig-path"
        exit 1
        ;;
    esac
    ;;

  help|*)
    cat <<EOF
OElite Shared Local Infrastructure Manager

Usage:
  ./oelite-stack.sh up        Start all services (generates .env if missing)
  ./oelite-stack.sh init      Initialize DBs, users, vhosts, buckets (read-only-safe)
                              Add --dry-run (or -d) to print the plan without executing
  ./oelite-stack.sh repair-rabbitmq <project-slug>
                              Idempotently repair a project's RabbitMQ vhost, user,
                              and permissions (fixes ACCESS_REFUSED after drift)
  ./oelite-stack.sh mongo-auth {up|down|status|env}
                              Dedicated authorization-enabled MongoDB on port
                              27100 (least-privilege integration tests; opt-in
                              profile, does not touch the sharded cluster)
  ./oelite-stack.sh down      Stop all services (preserves volumes)
  ./oelite-stack.sh health    Run health checks against all services
  ./oelite-stack.sh status    Show running containers
  ./oelite-stack.sh logs      Tail logs (optionally: ./oelite-stack.sh logs oelite-mongos)
   ./oelite-stack.sh secrets   Rotate all credentials (regenerates .env)
   ./oelite-stack.sh clean     DELETE all data volumes (.env/.mongo.key preserved)

Remote K8s cluster helpers (per-environment, gitignored under clusters/):
  ./oelite-stack.sh cluster list                 List available environments
  ./oelite-stack.sh cluster UAT kubectl get pods  Connect to UAT and run arbitrary kubectl
  ./oelite-stack.sh cluster UAT health            Summary health of UAT oelite infrastructure
  ./oelite-stack.sh cluster UAT audit             Resource audit of UAT nodes + infra pods
  ./oelite-stack.sh cluster UAT kubeconfig-path   Print resolved KUBECONFIG for UAT

  (env names: UAT, Production, ... — see clusters/<ENV>/kubeconfig/)

First-time setup:
  ./oelite-stack.sh up
  ./oelite-stack.sh init

Secrets management:
  ./oelite-stack.sh secrets         Regenerate all random credentials
  ./scripts/generate-secrets.sh --print  View current credentials (SENSITIVE)
EOF
    ;;
esac
