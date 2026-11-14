#!/bin/bash
# Health check for OElite shared infrastructure
# Verifies all services are reachable and responding via docker exec.
# Credentials are sourced from .env (gitignored) for services that
# require authentication (Redis, ClickHouse, MongoDB root).
set -eu

STACK_DIR="$(cd "$(dirname "$0")/.." && pwd)"
ENV_FILE="$STACK_DIR/.env"
if [ -f "$ENV_FILE" ]; then
  set -a
  . "$ENV_FILE"
  set +a
fi

GREEN='\033[0;32m'; RED='\033[0;31m'; YEL='\033[1;33m'; NC='\033[0m'
ok()   { printf "  ${GREEN}[OK]${NC}  %s\n" "$1"; }
fail() { printf "  ${RED}[FAIL]${NC} %s\n" "$1"; }
warn() { printf "  ${YEL}[WARN]${NC} %s\n" "$1"; }

# Hard-rule violations that MUST fail this script (Grace review on MR !160, #146).
# Only owner-declared HARD RULES gate the exit code; ordinary [FAIL] checks stay
# advisory (exit 0) for backward compatibility with existing callers/CI.
HARD_RULE_VIOLATIONS=0
hard_fail() { HARD_RULE_VIOLATIONS=$((HARD_RULE_VIOLATIONS + 1)); fail "$1"; }

check() {
  local name="$1"; local cmd="$2"
  # `|| true` keeps an ordinary operational failure from aborting the whole script
  # under `set -e` — all later checks (including the fail-closed HARD RULE gate) must
  # still run. Ordinary [FAIL]s remain advisory; only HARD RULE violations exit non-zero.
  if eval "$cmd" >/dev/null 2>&1; then ok "$name"; else fail "$name"; return 0; fi
}

# Fail-closed enforcement (Grace review on MR !160, #146). An EXIT trap is used so a
# HARD RULE violation fails the script non-zero even if an unrelated operational check
# aborts the run early under `set -e`. Ordinary [FAIL]s never change the exit code.
finalize() {
  local rc=$?
  if [ "$HARD_RULE_VIOLATIONS" -gt 0 ]; then
    echo ""
    echo "  ${RED}HARD RULE VIOLATION(S): ${HARD_RULE_VIOLATIONS} — exiting non-zero.${NC}"
    exit 1
  fi
  exit "$rc"
}
trap finalize EXIT

echo "============================================================"
echo "  OElite shared infrastructure health check"
echo "============================================================"

# MongoDB — uses localhost exception (no auth needed for ping)
check "MongoDB configsvr-1 (27019)" "docker exec oelite-mongo-configsvr-1 mongosh --quiet --port 27019 --eval 'db.adminCommand({ping:1})' >/dev/null 2>&1"
check "MongoDB configsvr-2 (27019)" "docker exec oelite-mongo-configsvr-2 mongosh --quiet --port 27019 --eval 'db.adminCommand({ping:1})' >/dev/null 2>&1"
check "MongoDB configsvr-3 (27019)" "docker exec oelite-mongo-configsvr-3 mongosh --quiet --port 27019 --eval 'db.adminCommand({ping:1})' >/dev/null 2>&1"
check "MongoDB shard1-primary (27018)" "docker exec oelite-mongo-shard1-primary mongosh --quiet --port 27018 --eval 'db.adminCommand({ping:1})' >/dev/null 2>&1"
check "MongoDB shard1-secondary (27018)" "docker exec oelite-mongo-shard1-secondary mongosh --quiet --port 27018 --eval 'db.adminCommand({ping:1})' >/dev/null 2>&1"
check "MongoDB mongos (27017)" "docker exec oelite-mongos mongosh --quiet --port 27017 --eval 'db.adminCommand({ping:1})' >/dev/null 2>&1"

# Redis — requires password (set via --requirepass at startup)
REDIS_P="${REDIS_PASSWORD:-}"
check "Redis" "docker exec oelite-redis redis-cli --raw -a '$REDIS_P' ping | grep -q PONG"

# RedisInsight UI (optional — UI containers may not be running)
check "RedisInsight UI (5540)" "curl -sf http://localhost:5540 >/dev/null 2>&1" || true

# ClickHouse — run an actual query (SELECT 1) so a memory-starved server
# (Code 241 MEMORY_LIMIT_EXCEEDED) fails this check, unlike the old unauth /ping.
# Missing credentials must not abort the script (set -u): they only fail this check.
check "ClickHouse (8123)" \
  "docker exec oelite-clickhouse clickhouse-client --user '${CLICKHOUSE_ADMIN_USER:-oelite}' --password '${CLICKHOUSE_ADMIN_PASSWORD:-}' -q 'SELECT 1' >/dev/null 2>&1"

# ClickHouse HARD RULE compliance (owner-declared 2026-11-14): minimum 4 GiB RAM and
# the memory-bounding config MUST be present. A 2 GiB (or smaller) limit is a defect —
# auto-sized caches exhaust the budget and SELECT 1 starts returning Code 241.
# Citation: oelite/uranus/origin-auth#1859 notes 102543/102600; this repo #146.
# Grace review (MR !160): this gate is FAIL-CLOSED — a violation exits the script
# non-zero; ordinary operational checks remain advisory.
# K8s equivalent (UAT/Production):
#   kubectl -n default get statefulset clickhouse -o jsonpath='{.spec.template.spec.containers[0].resources.limits.memory}'
check_clickhouse_memory() {
  local limit_bytes required_bytes
  local container="${OELITE_CLICKHOUSE_CONTAINER:-oelite-clickhouse}"
  required_bytes=$((4 * 1024 * 1024 * 1024))

  # Test hook (non-mutating): OELITE_CLICKHOUSE_MEMORY_LIMIT_OVERRIDE_BYTES lets an
  # operator/caller dry-run the gate against a synthetic limit without touching the
  # live container/cluster. Unset in normal operation.
  if [ -n "${OELITE_CLICKHOUSE_MEMORY_LIMIT_OVERRIDE_BYTES:-}" ]; then
    limit_bytes="$OELITE_CLICKHOUSE_MEMORY_LIMIT_OVERRIDE_BYTES"
  else
    limit_bytes="$(docker inspect "$container" --format '{{.HostConfig.Memory}}' 2>/dev/null || echo 0)"
  fi

  if [ -z "$limit_bytes" ] || [ "$limit_bytes" = "0" ]; then
    hard_fail "ClickHouse memory HARD RULE: container has NO memory limit set (needs >= 4 GiB)"
    return 1
  fi
  if [ "$limit_bytes" -lt "$required_bytes" ]; then
    hard_fail "ClickHouse memory HARD RULE: limit is $((limit_bytes / 1024 / 1024)) MiB, must be >= 4096 MiB (defect per #1859)"
    return 1
  fi

  if ! docker exec "$container" test -f /etc/clickhouse-server/config.d/99-oelite-memory.xml >/dev/null 2>&1; then
    hard_fail "ClickHouse memory HARD RULE: config.d/99-oelite-memory.xml NOT mounted (bounding config is mandatory)"
    return 1
  fi
  if ! docker exec "$container" test -f /etc/clickhouse-server/users.d/99-oelite-limits.xml >/dev/null 2>&1; then
    hard_fail "ClickHouse memory HARD RULE: users.d/99-oelite-limits.xml NOT mounted (per-query bound is mandatory)"
    return 1
  fi

  ok "ClickHouse memory HARD RULE: limit $((limit_bytes / 1024 / 1024)) MiB (>= 4096 MiB) + bounding config mounted"
}
check_clickhouse_memory || true

# Kafka — list topics (no auth)
check "Kafka (9092)" "docker exec oelite-kafka kafka-topics --bootstrap-server localhost:9092 --list >/dev/null 2>&1"

# Kafka UI (optional)
check "Kafka UI (8080)" "curl -sf http://localhost:8080 >/dev/null 2>&1" || true

# RabbitMQ — AMQP ping (no auth on internal diagnostics)
check "RabbitMQ AMQP (5672)" "docker exec oelite-rabbitmq rabbitmq-diagnostics -q ping >/dev/null 2>&1"

# RabbitMQ Management UI (already built-in, port 15672)
check "RabbitMQ Management UI (15672)" "curl -sf http://localhost:15672 >/dev/null 2>&1" || true

# MinIO — health endpoint (no auth)
check "MinIO API (9000)" "curl -sf http://localhost:9000/minio/health/live >/dev/null 2>&1"

# MinIO Console UI (9001)
check "MinIO Console UI (9001)" "curl -sf http://localhost:9001/minio/health/live >/dev/null 2>&1" || true

# OpenSearch — the security plugin serves TLS + auth on 9200. Probe with -k HTTPS
# and the admin credential sourced from .env (never echoed); report the actual
# cluster colour so a healthy single-node cluster (YELLOW) is not reported DOWN.
os_health="$(curl -sk -u "admin:${OPENSEARCH_PASSWORD:-}" https://localhost:9200/_cluster/health 2>/dev/null || true)"
os_status="$(printf '%s' "$os_health" | sed -n 's/.*"status":"\([a-z]*\)".*/\1/p')"
case "$os_status" in
  green|yellow)
    ok "OpenSearch (9200) — cluster status: ${os_status}"
    ;;
  red)
    fail "OpenSearch (9200) — cluster status: red"
    ;;
  *)
    os_code="$(curl -sk -o /dev/null -w '%{http_code}' -u "admin:${OPENSEARCH_PASSWORD:-}" https://localhost:9200 2>/dev/null || true)"
    case "$os_code" in
      401)
        fail "OpenSearch (9200) — 401 unauthorized: .env OPENSEARCH_PASSWORD does not match the admin password seeded when the data volume was first initialized (OPENSEARCH_INITIAL_ADMIN_PASSWORD only applies on first init). See README 'Secrets Management → OpenSearch admin credential drift'."
        ;;
      000|"")
        fail "OpenSearch (9200) — unreachable (is the container running?)"
        ;;
      *)
        fail "OpenSearch (9200) — unexpected HTTP ${os_code}"
        ;;
    esac
    ;;
esac

# OpenSearch Dashboards UI (optional)
check "OpenSearch Dashboards UI (5601)" "curl -sf -u 'admin:${OPENSEARCH_PASSWORD:-}' http://localhost:5601/api/status >/dev/null 2>&1" || true

# Mailpit — REST API on 8025 (SMTP on 1025)
check "Mailpit API (8025)" "curl -sf 'http://localhost:8025/api/v1/messages?limit=1' >/dev/null 2>&1"

# MongoStudio UI (optional)
check "MongoStudio UI (3141)" "curl -sf http://localhost:3141 >/dev/null 2>&1" || true

# Check MongoDB sharding status
echo ""
echo "MongoDB cluster status:"
docker exec oelite-mongos mongosh --quiet --port 27017 --eval 'JSON.stringify({version: db.version(), shards: db.adminCommand({listShards:1}).shards.map(s=>s._id)}, null, 2)' 2>/dev/null || warn "Could not query sharding status"

echo ""
echo "Credential drift check (.env vs running containers — hashes only):"

# Compares sha256 fingerprints of .env secret values against the values the
# running containers were actually started with (extracted from container Cmd).
# NEVER prints secret values — only hashes are printed and compared.
check_env_drift() {
  local drift=0

  # Redis: container cmd carries --requirepass <value>
  local env_val cmd_val env_hash cmd_hash
  env_val="${REDIS_PASSWORD:-}"
  cmd_val="$(docker inspect oelite-redis --format '{{join .Config.Cmd " "}}' 2>/dev/null | sed -n 's/.*--requirepass[[:space:]]\+\([^[:space:]]\+\).*/\1/p' || true)"
  if [ -z "$env_val" ]; then
    warn "Redis: REDIS_PASSWORD not set in .env — skipping drift check"
  elif [ -z "$cmd_val" ]; then
    warn "Redis: cannot verify — requirepass not extractable from oelite-redis container cmd (is the container running?)"
  else
    env_hash="$(printf '%s' "$env_val" | shasum -a 256 | awk '{print $1}')"
    cmd_hash="$(printf '%s' "$cmd_val" | shasum -a 256 | awk '{print $1}')"
    if [ "$env_hash" != "$cmd_hash" ]; then
      fail "[DRIFT] Redis: .env REDIS_PASSWORD does not match running container (hashes differ)"
      echo "        Remediation: re-run oelite-stack.sh up to recreate, or update .env from live source of truth."
      drift=1
    else
      ok "Redis credential fingerprint matches container (sha256)"
    fi
  fi

  # RabbitMQ: container cmd/env carries the default pass only at first init.
  env_val="${RABBITMQ_DEFAULT_PASS:-}"
  cmd_val="$(docker inspect oelite-rabbitmq --format '{{join .Config.Cmd " "}}' 2>/dev/null | sed -n 's/.*-e[[:space:]]*RABBITMQ_DEFAULT_PASS=\([^[:space:]]\+\).*/\1/p' || true)"
  if [ -z "$cmd_val" ]; then
    warn "RabbitMQ: cannot verify — RABBITMQ_DEFAULT_PASS not extractable from oelite-rabbitmq container cmd"
  elif [ -z "$env_val" ]; then
    warn "RabbitMQ: RABBITMQ_DEFAULT_PASS not set in .env — skipping drift check"
  else
    env_hash="$(printf '%s' "$env_val" | shasum -a 256 | awk '{print $1}')"
    cmd_hash="$(printf '%s' "$cmd_val" | shasum -a 256 | awk '{print $1}')"
    if [ "$env_hash" != "$cmd_hash" ]; then
      fail "[DRIFT] RabbitMQ: .env RABBITMQ_DEFAULT_PASS does not match running container (hashes differ)"
      echo "        Remediation: re-run oelite-stack.sh up to recreate, or update .env from live source of truth."
      drift=1
    else
      ok "RabbitMQ credential fingerprint matches container (sha256)"
    fi
  fi

  # MinIO: Chainguard image takes credentials as cmd args (server ... --address ... MINIO_ROOT_USER MINIO_ROOT_PASSWORD)
  env_val="${MINIO_ROOT_PASSWORD:-}"
  cmd_val="$(docker inspect oelite-minio --format '{{join .Config.Cmd " "}}' 2>/dev/null | awk '{print $NF}' || true)"
  if [ -z "$cmd_val" ] || [ "$cmd_val" = "server" ]; then
    warn "MinIO: cannot verify — MINIO_ROOT_PASSWORD not extractable from oelite-minio container cmd"
  elif [ -z "$env_val" ]; then
    warn "MinIO: MINIO_ROOT_PASSWORD not set in .env — skipping drift check"
  else
    env_hash="$(printf '%s' "$env_val" | shasum -a 256 | awk '{print $1}')"
    cmd_hash="$(printf '%s' "$cmd_val" | shasum -a 256 | awk '{print $1}')"
    if [ "$env_hash" != "$cmd_hash" ]; then
      fail "[DRIFT] MinIO: .env MINIO_ROOT_PASSWORD does not match running container (hashes differ)"
      echo "        Remediation: re-run oelite-stack.sh up to recreate, or update .env from live source of truth."
      drift=1
    else
      ok "MinIO credential fingerprint matches container (sha256)"
    fi
  fi

  return "$drift"
}
check_env_drift || true

echo ""
echo "============================================================"
echo "  Done."
echo "============================================================"

# Final exit is governed by the EXIT trap above: HARD RULE violations → exit 1;
# otherwise the run's own status (ordinary [FAIL]s stay advisory, backward compat).
