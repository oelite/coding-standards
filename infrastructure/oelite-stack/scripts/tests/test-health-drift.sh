#!/bin/bash
# Unit tests for the credential-drift section of scripts/health-check.sh (#152).
#
# Strategy: run health-check.sh with a stubbed `docker` on PATH so every
# docker-backed probe degrades to advisory [FAIL] (never aborts under set -e)
# and the drift section runs against synthetic container state. Asserts only on
# drift-section output lines and never on secret values (sha256 fingerprints of
# synthetic values appear in output by design).
#
# Usage: ./scripts/tests/test-health-drift.sh
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
STACK_DIR="$(cd "$SCRIPT_DIR/../.." && pwd)"
WORKDIR="$(mktemp -d)"
trap 'rm -rf "$WORKDIR"' EXIT

PASS=0
FAIL=0
assert_contains() {
  local desc="$1" hay="$2" needle="$3"
  if printf '%s' "$hay" | grep -qF -- "$needle"; then
    PASS=$((PASS + 1)); echo "  PASS: $desc"
  else
    FAIL=$((FAIL + 1)); echo "  FAIL: $desc — expected to find: $needle"
  fi
}
assert_not_contains() {
  local desc="$1" hay="$2" needle="$3"
  if printf '%s' "$hay" | grep -qF -- "$needle"; then
    FAIL=$((FAIL + 1)); echo "  FAIL: $desc — expected NOT to find: $needle"
  else
    PASS=$((PASS + 1)); echo "  PASS: $desc"
  fi
}

# Synthetic values (NOT real credentials) — identical 32-char shape as gen_secret.
V_MATCH="aaaaaaaaaaaaaaaaaaaaaaaaaaaaaa01"   # .env == container env == cmd
V_DRIFT="bbbbbbbbbbbbbbbbbbbbbbbbbbbbbb02"   # container env differs from .env

# Stub docker: answers only the two inspect formats health-check.sh uses; every
# other invocation (exec, ps, ...) exits 1 so probes fail open (advisory).
make_docker_stub() {
  local container_env_value="$1" redis_requirepass="$2"
  mkdir -p "$WORKDIR/bin"
  cat > "$WORKDIR/bin/docker" <<STUB
#!/bin/bash
fmt=""
prev=""
for arg in "\$@"; do
  if [ "\$prev" = "--format" ]; then fmt="\$arg"; fi
  prev="\$arg"
done
case "\$fmt" in
  *Config.Env*)
    printf 'PATH=/usr/local/sbin:/usr/local/bin:/usr/bin\n'
    printf 'REDIS_PASSWORD=%s\n' "$container_env_value"
    printf 'RABBITMQ_DEFAULT_PASS=%s\n' "$container_env_value"
    printf 'MINIO_ROOT_PASSWORD=%s\n' "$container_env_value"
    ;;
  *Config.Cmd*)
    if [ -n "$redis_requirepass" ]; then
      printf 'redis-server --requirepass %s --save 60 1 --loglevel notice\n' "$redis_requirepass"
    fi
    ;;
esac
exit 0
STUB
  chmod +x "$WORKDIR/bin/docker"
}

run_health() {
  # Isolated stack dir with its own synthetic .env so the real machine .env is
  # never sourced and the git-common-dir fallback finds nothing (not a repo).
  mkdir -p "$WORKDIR/stack/scripts"
  cp "$STACK_DIR/scripts/health-check.sh" "$WORKDIR/stack/scripts/"
  printf 'REDIS_PASSWORD=%s\nRABBITMQ_DEFAULT_PASS=%s\nMINIO_ROOT_PASSWORD=%s\n' \
    "$V_MATCH" "$V_MATCH" "$V_MATCH" > "$WORKDIR/stack/.env"
  ( cd "$WORKDIR/stack" && PATH="$WORKDIR/bin:$PATH" bash scripts/health-check.sh ) 2>&1 || true
}

echo "== Test 1: all credentials match (.env == container env == Redis requirepass cmd) =="
make_docker_stub "$V_MATCH" "$V_MATCH"
out="$(run_health)"
assert_contains "Redis fingerprint match reported" "$out" "Redis credential fingerprint matches running container"
assert_contains "RabbitMQ fingerprint match reported" "$out" "RabbitMQ credential fingerprint matches running container"
assert_contains "MinIO fingerprint match reported" "$out" "MinIO credential fingerprint matches running container"
assert_not_contains "no DRIFT reported" "$out" "[DRIFT]"
assert_not_contains "no raw synthetic secret leaked" "$out" "$V_MATCH"

echo "== Test 2: container boot env drifted for all three services =="
make_docker_stub "$V_DRIFT" "$V_DRIFT"
out="$(run_health)"
assert_contains "Redis DRIFT reported" "$out" "[DRIFT] Redis"
assert_contains "RabbitMQ DRIFT reported" "$out" "[DRIFT] RabbitMQ"
assert_contains "MinIO DRIFT reported" "$out" "[DRIFT] MinIO"
assert_contains "MinIO drift is a match-failure, not an extraction failure" "$out" "does not match the credential the running container booted with"
assert_not_contains "no raw synthetic secret leaked" "$out" "$V_DRIFT"

echo "== Test 3: Redis requirepass on the CLI differs from container env =="
make_docker_stub "$V_MATCH" "$V_DRIFT"
out="$(run_health)"
assert_contains "Redis requirepass-vs-env DRIFT reported" "$out" "requirepass on the running server CLI differs from .env REDIS_PASSWORD"

echo "== Test 4: containers not running (inspect yields no env) =="
make_docker_stub "" ""
out="$(run_health)"
assert_contains "Redis skip reported" "$out" "Redis: cannot verify"
assert_contains "RabbitMQ skip reported" "$out" "RabbitMQ: cannot verify"
assert_contains "MinIO skip reported" "$out" "MinIO: cannot verify"
assert_not_contains "no false DRIFT when unverifiable" "$out" "[DRIFT]"

echo ""
echo "Results: $PASS passed, $FAIL failed"
if [ "$FAIL" -gt 0 ]; then exit 1; fi
exit 0
