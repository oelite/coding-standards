#!/bin/bash
# OElite Shared Local Infrastructure — secret bootstrap
#
# Generates a per-machine `.env` with random credentials for every service.
# Runs ONCE per machine (or whenever secrets are rotated).
#
# - `.env.example`  → committed, contains schema + key names
# - `.env`          → gitignored, contains real credentials for THIS machine
#                     Docker Compose reads `.env` automatically for ${VAR}
#                     interpolation, and services get values via env_file.
# - `.mongo.key`    → generated alongside by oelite-stack.sh (cluster auth)
#
# Usage:
#   ./scripts/generate-secrets.sh          # create .env if missing
#   ./scripts/generate-secrets.sh --rotate # prints live-rotation runbook; makes no changes
#   ./scripts/generate-secrets.sh --confirm-opensearch-rotation # accept recovered nonempty legacy value
#   ./scripts/generate-secrets.sh --print  # just print the current values (sensitive)
#
# Idempotent: plain runs preserve existing values. --rotate only prints the
# OpenSearch live-rotation runbook and exits before changing .env; it does not
# regenerate any secrets. OpenSearch's initial admin password only seeds an
# empty data volume, so changing .env alone does not rotate the live password.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
STACK_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
ENV_FILE="$STACK_DIR/.env"
ENV_EXAMPLE="$STACK_DIR/.env.example"
cd "$STACK_DIR"

ROTATE=0
PRINT=0
CONFIRM_OS_ROTATION=0
for arg in "$@"; do
  case "$arg" in
    --rotate) ROTATE=1 ;;
    --confirm-opensearch-rotation) CONFIRM_OS_ROTATION=1 ;;
    --print)  PRINT=1 ;;
    -h|--help)
      sed -n '3,/^$/{s/^# \?//; p}' "$0" | head -20
      exit 0
      ;;
  esac
done

# ─── helpers ────────────────────────────────────────────────────────────────
gen_secret() {
  # URL-safe 32-char random; tr strips '/' and '+' to keep URL parsers happy
  openssl rand -base64 36 | tr -d '/+=' | head -c 32
}

ensure_example() {
  if [ ! -f "$ENV_EXAMPLE" ]; then
    cat > "$ENV_EXAMPLE" <<'EOF'
# OElite Shared Stack — env schema
#
# Copy this file to `.env` (gitignored) and let
# `./scripts/generate-secrets.sh` fill in random values on first run.
#
# All variables are read by docker-compose.shared.yml via `env_file: .env`
# and by the init scripts.

# ─── MongoDB (root) ──────────────────────────────────────────────────────
# Created by init-per-project-dbs.sh on first `oelite-stack.sh init`.
# Has root + clusterAdmin + userAdmin roles on admin DB.
MONGO_ROOT_USER=admin
MONGO_ROOT_PASSWORD=

# Per-project database identity password consumed by
# scripts/init-per-project-dbs.sh (user oelite_<project-db>).
# REQUIRED by init-per-project-dbs.sh — no derived default is constructed
# (fail-closed, #193). After adding/changing the value, re-run
# ./scripts/init-per-project-dbs.sh <project-db> to re-sync the project user.
MONGO_PROJECT_PASSWORD=

# ─── ClickHouse ──────────────────────────────────────────────────────────
# Created by init-clickhouse-users.sh on first init.
# Has access_management=1 (admin).
CLICKHOUSE_ADMIN_USER=oelite
CLICKHOUSE_ADMIN_PASSWORD=

# ─── Redis ───────────────────────────────────────────────────────────────
# Wired via --requirepass on the redis-server CLI.
REDIS_PASSWORD=

# ─── RabbitMQ ────────────────────────────────────────────────────────────
# RABBITMQ_DEFAULT_USER/PASS create the initial superuser.
# init-rabbitmq.sh then provisions per-project vhost + user accounts.
RABBITMQ_DEFAULT_USER=oelite
RABBITMQ_DEFAULT_PASS=

# Per-project broker identity consumed by project test harnesses
# (origin-auth scripts/test-env.sh maps it to RABBITMQ_PROJECT_*).
# REQUIRED by init-rabbitmq.sh — no default password is constructed
# (fail-closed, #186). After adding/changing the value, re-sync the
# project identity with: ./oelite-stack.sh repair-rabbitmq <project-slug>
RABBITMQ_PROJECT_USER=oelite_origin-auth
RABBITMQ_PROJECT_PASSWORD=

# ─── MinIO ───────────────────────────────────────────────────────────────
# MINIO_ROOT_USER/PASSWORD create the initial superuser.
# init-minio.sh then creates per-project buckets + service-account keys.
MINIO_ROOT_USER=oelite
MINIO_ROOT_PASSWORD=

# ─── Web UI Access Keys ──────────────────────────────────────────────────
# Used by MongoStudio to gate admin operations.
MONGODB_ADMIN_ACCESS_KEY=
EOF
    chmod 644 "$ENV_EXAMPLE"
    echo "[generate-secrets] wrote $ENV_EXAMPLE (committed example, no secrets)"
  fi
}

read_value() {
  # read a KEY=value line from .env; empty if missing
  local key="$1"
  if [ -f "$ENV_FILE" ]; then
    grep -E "^${key}=" "$ENV_FILE" 2>/dev/null | head -1 | cut -d= -f2-
  fi
}

write_value() {
  # upsert KEY=value in .env, preserving comments and other keys
  local key="$1" value="$2" file="$3"
  if grep -qE "^${key}=" "$file" 2>/dev/null; then
    # portable in-place edit (BSD/GNU)
    local tmp="${file}.tmp"
    sed "s|^${key}=.*|${key}=${value}|" "$file" > "$tmp" && mv "$tmp" "$file"
  else
    echo "${key}=${value}" >> "$file"
  fi
}

is_opensearch_password_compliant() {
  # OpenSearch's demo security installer requires a strong password: at least
  # eight characters and at least one uppercase, lowercase, digit, and special.
  if [ "${#1}" -ge 8 ] \
    && [[ "$1" == *[A-Z]* ]] \
    && [[ "$1" == *[a-z]* ]] \
    && [[ "$1" == *[0-9]* ]] \
    && [[ "$1" == *[^A-Za-z0-9]* ]]; then
    return 0
  fi
  return 1
}

generate_opensearch_password() {
  # Prefix all four required character classes and append a special character.
  local random
  random="$(gen_secret)"
  echo "Aa1!${random}!"
}

print_opensearch_drift_warning() {
  cat >&2 <<'WARN'
WARNING: OPENSEARCH_PASSWORD drift risk (#136/#137)

The OpenSearch admin password is seeded into the data volume ONLY on first
init (OPENSEARCH_INITIAL_ADMIN_PASSWORD is consumed when the volume is
empty). Rewriting .env does NOT rotate the live admin password, so
regenerating this value in .env silently desynchronizes it from the running
cluster: health probes return 401 and Dashboards fails on 5601.
WARN
}

print_opensearch_rotation_runbook() {
  cat >&2 <<'RUNBOOK'
OpenSearch live-rotation runbook (execute these steps in order):
  1. Rotate via the Security REST API (keeps OpenSearch data intact):
     curl -sk -u "admin:${OPENSEARCH_PASSWORD}" \
       -X PUT "https://localhost:9200/_plugins/_security/api/user/admin" \
       -H 'Content-Type: application/json' \
       -d "{\"password\": \"<new-password>\"}"
     (This changes the live admin credential WITHOUT reinitializing.)
  2. Update .env to exactly the new value used in step 1 (do not generate a
     second value with --rotate; that would create a fresh mismatch):
     replace the OPENSEARCH_PASSWORD line in infrastructure/oelite-stack/.env
     without echoing the value to history or logs, then:
     chmod 600 infrastructure/oelite-stack/.env
  3. Recreate dependent services so they re-read the credential:
     docker compose -f docker-compose.shared.yml --profile ui \
       up -d --force-recreate oelite-opensearch-dashboards
  4. Verify health: ./oelite-stack.sh health   (OpenSearch + Dashboards OK)
  5. If the API rotation in step 1 is not possible (cluster unreachable),
     the destructive alternative is a full reset (DESTROYS OpenSearch data
     volumes, then reseeds from .env):
     ./oelite-stack.sh clean && ./oelite-stack.sh up && ./oelite-stack.sh init
RUNBOOK
}

# Resolve the OPENSEARCH_PASSWORD value for this run.
#
# Precondition (enforced in main before any .env write): the .env value is
# nonempty and either compliant or accepted via --confirm-opensearch-rotation,
# or there is no .env yet (first init).
resolve_opensearch_password() {
  local current
  current="$(read_value OPENSEARCH_PASSWORD)"
  if [ "$CONFIRM_OS_ROTATION" -eq 1 ]; then
    # This explicit override preserves a recovered NONEMPTY legacy value as
    # supplied. It never invents a replacement; empty values are already
    # refused in the preflight above.
    echo "$current"
    return
  fi
  # First-time creation has no existing volume credential to drift from.
  if [ "${REGEN:-0}" -eq 1 ]; then
    generate_opensearch_password
    return
  fi
  # Existing compliant value on a plain run: preserve unchanged.
  echo "$current"
}

# Empty existing OpenSearch values never reach the write loop: the preflight
# refuses them even with --confirm-opensearch-rotation, so no write path can
# persist an empty credential or rewrite other keys around an unusable admin.

rotate_if_requested() {
  local key="$1"
  local current
  current="$(read_value "$key")"
  if [ "$key" = "OPENSEARCH_PASSWORD" ]; then
    resolve_opensearch_password
    return
  fi

  if [ "$ROTATE" -eq 1 ] || [ -z "$current" ]; then
    gen_secret
  else
    echo "$current"
  fi
}

# ─── print-only mode ───────────────────────────────────────────────────────
if [ "$PRINT" -eq 1 ]; then
  if [ ! -f "$ENV_FILE" ]; then
    echo "(no .env yet — run ./scripts/generate-secrets.sh)"
    exit 0
  fi
  echo "Current .env (sensitive values — do not share):"
  cat "$ENV_FILE"
  exit 0
fi

# ─── main ──────────────────────────────────────────────────────────────────
ensure_example

# Refuse unsafe OpenSearch credential changes before touching .env. The
# exception is first-time initialization (no .env yet), where there is no
# existing volume credential to drift from.
if [ -f "$ENV_FILE" ]; then
  CURRENT_OS_PASSWORD="$(read_value OPENSEARCH_PASSWORD)"
  if [ "$ROTATE" -eq 1 ]; then
    print_opensearch_drift_warning >&2
    cat >&2 <<'WARN'
--rotate makes no changes to .env: OpenSearch consumes
OPENSEARCH_INITIAL_ADMIN_PASSWORD only when its data volume is empty, so
regenerating .env values cannot rotate the live admin. Follow the
live-rotation runbook below and update .env to exactly the credential set
through the Security API. No other secrets were rotated either.
WARN
    print_opensearch_rotation_runbook >&2
    exit 1
  fi
  if [ -z "$CURRENT_OS_PASSWORD" ]; then
    print_opensearch_drift_warning >&2
    cat >&2 <<'WARN'
Existing .env has an EMPTY OPENSEARCH_PASSWORD. There is no nonempty legacy
value to preserve, so --confirm-opensearch-rotation would leave OpenSearch
unusable (empty initial admin password fails the demo installer) while other
credentials may be rewritten. Recover the live seeded admin first using
README "Secrets Management → OpenSearch admin credential drift" (Option A
resync or Option B full reset), then rerun. Refusing before modifying .env.
WARN
    exit 1
  fi
  if ! is_opensearch_password_compliant "$CURRENT_OS_PASSWORD" \
    && [ "$CONFIRM_OS_ROTATION" -ne 1 ]; then
    print_opensearch_drift_warning >&2
    cat >&2 <<'WARN'
Existing .env has a non-compliant OPENSEARCH_PASSWORD. The live
admin password may already be seeded into the first-init-only data volume.
Automatic regeneration risks credential drift (health probe 401; Dashboards
503). Recover using README "Secrets Management → OpenSearch admin credential
drift" or explicitly opt in with --confirm-opensearch-rotation.
Aborting before modifying .env.
WARN
    exit 1
  fi
fi

if [ ! -f "$ENV_FILE" ] || [ "$ROTATE" -eq 1 ]; then
  if [ "$ROTATE" -eq 1 ] && [ -f "$ENV_FILE" ]; then
    echo "[generate-secrets] ROTATE requested — regenerating all secrets"
  else
    echo "[generate-secrets] first run — creating $ENV_FILE"
  fi
  cp "$ENV_EXAMPLE" "$ENV_FILE"
  chmod 600 "$ENV_FILE"
  REGEN=1
else
  echo "[generate-secrets] existing $ENV_FILE found — preserving values (use --rotate to regenerate)"
  REGEN=0
fi

# Required secret keys
SECRETS=(
  MONGO_ROOT_PASSWORD
  MONGO_PROJECT_PASSWORD
  CLICKHOUSE_ADMIN_PASSWORD
  REDIS_PASSWORD
  RABBITMQ_DEFAULT_PASS
  RABBITMQ_PROJECT_PASSWORD
  MINIO_ROOT_PASSWORD
  OPENSEARCH_PASSWORD
  MONGODB_ADMIN_ACCESS_KEY
  JWT_SECRET
)

for key in "${SECRETS[@]}"; do
  new="$(rotate_if_requested "$key")"
  write_value "$key" "$new" "$ENV_FILE"
done

chmod 600 "$ENV_FILE"

echo ""
echo "[generate-secrets] $ENV_FILE ready"
echo "  permissions: $(stat -f '%Lp' "$ENV_FILE" 2>/dev/null || stat -c '%a' "$ENV_FILE")"
echo "  secrets:     ${#SECRETS[@]} keys"
echo ""
echo "Next step:  ./oelite-stack.sh up && ./oelite-stack.sh init"
echo ""
