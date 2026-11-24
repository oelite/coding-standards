#!/bin/bash
# Offline regression tests for generate-secrets.sh OpenSearch credential safety.
# All runs use isolated temporary stack directories, synthetic fake values, and
# stub openssl; no real .env is read and no service/network is contacted.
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
    FAIL=$((FAIL + 1)); echo "  FAIL: $desc — expected: $needle"
  fi
}
assert_not_contains() {
  local desc="$1" hay="$2" needle="$3"
  if printf '%s' "$hay" | grep -qF -- "$needle"; then
    FAIL=$((FAIL + 1)); echo "  FAIL: $desc — unexpected: $needle"
  else
    PASS=$((PASS + 1)); echo "  PASS: $desc"
  fi
}

FAKE_COMPLIANT='FakeAa1!SyntheticValue42!'
FAKE_BAD='fake-value'

make_sandbox() {
  local name="$1"
  local dir="$WORKDIR/$name"
  mkdir -p "$dir/scripts" "$dir/bin"
  cp "$STACK_DIR/scripts/generate-secrets.sh" "$dir/scripts/"
  cp "$STACK_DIR/.env.example" "$dir/.env.example"
  # Stub openssl produces deterministic synthetic material. No actual random
  # secrets are generated or emitted during this test.
  cat > "$dir/bin/openssl" <<'STUB'
#!/bin/sh
printf 'syntheticofflinevalue0123456789'
STUB
  chmod +x "$dir/bin/openssl"
  printf 'PATH=%s/bin:%s\n' "$dir" "$PATH" > "$dir/env-path"
}
run_script() {
  local dir="$1"; shift
  ( cd "$dir" && PATH="$dir/bin:$PATH" bash scripts/generate-secrets.sh "$@" ) 2>&1
}

# Existing compliant value is preserved byte-for-byte by a plain run.
make_sandbox compliant
printf 'OPENSEARCH_PASSWORD=%s\nREDIS_PASSWORD=synthetic-redis\n' "$FAKE_COMPLIANT" > "$WORKDIR/compliant/.env"
out="$(run_script "$WORKDIR/compliant")"
actual="$(grep '^OPENSEARCH_PASSWORD=' "$WORKDIR/compliant/.env" | cut -d= -f2-)"
[ "$actual" = "$FAKE_COMPLIANT" ] && { PASS=$((PASS + 1)); echo '  PASS: compliant password preserved'; } || { FAIL=$((FAIL + 1)); echo '  FAIL: compliant password changed'; }
assert_not_contains 'compliant run output never emits fake password' "$out" "$FAKE_COMPLIANT"

# Existing non-compliant value refuses without modifying file and explains drift.
make_sandbox bad
printf 'OPENSEARCH_PASSWORD=%s\nREDIS_PASSWORD=synthetic-redis\n' "$FAKE_BAD" > "$WORKDIR/bad/.env"
before="$(shasum -a 256 "$WORKDIR/bad/.env" | cut -d' ' -f1)"
set +e
out="$(run_script "$WORKDIR/bad" 2>&1)"
status=$?
set -e
after="$(shasum -a 256 "$WORKDIR/bad/.env" | cut -d' ' -f1)"
[ "$status" -ne 0 ] && { PASS=$((PASS + 1)); echo '  PASS: non-compliant plain run refused'; } || { FAIL=$((FAIL + 1)); echo '  FAIL: non-compliant plain run accepted'; }
[ "$before" = "$after" ] && { PASS=$((PASS + 1)); echo '  PASS: refused run leaves .env unchanged'; } || { FAIL=$((FAIL + 1)); echo '  FAIL: refused run changed .env'; }
assert_contains 'warning explains first-init-only seeding' "$out" 'ONLY on first'
assert_contains 'warning explains credential drift' "$out" 'desynchronizes'
assert_not_contains 'warning never prints fake bad value' "$out" "$FAKE_BAD"

# Explicit confirmation permits existing invalid value only as supplied; it
# must not silently replace it with a newly generated credential.
make_sandbox confirmed
printf 'OPENSEARCH_PASSWORD=%s\nREDIS_PASSWORD=synthetic-redis\n' "$FAKE_BAD" > "$WORKDIR/confirmed/.env"
out="$(run_script "$WORKDIR/confirmed" --confirm-opensearch-rotation)"
actual="$(grep '^OPENSEARCH_PASSWORD=' "$WORKDIR/confirmed/.env" | cut -d= -f2-)"
[ "$actual" = "$FAKE_BAD" ] && { PASS=$((PASS + 1)); echo '  PASS: confirmation does not invent replacement'; } || { FAIL=$((FAIL + 1)); echo '  FAIL: confirmation changed supplied value'; }
assert_not_contains 'confirmed run output never emits fake bad value' "$out" "$FAKE_BAD"

# Existing empty value refuses even with --confirm-opensearch-rotation; there
# is no nonempty legacy value to preserve, so no other key may be rewritten
# around an unusable empty OpenSearch credential.
make_sandbox empty
printf 'OPENSEARCH_PASSWORD=\nREDIS_PASSWORD=synthetic-redis\nMONGO_ROOT_PASSWORD=synthetic-mongo\n' > "$WORKDIR/empty/.env"
before="$(shasum -a 256 "$WORKDIR/empty/.env" | cut -d' ' -f1)"
set +e
out="$(run_script "$WORKDIR/empty" --confirm-opensearch-rotation 2>&1)"
status=$?
set -e
after="$(shasum -a 256 "$WORKDIR/empty/.env" | cut -d' ' -f1)"
[ "$status" -ne 0 ] && { PASS=$((PASS + 1)); echo '  PASS: empty value refused even with confirmation'; } || { FAIL=$((FAIL + 1)); echo '  FAIL: empty value accepted with confirmation'; }
[ "$before" = "$after" ] && { PASS=$((PASS + 1)); echo '  PASS: empty-value confirmation leaves .env byte-identical'; } || { FAIL=$((FAIL + 1)); echo '  FAIL: empty-value confirmation rewrote .env'; }
assert_contains 'empty-value refusal names recovery procedure' "$out" 'admin credential drift'
assert_contains 'empty-value refusal forbids unusable admin' "$out" 'unusable'
assert_not_contains 'empty-value refusal never echoes other secrets' "$out" 'synthetic-redis'
assert_not_contains 'empty-value refusal never echoes other secrets' "$out" 'synthetic-mongo'

# A nonempty legacy value recovered from the seeded admin is preserved
# verbatim with explicit confirmation (documented recovery behavior).
make_sandbox legacy
FAKE_LEGACY='LegacyRecover3d!Value'
printf 'OPENSEARCH_PASSWORD=%s\nREDIS_PASSWORD=synthetic-redis\n' "$FAKE_LEGACY" > "$WORKDIR/legacy/.env"
out="$(run_script "$WORKDIR/legacy" --confirm-opensearch-rotation)"
actual="$(grep '^OPENSEARCH_PASSWORD=' "$WORKDIR/legacy/.env" | cut -d= -f2-)"
[ "$actual" = "$FAKE_LEGACY" ] && { PASS=$((PASS + 1)); echo '  PASS: recovered legacy value preserved with confirmation'; } || { FAIL=$((FAIL + 1)); echo '  FAIL: recovered legacy value altered'; }
assert_not_contains 'legacy confirmation output never emits fake value' "$out" "$FAKE_LEGACY"

# --rotate fails closed before any .env edit and prints runbook procedure.
make_sandbox rotate
printf 'OPENSEARCH_PASSWORD=%s\nREDIS_PASSWORD=synthetic-redis\n' "$FAKE_COMPLIANT" > "$WORKDIR/rotate/.env"
before="$(shasum -a 256 "$WORKDIR/rotate/.env" | cut -d' ' -f1)"
set +e
out="$(run_script "$WORKDIR/rotate" --rotate 2>&1)"
status=$?
set -e
after="$(shasum -a 256 "$WORKDIR/rotate/.env" | cut -d' ' -f1)"
[ "$status" -ne 0 ] && { PASS=$((PASS + 1)); echo '  PASS: --rotate requires live procedure'; } || { FAIL=$((FAIL + 1)); echo '  FAIL: --rotate proceeded'; }
[ "$before" = "$after" ] && { PASS=$((PASS + 1)); echo '  PASS: --rotate leaves .env unchanged'; } || { FAIL=$((FAIL + 1)); echo '  FAIL: --rotate changed .env'; }
assert_contains '--rotate documents Security API rotation' "$out" '_plugins/_security/api/user/admin'
assert_contains '--rotate documents compose env update' "$out" 'OPENSEARCH_PASSWORD'
assert_contains '--rotate documents Dashboards recreation' "$out" 'oelite-opensearch-dashboards'
assert_contains '--rotate documents health verification' "$out" './oelite-stack.sh health'
assert_not_contains '--rotate output never emits fake compliant value' "$out" "$FAKE_COMPLIANT"

# First-run generation creates a compliant value; only a fingerprint is
# inspected and output must not echo the generated value.
make_sandbox first
out="$(run_script "$WORKDIR/first")"
actual="$(grep '^OPENSEARCH_PASSWORD=' "$WORKDIR/first/.env" | cut -d= -f2-)"
bash -c '[[ "$1" =~ ^[A-Z][a-z][0-9][^A-Za-z0-9].{8,}[^A-Za-z0-9]$ ]]' _ "$actual" \
  && { PASS=$((PASS + 1)); echo '  PASS: first-run password is compliant'; } \
  || { FAIL=$((FAIL + 1)); echo '  FAIL: first-run password non-compliant'; }
fp="$(printf '%s' "$actual" | shasum -a 256 | cut -c1-12)"
assert_not_contains 'first-run output does not contain password fingerprint' "$out" "$fp"
assert_not_contains 'first-run output never emits generated value' "$out" "$actual"

echo "Results: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
