#!/bin/bash
# Offline regression tests for init-minio.sh fail-closed semantics (#193,
# TASK-186a remediation of the #186 family).
#
# Every run uses an isolated temporary sandbox, SYNTHETIC placeholder values,
# and stubbed mc/seq/sleep on PATH: no real .env is read, no MinIO service or
# network is contacted, and no real credential value appears anywhere. The
# stub records mc argv and the temporary config file contents so the
# value-transit contract can be asserted without contacting a cluster:
#   - MINIO_ROOT_PASSWORD absent/empty -> exit 1, name-only error, no mc
#     invocation, no temporary config written, no fallback constructed;
#   - positive path -> the superuser password travels ONLY in the temporary
#     0600 mc config file; it NEVER appears on the mc argv and NEVER in
#     stdout/stderr; `mc alias set` (secret-on-argv) is not used; the
#     temporary config directory is removed on exit;
#   - the script source contains no derived/default fallback for
#     MINIO_ROOT_PASSWORD.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
STACK_DIR="$(cd "$SCRIPT_DIR/../.." && pwd)"
WORKDIR="$(mktemp -d)"
trap 'rm -rf "$WORKDIR"' EXIT

PASS=0
FAIL=0
ok()  { PASS=$((PASS + 1)); echo "  PASS: $1"; }
bad() { FAIL=$((FAIL + 1)); echo "  FAIL: $1"; }

assert_contains() {
  if printf '%s' "$2" | grep -qF -- "$3"; then ok "$1"; else bad "$1 — expected: $3"; fi
}
assert_not_contains() {
  if printf '%s' "$2" | grep -qF -- "$3"; then bad "$1 — unexpected: $3"; else ok "$1"; fi
}

# mode_is_private <octal-mode> — true only for an owner-only mode: every
# group/other permission bit must be zero. The secret-bearing config file must
# never be readable by another user, whatever the caller's umask was.
mode_is_private() {
  case "${1:-}" in
    [0-7]00) return 0 ;;
  esac
  return 1
}

# Synthetic fixture values. These are placeholders, not credentials.
SYN_PASS='synthetic-minio-pass'
SYN_USER='synthetic-admin'
SYN_BUCKET='oelite-synthetic-project'

make_sandbox() {
  local name="$1"
  local dir="$WORKDIR/$name"
  mkdir -p "$dir/bin" "$dir/tmp"
  cp "$STACK_DIR/scripts/init-minio.sh" "$dir/init-minio.sh"
  chmod +x "$dir/init-minio.sh"
  # Stub mc: append argv to the argv log; resolve --config-dir from argv and
  # copy the temporary config file into the config log so the transit
  # contract can be asserted. Always succeeds so the wait loop and the bucket
  # listing take the success path offline.
  cat > "$dir/bin/mc" <<STUB
#!/bin/sh
printf 'CALL:%s\n' "\$*" >> "$dir/mc.argv.log"
cfg=""
prev=""
for arg in "\$@"; do
  if [ "\$prev" = "--config-dir" ]; then cfg="\$arg"; fi
  prev="\$arg"
done
if [ -n "\$cfg" ] && [ -f "\$cfg/config.json" ]; then
  mode="\$(stat -c '%a' "\$cfg/config.json" 2>/dev/null || stat -f '%Lp' "\$cfg/config.json" 2>/dev/null)"
  {
    printf 'CFGFILE:%s\n' "\$cfg/config.json"
    cat "\$cfg/config.json"
    printf 'CFGMODE:%s\n' "\${mode:-unknown}"
  } >> "$dir/mc.config.log"
fi
exit 0
STUB
  # Stub seq/sleep so the wait loop runs exactly one offline iteration.
  printf '#!/bin/sh\necho 1\n' > "$dir/bin/seq"
  printf '#!/bin/sh\n' > "$dir/bin/sleep"
  chmod +x "$dir/bin/mc" "$dir/bin/seq" "$dir/bin/sleep"
  printf '%s\n' "$dir"
}

# leftover_config <tmp-dir> — prints any surviving oelite-mc config dirs.
leftover_config() {
  find "$1" -maxdepth 1 -name 'oelite-mc.*' 2>/dev/null
}

echo "== offline fail-closed regression: init-minio.sh (#193) =="

# 1. Missing MINIO_ROOT_PASSWORD -> exit 1, name-only error, no mc call,
#    no temporary config, no fallback value constructed.
dir="$(make_sandbox no-root-pass)"
rm -f "$dir/mc.argv.log"
set +e
out="$( unset MINIO_ROOT_USER MINIO_ROOT_PASSWORD MINIO_HOST MINIO_PORT
        cd "$dir" && TMPDIR="$dir/tmp" PATH="$dir/bin:$PATH" \
          MINIO_ROOT_USER="$SYN_USER" \
          sh ./init-minio.sh "$SYN_BUCKET" 2>&1 )"
status=$?
set -e
[ "$status" -eq 1 ] && ok 'missing superuser pass exits 1' || bad "missing superuser pass exits $status (want 1)"
assert_contains 'missing superuser pass error is name-only' "$out" 'MINIO_ROOT_PASSWORD'
assert_not_contains 'missing superuser pass never leaks a value' "$out" "$SYN_PASS"
[ ! -s "$dir/mc.argv.log" ] && ok 'no mc call before env validation' || bad 'mc was invoked before env validation'
[ -z "$(leftover_config "$dir/tmp")" ] && ok 'no temporary mc config written on failure' || bad 'temporary mc config written before env validation'

# 2. Empty MINIO_ROOT_PASSWORD -> exit 1, name-only error (empty is not a value).
dir="$(make_sandbox empty-root-pass)"
set +e
out="$( unset MINIO_ROOT_USER MINIO_ROOT_PASSWORD MINIO_HOST MINIO_PORT
        cd "$dir" && TMPDIR="$dir/tmp" PATH="$dir/bin:$PATH" \
          MINIO_ROOT_PASSWORD= \
          sh ./init-minio.sh "$SYN_BUCKET" 2>&1 )"
status=$?
set -e
[ "$status" -eq 1 ] && ok 'empty superuser pass exits 1' || bad "empty superuser pass exits $status (want 1)"
assert_contains 'empty superuser pass error is name-only' "$out" 'MINIO_ROOT_PASSWORD'
[ ! -s "$dir/mc.argv.log" ] && ok 'no mc call on empty pass' || bad 'mc was invoked on empty pass'

# 3. Positive path: all names present -> exit 0, config-file transit only,
#    no value on argv, no value echoed, temp config cleaned up. The caller's
#    umask is set to the worst case (000) so the 0600 guarantee is proven to be
#    explicit rather than inherited from the environment.
dir="$(make_sandbox happy-path)"
set +e
out="$( unset MINIO_ROOT_USER MINIO_ROOT_PASSWORD MINIO_HOST MINIO_PORT
        umask 000
        cd "$dir" && TMPDIR="$dir/tmp" PATH="$dir/bin:$PATH" \
          MINIO_ROOT_USER="$SYN_USER" MINIO_ROOT_PASSWORD="$SYN_PASS" \
          sh ./init-minio.sh "$SYN_BUCKET" 2>&1 )"
status=$?
set -e
[ "$status" -eq 0 ] && ok 'positive path exits 0' || bad "positive path exits $status (want 0)"
assert_contains 'bucket name printed' "$out" "$SYN_BUCKET"
assert_not_contains 'superuser pass never echoed' "$out" "$SYN_PASS"
assert_not_contains 'no URL bearing the credential' "$out" "$SYN_PASS@"
argv_log="$(cat "$dir/mc.argv.log")"
config_log="$(cat "$dir/mc.config.log")"
assert_contains 'mc runs with an isolated config dir' "$argv_log" '--config-dir'
assert_not_contains 'superuser pass never on mc argv' "$argv_log" "$SYN_PASS"
assert_not_contains 'no mc alias set (secret-on-argv shape)' "$argv_log" 'alias set'
assert_contains 'superuser pass travels in the temp config file' "$config_log" "$SYN_PASS"
# The failure diagnostic must name the OBSERVED mode, not just the expected one,
# so a future CI difference is diagnosable from the trace alone (pipeline 20956
# job 177949 reported only "expected: CFGMODE:600" with no observed value).
config_mode="$(printf '%s\n' "$config_log" | sed -n 's/^CFGMODE://p' | head -1)"
if [ "$config_mode" = "600" ]; then
  ok 'temp config file is mode 0600'
else
  bad "temp config file is mode 0600 — observed: ${config_mode:-<none>}"
fi
# Stronger, umask-independent property: no group or other permission bits.
if mode_is_private "$config_mode"; then
  ok 'temp config file has no group/other permission bits'
else
  bad "temp config file has group/other permission bits — observed: ${config_mode:-<none>}"
fi
[ -z "$(leftover_config "$dir/tmp")" ] && ok 'temporary mc config removed on exit' || bad 'temporary mc config survived the run'

# 4. Source-level contract: no derived/default fallback remains in the script,
#    and the secret-on-argv invocation shape is gone.
script="$STACK_DIR/scripts/init-minio.sh"
if grep -qE 'MINIO_ROOT_PASSWORD:-[^}]' "$script"; then
  bad 'no MINIO_ROOT_PASSWORD default remains in the script'
else
  ok 'no MINIO_ROOT_PASSWORD default remains in the script'
fi
if grep -qE '^[^#]*mc alias set' "$script"; then
  bad 'mc alias set (secret-on-argv) removed from the script'
else
  ok 'mc alias set (secret-on-argv) removed from the script'
fi
if grep -qE '\$\{[A-Z_]*PASSWORD:-[^}]+\}' "$script"; then
  bad 'no non-empty password default literal remains in the script'
else
  ok 'no non-empty password default literal remains in the script'
fi
if sh -n "$script"; then ok 'sh -n init-minio.sh clean'; else bad 'sh -n init-minio.sh failed'; fi

# 5. Self-test of the permission assertion: it must reject a looser mode,
#    otherwise the 0600 checks above would prove nothing.
if mode_is_private 644; then
  bad 'private-mode check accepted 0644 (the assertion is meaningless)'
else
  ok 'private-mode check rejects 0644'
fi
if mode_is_private 600; then ok 'private-mode check accepts 0600'; else bad 'private-mode check rejected 0600'; fi

echo "Results: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]