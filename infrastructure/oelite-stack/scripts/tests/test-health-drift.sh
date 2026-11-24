#!/bin/bash
# Unit tests for the credential-drift section of scripts/health-check.sh (#152).
#
# Run health-check.sh with stubbed Docker and curl and a disposable .env.
# No live health probes or credentials are used.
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

# ── Restricted-PATH fixtures (#153 AC-2) ────────────────────────────────────
# health-check.sh is executed with PATH=WORKDIR/bin (stub docker) plus, for
# digest modes, ONE extra directory that controls which sha256 tool exists:
#   no-digest     — a bin dir with every needed tool EXCEPT shasum/sha256sum,
#                   and NO system PATH tail: simulates a host with no digest
#                   tool at all.
#   sha256sum-only — same, but with sha256sum present and shasum absent:
#                   exercises the fallback ordering without the primary tool.
# Everything else (native default) keeps PATH="$WORKDIR/bin:$PATH".
build_digest_fixture() {
  local dir="$1"; shift
  mkdir -p "$dir"
  local tool
  for tool in bash sh dirname sed awk grep head git "$@"; do
    local src
    src="$(command -v "$tool" 2>/dev/null || true)"
    [ -n "$src" ] && ln -sf "$src" "$dir/$tool"
  done
}
build_digest_fixture "$WORKDIR/nodigest"
build_digest_fixture "$WORKDIR/shaonly" sha256sum
if [ ! -x "$WORKDIR/shaonly/sha256sum" ]; then
  # On hosts with only shasum, adapt the real hasher for the fallback fixture.
  printf '#!/bin/bash\nexec %q -a 256\n' "$(command -v shasum)" > "$WORKDIR/shaonly/sha256sum"
  chmod +x "$WORKDIR/shaonly/sha256sum"
fi

mkdir -p "$WORKDIR/bin"
printf '#!/bin/bash\nexit 1\n' > "$WORKDIR/bin/curl"
chmod +x "$WORKDIR/bin/curl"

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
  # Hermetic: curl points at nothing live inside the stub dir.
  case "${DIGEST_MODE:-native}" in
    no-digest)
      ( cd "$WORKDIR/stack" && PATH="$WORKDIR/nodigest:$WORKDIR/bin" bash scripts/health-check.sh ) 2>&1 || true
      ;;
    sha256sum-only)
      ( cd "$WORKDIR/stack" && PATH="$WORKDIR/shaonly:$WORKDIR/bin" bash scripts/health-check.sh ) 2>&1 || true
      ;;
    native)
      ( cd "$WORKDIR/stack" && PATH="$WORKDIR/bin:$PATH" bash scripts/health-check.sh ) 2>&1 || true
      ;;
  esac
}

run_chainguard_health() {
  local env_value="$1"
  mkdir -p "$WORKDIR/stack/scripts"
  cp "$STACK_DIR/scripts/health-check.sh" "$WORKDIR/stack/scripts/"
  printf 'REDIS_PASSWORD=%s\nRABBITMQ_DEFAULT_PASS=%s\nMINIO_ROOT_PASSWORD=%s\n' \
    "$V_MATCH" "$V_MATCH" "$env_value" > "$WORKDIR/stack/.env"
  ( cd "$WORKDIR/stack" && PATH="$WORKDIR/bin:$PATH" bash scripts/health-check.sh ) 2>&1 || true
}

# ── AC-3 regression fixtures (#153): RabbitMQ credential verdict is UNVERIFIABLE
# ── (deferred authenticated probe), never [OK], regardless of env match state. ──
assert_rabbitmq_never_ok() {
  local desc="$1" out="$2"
  assert_not_contains "$desc — no RabbitMQ [OK] verdict" "$out" "RabbitMQ credential fingerprint matches"
  assert_contains "$desc — RabbitMQ unverifiable diagnostic present" "$out" "cannot verify live broker credential"
  assert_not_contains "$desc — no RabbitMQ false [DRIFT] on env match" "$out" "[DRIFT] RabbitMQ"
}

echo "== Test 1: all credentials match (.env == container env == Redis requirepass cmd) =="
make_docker_stub "$V_MATCH" "$V_MATCH"
out="$(run_health)"
assert_contains "Redis fingerprint match reported" "$out" "Redis credential fingerprint matches running container"
assert_contains "RabbitMQ credential not attested (deferred probe, #153)" "$out" "cannot verify live broker credential"
assert_contains "MinIO fingerprint match reported" "$out" "MinIO credential fingerprint matches running container"
assert_not_contains "no DRIFT reported" "$out" "[DRIFT]"
assert_not_contains "no raw synthetic secret leaked" "$out" "$V_MATCH"

echo "== Test 2: container boot env drifted for Redis and MinIO =="
# RabbitMQ is excluded: boot-env metadata no longer produces a credential
# verdict for RabbitMQ (first-init-only provisioning, #153 AC-3) — a differing
# env value is correlation only, not evidence of live-broker drift.
make_docker_stub "$V_DRIFT" "$V_DRIFT"
out="$(run_health)"
assert_contains "Redis DRIFT reported" "$out" "[DRIFT] Redis"
assert_contains "MinIO DRIFT reported" "$out" "[DRIFT] MinIO"
assert_contains "MinIO drift is a match-failure, not an extraction failure" "$out" "does not match the credential the running container booted with"
assert_not_contains "RabbitMQ produces no credential verdict from boot metadata" "$out" "[DRIFT] RabbitMQ"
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


echo "== Test 8 (#153 AC-2): no sha256 tool on PATH — drift section is unverifiable =="
# GIVEN a PATH that contains neither shasum nor sha256sum
# WHEN health-check runs THEN every credential verdict is cannot-verify,
# the section emits the diagnostic naming the missing tool and the install
# hint, and no false [OK] or false [DRIFT] is produced for credentials.
DIGEST_MODE=no-digest
make_docker_stub "$V_MATCH" "$V_MATCH"
out="$(run_health)"
assert_contains "no-sha256: drift section marked unverifiable" "$out" "cannot verify (no sha256 tool available)"
assert_contains "no-sha256: diagnostic names install path" "$out" "Install sha256sum (GNU coreutils) or shasum"
assert_not_contains "no-sha256: no false credential [OK]" "$out" "credential fingerprint matches"
assert_not_contains "no-sha256: no false [DRIFT]" "$out" "[DRIFT]"
assert_not_contains "no-sha256: no raw synthetic secret leaked" "$out" "$V_MATCH"

echo "== Test 9 (#153 AC-2): sha256sum present, shasum absent — attestation works =="
# GIVEN only the fallback tool is on PATH
# WHEN health-check runs THEN fingerprints resolve normally (no cannot-verify
# from the digest layer) and normal match/drift verdicts are still produced.
DIGEST_MODE=sha256sum-only
make_docker_stub "$V_MATCH" "$V_MATCH"
out="$(run_health)"
assert_contains "sha256sum-only: Redis match attested" "$out" "Redis credential fingerprint matches"
assert_not_contains "sha256sum-only: no unverifiable verdict" "$out" "no sha256 tool available"

echo "== Test 10 (#153 AC-3): RabbitMQ credential verdict is unverifiable (deferred probe) =="
# GIVEN the RabbitMQ .env value matches the container boot env exactly
# WHEN attestation runs THEN no [OK] credential verdict is emitted for
# RabbitMQ (first-init-only provisioning makes boot env non-authoritative)
# and the cannot-verify diagnostic is present.
DIGEST_MODE=native
make_docker_stub "$V_MATCH" "$V_MATCH"
out="$(run_health)"
assert_rabbitmq_never_ok "RabbitMQ env-match case" "$out"

echo "== Test 11 (#153 AC-3): RabbitMQ boot-env mismatch produces no verdict either =="
# GIVEN the container boot env carries a different RabbitMQ credential
# WHEN attestation runs THEN neither [OK] nor [DRIFT] is emitted for the
# RabbitMQ application credential: boot metadata is non-authoritative, and
# no authenticated probe exists yet, so the verdict stays unverifiable.
make_docker_stub "$V_DRIFT" "$V_DRIFT"
out="$(run_health)"
assert_not_contains "RabbitMQ metadata mismatch emits no [OK]" "$out" "RabbitMQ credential fingerprint matches"
assert_not_contains "RabbitMQ metadata mismatch emits no [DRIFT] (no live verdict available)" "$out" "[DRIFT] RabbitMQ"
assert_contains "live-broker verdict stays unverifiable" "$out" \
  "cannot verify live broker credential"
assert_not_contains "no raw synthetic secret leaked" "$out" "$V_DRIFT"

echo ""
echo "Results: $PASS passed, $FAIL failed"
if [ "$FAIL" -gt 0 ]; then exit 1; fi
exit 0
