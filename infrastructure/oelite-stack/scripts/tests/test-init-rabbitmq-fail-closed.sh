#!/bin/bash
# Offline regression tests for init-rabbitmq.sh fail-closed semantics (#186).
#
# Every run uses an isolated temporary sandbox, SYNTHETIC placeholder values,
# and a stubbed curl/seq on PATH: no real .env is read, no service or network
# is contacted, and no real credential value appears anywhere. The stub
# records curl argv and stdin bodies locally so the value-transit contract can
# be asserted without contacting a broker:
#   - each required name (RABBITMQ_DEFAULT_USER, RABBITMQ_DEFAULT_PASS,
#     RABBITMQ_PROJECT_PASSWORD) absent/empty -> exit 1, name-only error,
#     no curl invocation, no fallback constructed;
#   - positive path -> every management-API PUT body travels via stdin
#     (--data-binary @-); the project password appears in the stdin body but
#     NEVER in the curl argv and NEVER in stdout (no connection-string echo);
#   - the permission grant stays scoped to the project vhost.
#
# Known accepted residual (Maya 128443 §1(g)): the superuser pair still
# travels on the curl argv via `-u user:pass` until that residual is removed;
# the test asserts the PROJECT password is argv-free and records the superuser
# argv presence explicitly so any tightening of that residual is a deliberate,
# visible change.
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

# Synthetic fixture values. These are placeholders, not credentials.
SYN_SUPER_PASS='synthetic-super-pass'
SYN_PROJ_PASS='synthetic-proj-pass'
SYN_USER='synthetic-admin'
SYN_PROJ='synthetic-proj'

make_sandbox() {
  local name="$1"
  local dir="$WORKDIR/$name"
  mkdir -p "$dir/bin"
  cp "$STACK_DIR/scripts/init-rabbitmq.sh" "$dir/init-rabbitmq.sh"
  chmod +x "$dir/init-rabbitmq.sh"
  # Stub curl: append argv to the argv log; when the body is read from stdin
  # (@-), capture it into the body log. Always succeeds so the wait loop and
  # every PUT take the success path offline.
  cat > "$dir/bin/curl" <<STUB
#!/bin/sh
printf 'CALL:%s\n' "\$*" >> "$dir/curl.argv.log"
for arg in "\$@"; do
  if [ "\$arg" = "@-" ]; then
    printf 'BODY[' >> "$dir/curl.body.log"
    cat >> "$dir/curl.body.log"
    printf ']\n' >> "$dir/curl.body.log"
  fi
done
exit 0
STUB
  # Stub seq so the wait loop runs exactly one offline iteration.
  printf '#!/bin/sh\necho 1\n' > "$dir/bin/seq"
  chmod +x "$dir/bin/curl" "$dir/bin/seq"
  printf '%s\n' "$dir"
}

# run_case <dir> <stdout+stderr capture var name> — env for the case is set by
# the caller inside a subshell; all RABBITMQ_* names are unset first so each
# case starts from a clean environment.
run_case() {
  local dir="$1" proj="$2"
  (
    unset RABBITMQ_DEFAULT_USER RABBITMQ_DEFAULT_PASS RABBITMQ_PROJECT_PASSWORD RABBIT_HOST
    cd "$dir" &&
      PATH="$dir/bin:$PATH" RABBIT_HOST=localhost \
        RABBITMQ_DEFAULT_USER="$SYN_USER" \
        RABBITMQ_DEFAULT_PASS="$SYN_SUPER_PASS" \
        RABBITMQ_PROJECT_PASSWORD="$SYN_PROJ_PASS" \
        sh ./init-rabbitmq.sh "$proj"
  ) 2>&1
}

echo "== offline fail-closed regression: init-rabbitmq.sh (#186) =="

# 1. Missing RABBITMQ_DEFAULT_PASS -> exit 1, name-only error, no curl call.
dir="$(make_sandbox no-super-pass)"
rm -f "$dir/curl.argv.log"
set +e
out="$( unset RABBITMQ_DEFAULT_USER RABBITMQ_DEFAULT_PASS RABBITMQ_PROJECT_PASSWORD RABBIT_HOST
        cd "$dir" && PATH="$dir/bin:$PATH" RABBIT_HOST=localhost \
          RABBITMQ_DEFAULT_USER="$SYN_USER" RABBITMQ_PROJECT_PASSWORD="$SYN_PROJ_PASS" \
          sh ./init-rabbitmq.sh "$SYN_PROJ" 2>&1 )"
status=$?
set -e
[ "$status" -eq 1 ] && ok 'missing superuser pass exits 1' || bad "missing superuser pass exits $status (want 1)"
assert_contains 'missing superuser pass error is name-only' "$out" 'RABBITMQ_DEFAULT_PASS'
assert_not_contains 'missing superuser pass never leaks the synthetic value' "$out" "$SYN_PROJ_PASS"
[ ! -s "$dir/curl.argv.log" ] && ok 'no curl call before env validation' || bad 'curl was invoked before env validation'

# 2. Missing RABBITMQ_PROJECT_PASSWORD -> exit 1, name-only error, no curl call
#    (proves the project-derived fallback pattern is gone).
dir="$(make_sandbox no-proj-pass)"
rm -f "$dir/curl.argv.log"
set +e
out="$( unset RABBITMQ_DEFAULT_USER RABBITMQ_DEFAULT_PASS RABBITMQ_PROJECT_PASSWORD RABBIT_HOST
        cd "$dir" && PATH="$dir/bin:$PATH" RABBIT_HOST=localhost \
          RABBITMQ_DEFAULT_USER="$SYN_USER" RABBITMQ_DEFAULT_PASS="$SYN_SUPER_PASS" \
          sh ./init-rabbitmq.sh "$SYN_PROJ" 2>&1 )"
status=$?
set -e
[ "$status" -eq 1 ] && ok 'missing project pass exits 1' || bad "missing project pass exits $status (want 1)"
assert_contains 'missing project pass error is name-only' "$out" 'RABBITMQ_PROJECT_PASSWORD'
[ ! -s "$dir/curl.argv.log" ] && ok 'no curl call on missing project pass' || bad 'curl was invoked on missing project pass'

# 3. Missing RABBITMQ_DEFAULT_USER -> exit 1, name-only error.
dir="$(make_sandbox no-super-user)"
set +e
out="$( unset RABBITMQ_DEFAULT_USER RABBITMQ_DEFAULT_PASS RABBITMQ_PROJECT_PASSWORD RABBIT_HOST
        cd "$dir" && PATH="$dir/bin:$PATH" RABBIT_HOST=localhost \
          RABBITMQ_DEFAULT_PASS="$SYN_SUPER_PASS" RABBITMQ_PROJECT_PASSWORD="$SYN_PROJ_PASS" \
          sh ./init-rabbitmq.sh "$SYN_PROJ" 2>&1 )"
status=$?
set -e
[ "$status" -eq 1 ] && ok 'missing superuser user exits 1' || bad "missing superuser user exits $status (want 1)"
assert_contains 'missing superuser user error is name-only' "$out" 'RABBITMQ_DEFAULT_USER'

# 4. Positive path: all names present -> exit 0, stdin transit, no value echo.
dir="$(make_sandbox happy-path)"
out="$(run_case "$dir" "$SYN_PROJ")"
status=$?
[ "$status" -eq 0 ] && ok 'positive path exits 0' || bad "positive path exits $status"
assert_contains 'vhost name printed' "$out" "vhost: /oelite/$SYN_PROJ"
assert_contains 'user name printed' "$out" "user: oelite_$SYN_PROJ"
assert_not_contains 'project password never echoed' "$out" "$SYN_PROJ_PASS"
assert_not_contains 'no connection string emitted' "$out" 'amqp://'
argv_log="$(cat "$dir/curl.argv.log")"
body_log="$(cat "$dir/curl.body.log")"
assert_contains 'PUT bodies use stdin transit (@-)' "$argv_log" '@-'
assert_contains 'project password travels in the stdin body' "$body_log" "$SYN_PROJ_PASS"
assert_not_contains 'project password never on curl argv' "$argv_log" "$SYN_PROJ_PASS"
assert_contains 'permission grant scoped to project vhost' "$argv_log" "/api/permissions/%2Foelite%2F$SYN_PROJ/oelite_$SYN_PROJ"
assert_contains 'permission body keeps vhost-local scope regexes' "$body_log" '"configure":".*","write":".*","read":".*"'
# Accepted residual, asserted so any change to it is deliberate and visible.
assert_contains 'superuser pair still on argv via -u (accepted residual, 128443 §1(g))' "$argv_log" "$SYN_SUPER_PASS"

echo "Results: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
