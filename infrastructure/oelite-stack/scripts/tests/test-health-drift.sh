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

# Chainguard MinIO stores its root credentials in .Config.Env and uses a
# credential-free command shape. These fixtures intentionally provide a token in
# .Config.Cmd for the negative cases so the test fails if health-check.sh ever
# falls back to command-token parsing for MinIO credentials.
make_chainguard_docker_stub() {
  local minio_env_value="$1" minio_cmd_token="$2"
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
    printf 'REDIS_PASSWORD=%s\n' "$V_MATCH"
    printf 'RABBITMQ_DEFAULT_PASS=%s\n' "$V_MATCH"
    if [ -n "$minio_env_value" ]; then
      printf 'MINIO_ROOT_PASSWORD=%s\n' "$minio_env_value"
    fi
    ;;
  *Config.Cmd*)
    # The real Chainguard shape is: server /data --console-address :9001
    # The optional token is synthetic and exists only to catch unsafe fallback.
    printf 'minio server /data --console-address :9001 %s\n' "$minio_cmd_token"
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

run_chainguard_health() {
  local env_value="$1"
  mkdir -p "$WORKDIR/stack/scripts"
  cp "$STACK_DIR/scripts/health-check.sh" "$WORKDIR/stack/scripts/"
  printf 'REDIS_PASSWORD=%s\nRABBITMQ_DEFAULT_PASS=%s\nMINIO_ROOT_PASSWORD=%s\n' \
    "$V_MATCH" "$V_MATCH" "$env_value" > "$WORKDIR/stack/.env"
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

echo "== Test 5 (#156): Chainguard MinIO env shape matches .env =="
# GIVEN a Chainguard-style inspect shape (MINIO_ROOT_PASSWORD in .Config.Env,
# credential-free `server /data --console-address :9001` command)
# WHEN attestation runs THEN MinIO attests from env metadata and reports a match.
make_chainguard_docker_stub "$V_MATCH" ""
out="$(run_chainguard_health "$V_MATCH")"
assert_contains "Chainguard MinIO match reported via env metadata" "$out" \
  "MinIO credential fingerprint matches running container"
assert_not_contains "Chainguard match emits no DRIFT" "$out" "[DRIFT] MinIO"
assert_not_contains "Chainguard match leaks no raw secret" "$out" "$V_MATCH"

echo "== Test 6 (#156): command token present but env source absent fails closed =="
# GIVEN a token in .Config.Cmd (fallback bait) and NO credential env source
# WHEN attestation runs THEN it MUST NOT fall back to command-token assumptions
# and must fail closed with a cannot-verify diagnostic (no false match).
make_chainguard_docker_stub "" "$V_DRIFT"
out="$(run_chainguard_health "$V_MATCH")"
assert_contains "MinIO attestation does not fall back to command token" "$out" \
  "MinIO: cannot verify"
assert_not_contains "no false match from command token" "$out" \
  "MinIO credential fingerprint matches running container"
assert_not_contains "no false DRIFT from command token" "$out" "[DRIFT] MinIO"
assert_not_contains "no raw token leak in fail-closed output" "$out" "$V_DRIFT"

echo "== Test 7 (#156): env source present but differs from .env reports DRIFT =="
# GIVEN the container env source exists but carries a different credential
# WHEN attestation runs THEN a genuine mismatch is detected (redacted).
make_chainguard_docker_stub "$V_DRIFT" ""
out="$(run_chainguard_health "$V_MATCH")"
assert_contains "MinIO DRIFT reported when env source differs" "$out" "[DRIFT] MinIO"
assert_contains "MinIO drift is a match-failure, not an extraction failure" "$out" \
  "does not match the credential the running container booted with"
assert_not_contains "no raw secret leak on drift" "$out" "$V_DRIFT"


echo ""
echo "Results: $PASS passed, $FAIL failed"
if [ "$FAIL" -gt 0 ]; then exit 1; fi
exit 0
