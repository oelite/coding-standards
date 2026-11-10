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

check() {
  local name="$1"; local cmd="$2"
  if eval "$cmd" >/dev/null 2>&1; then ok "$name"; else fail "$name"; return 1; fi
}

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
check "ClickHouse (8123)" \
  "docker exec oelite-clickhouse clickhouse-client --user '${CLICKHOUSE_ADMIN_USER:-oelite}' --password '${CLICKHOUSE_ADMIN_PASSWORD}' -q 'SELECT 1' >/dev/null 2>&1"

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
check "OpenSearch Dashboards UI (5601)" "curl -sf -u 'admin:${OPENSEARCH_PASSWORD}' http://localhost:5601/api/status >/dev/null 2>&1" || true

# Mailpit — REST API on 8025 (SMTP on 1025)
check "Mailpit API (8025)" "curl -sf 'http://localhost:8025/api/v1/messages?limit=1' >/dev/null 2>&1"

# MongoStudio UI (optional)
check "MongoStudio UI (3141)" "curl -sf http://localhost:3141 >/dev/null 2>&1" || true

# Check MongoDB sharding status
echo ""
echo "MongoDB cluster status:"
docker exec oelite-mongos mongosh --quiet --port 27017 --eval 'JSON.stringify({version: db.version(), shards: db.adminCommand({listShards:1}).shards.map(s=>s._id)}, null, 2)' 2>/dev/null || warn "Could not query sharding status"

echo ""
echo "============================================================"
echo "  Done."
echo "============================================================"
