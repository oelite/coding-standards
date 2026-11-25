#!/usr/bin/env bash
# Offline Gate E exporter-refinement regressions (issue #61, note 124233):
# monitoring exporter sidecars (redis_exporter, mongodb_exporter, ...) must be
# ALLOWED in per-repo monitoring composes, while the real shared services
# (mongo:8.0, redis:7) stay blocked — including when layered alongside
# exporters. Disposable mktemp fixture only; no Docker commands are executed.
set -uo pipefail

GUARD="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/hooks/oelite-guard.sh}"
TMPROOT="$(mktemp -d "${TMPDIR:-/tmp}/oelite-gate-e-exporter.XXXXXX")"
trap 'rm -rf "$TMPROOT"' EXIT

PASS=0
FAIL=0
pass() { printf '[PASS] %s\n' "$1"; PASS=$((PASS + 1)); }
fail() { printf '[FAIL] %s\n' "$1"; FAIL=$((FAIL + 1)); }

git -C "$TMPROOT" init -q -b feature/gate-e-exporter-fixture
mkdir -p "$TMPROOT/.worktrees/fixture"
FIXTURE="$TMPROOT/.worktrees/fixture"

# Kortex monitoring-style compose: exporters only, no shared service instances.
printf 'services:\n  node-exporter:\n    image: prom/node-exporter:v1.6.0\n  redis-exporter:\n    image: oliver006/redis_exporter:v1.52.0\n  mongodb-exporter:\n    image: percona/mongodb_exporter:0.39.0\n' > "$FIXTURE/monitoring-exporters.yml"
# Combined case: exporters layered WITH real shared services.
printf 'services:\n  mongodb-exporter:\n    image: percona/mongodb_exporter:0.39.0\n  db:\n    image: mongo:8.0\n' > "$FIXTURE/exporter-plus-mongo.yml"
printf 'services:\n  redis-exporter:\n    image: oliver006/redis_exporter:v1.52.0\n  cache:\n    image: redis:7-alpine\n' > "$FIXTURE/exporter-plus-redis.yml"
# Fail-closed probes: shared name WITHOUT the exporter suffix stays blocked.
printf 'services:\n  admin:\n    image: mongo-express:1.0\n' > "$FIXTURE/mongo-express.yml"
printf 'services:\n  probe:\n    image: redis_exporter_fake:1.0\n' > "$FIXTURE/exporter-fake-suffix.yml"

run_guard() {
  local cmd="$1" rc=0
  (cd "$FIXTURE" && printf '%s\n' "$(jq -nc --arg c "$cmd" '{tool_name:"Bash",tool_input:{command:$c}}')" \
    | OELITE_HUMAN=0 CLAUDE_PROJECT_DIR="$TMPROOT" bash "$GUARD" 2>&1 >/dev/null) || rc=$?
  return "$rc"
}

assert_blocks() {
  local cmd="$1" desc="$2" output rc=0
  output="$(run_guard "$cmd")" || rc=$?
  if (( rc == 2 )) && [[ "$output" == *'blocked (standalone-infra-cmd)'* ]]; then
    pass "$desc"
  else
    fail "$desc (rc=$rc; $output)"
  fi
}
assert_allows() {
  local cmd="$1" desc="$2" rc=0
  run_guard "$cmd" || rc=$?
  if (( rc == 0 )); then pass "$desc"; else fail "$desc (rc=$rc)"; fi
}

# 1. Exporter-only monitoring composes are ALLOWED (the #61 false positive).
assert_allows 'docker compose -f monitoring-exporters.yml up -d' 'kortex-style redis_exporter + mongodb_exporter monitoring compose is allowed'
assert_allows "docker compose -f '$FIXTURE/monitoring-exporters.yml' up -d" 'absolute -f exporter-only compose is allowed'
assert_allows 'docker-compose -f monitoring-exporters.yml up -d' 'docker-compose v1 binary with exporter-only compose is allowed'
assert_allows 'cd .worktrees/fixture && docker compose -f monitoring-exporters.yml up -d' 'exporter-only compose allowed after cd'

# 2. Generic <service>_exporter / <service>-exporter patterns are ALLOWED.
printf 'services:\n  clickhouse-exporter:\n    image: f1rankflame/clickhouse_exporter:latest\n' > "$FIXTURE/clickhouse-exporter.yml"
assert_allows 'docker compose -f clickhouse-exporter.yml up -d' 'generic clickhouse_exporter image is allowed'
printf 'services:\n  rabbitmq-dual:\n    image: kbudde/rabbitmq-detailed-exporter:latest\n' > "$FIXTURE/rabbitmq-exporter.yml"
assert_allows 'docker compose -f rabbitmq-exporter.yml up -d' 'generic rabbitmq exporter image is allowed'
rm -f "$FIXTURE/clickhouse-exporter.yml" "$FIXTURE/rabbitmq-exporter.yml"

# 3. docker run of exporter images remains allowed (docker_cmd boundary).
assert_allows 'docker run oliver006/redis_exporter' 'docker run redis_exporter is allowed'
assert_allows 'docker run percona/mongodb_exporter:0.39.0' 'docker run tagged mongodb_exporter is allowed'
assert_allows 'docker run bitnami/redis-exporter:latest' 'docker run hyphenated redis-exporter is allowed'

# 4. Combined case: real shared service BLOCKED even when exporters coexist.
assert_blocks 'docker compose -f exporter-plus-mongo.yml up -d' 'compose layering mongodb_exporter with mongo:8.0 is blocked'
assert_blocks 'docker compose -f exporter-plus-redis.yml up -d' 'compose layering redis_exporter with redis:7-alpine is blocked'
assert_blocks 'docker compose -f monitoring-exporters.yml -f exporter-plus-mongo.yml up -d' 'exporter-only layer cannot carry a shared-service layer past Gate E'
assert_blocks 'docker run mongo:8.0' 'docker run mongo:8.0 remains blocked'
assert_blocks 'docker run redis:7' 'docker run redis:7 remains blocked'

# 5. Fail-closed: the exemption is suffix-anchored, not a general relaxation.
assert_blocks 'docker compose -f mongo-express.yml up -d' 'mongo-express (shared name, no exporter suffix) stays blocked'
assert_blocks 'docker compose -f exporter-fake-suffix.yml up -d' 'exporter-suffix not at image-name end stays blocked'

printf 'Results: %d passed, %d failed\n' "$PASS" "$FAIL"
(( FAIL == 0 ))
