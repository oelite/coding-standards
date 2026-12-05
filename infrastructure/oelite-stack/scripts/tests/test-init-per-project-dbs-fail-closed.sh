#!/bin/bash
# Offline regression tests for init-per-project-dbs.sh (#193 fail-closed
# semantics; #272 mongosh 2.x SCRAM return-shape + connection-URI contract;
# #302 the project user is created/reconciled BEFORE SCRAM verification).
#
# Every run uses an isolated temporary sandbox, SYNTHETIC placeholder values,
# and a stubbed docker on PATH: no real .env is read, no service or network
# is contacted, and no real credential value appears anywhere. The stub
# records docker argv and the environment it receives so the value-transit
# contract can be asserted without contacting MongoDB:
#   - MONGO_PROJECT_PASSWORD absent/empty -> exit 1, name-only error, no
#     docker invocation, no fallback constructed;
#   - positive path -> every credential travels through the environment
#     (`-e NAME` with no `=value` on argv); the project password appears in
#     the stub's environment but NEVER in the docker argv;
#   - mongosh 2.x shape `{ok:1}` AND legacy numeric `1` both verify (#272);
#   - `{ok:0}` / a throwing shell still fails closed with no URI emitted;
#   - a successful run emits `<db>: mongodb://<user>:<pass>@<host>:<port>/<db>?authSource=<db>`
#     — the exact line the Apex runner and C# fixture parse;
#   - `--no-uri` suppresses the URI line.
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
assert_matches() {
  if printf '%s' "$2" | grep -qE -- "$3"; then ok "$1"; else bad "$1 — expected pattern: $3"; fi
}

# Synthetic fixture values. These are placeholders, not credentials.
SYN_ROOT_PASS='synthetic-root-pass'
SYN_PROJ_PASS='synthetic proj/pass'   # deliberate space + slash: proves URI encoding
SYN_PROJ='synthetic-proj'
SYN_USER='oelite_synthetic-proj'

# clean_env — drop every credential name so each case starts hermetic.
clean_env() {
  unset MONGO_ROOT_USER MONGO_ROOT_PASSWORD MONGO_PROJECT_PASSWORD \
        MONGO_ADMIN_USER MONGO_ADMIN_PASS MONGO_PROJECT_DB \
        MONGO_PROJECT_USER MONGO_PROJECT_PASS MONGO_AUTHENTICATE \
        OELITE_MONGO_HOST OELITE_MONGO_PORT
}

# make_sandbox <name> <auth-result-json> <exit-for-verification>
#   auth-result-json: what the stub prints for the SCRAM verification eval
#   verification-exit: 0 success, non-zero simulates mongosh throwing
make_sandbox() {
  local name="$1" auth_json="$2" verify_exit="$3"
  local dir="$WORKDIR/$name"
  mkdir -p "$dir/scripts" "$dir/bin"
  cp "$STACK_DIR/scripts/init-per-project-dbs.sh" "$dir/scripts/init-per-project-dbs.sh"
  chmod +x "$dir/scripts/init-per-project-dbs.sh"
  cat > "$dir/bin/docker" <<STUB
#!/bin/sh
printf 'CALL:%s\n' "\$*" >> "$dir/docker.argv.log"
{
  printf 'MONGO_ADMIN_USER=%s\n' "\${MONGO_ADMIN_USER:-<unset>}"
  printf 'MONGO_ADMIN_PASS=%s\n' "\${MONGO_ADMIN_PASS:-<unset>}"
  printf 'MONGO_PROJECT_DB=%s\n' "\${MONGO_PROJECT_DB:-<unset>}"
  printf 'MONGO_PROJECT_USER=%s\n' "\${MONGO_PROJECT_USER:-<unset>}"
  printf 'MONGO_PROJECT_PASS=%s\n' "\${MONGO_PROJECT_PASS:-<unset>}"
} >> "$dir/docker.env.log"
case "\$*" in
  *AUTH_RESULT=*)
    if [ "$verify_exit" -ne 0 ]; then
      echo "MongoServerError: Authentication failed." >&2
      exit "$verify_exit"
    fi
    printf 'AUTH_RESULT=%s\n' '$auth_json'
    ;;
  *encodeURIComponent*)
    printf '%s: mongodb://%s:%s@%s:%s/%s?authSource=%s\n' \
      "\${MONGO_PROJECT_DB}" "\${MONGO_PROJECT_USER}" \
      "synthetic%20proj%2Fpass" "\${OELITE_MONGO_HOST}" "\${OELITE_MONGO_PORT}" \
      "\${MONGO_PROJECT_DB}" "\${MONGO_PROJECT_DB}"
    ;;
esac
exit 0
STUB
  chmod +x "$dir/bin/docker"
  printf '%s\n' "$dir"
}

# run_case <dir> <project-db> [extra args...] — caller prepares env.
run_case() {
  local dir="$1" proj="$2"
  shift 2
  cd "$dir" && PATH="$dir/bin:$PATH" \
    bash ./scripts/init-per-project-dbs.sh "$proj" "$@" 2>&1
}

echo "== offline regression: init-per-project-dbs.sh (#193, #272) =="

# 1. Missing MONGO_PROJECT_PASSWORD -> exit 1, name-only error, no docker call.
dir="$(make_sandbox no-proj-pass '{"ok":1}' 0)"
set +e
out="$(
  clean_env
  export MONGO_ROOT_USER=admin
  export MONGO_ROOT_PASSWORD=$SYN_ROOT_PASS
  run_case "$dir" "$SYN_PROJ"
)"
status=$?
set -e
[ "$status" -eq 1 ] && ok 'missing project pass exits 1' || bad "missing project pass exits $status (want 1)"
assert_contains 'missing project pass error is name-only' "$out" 'MONGO_PROJECT_PASSWORD'
assert_not_contains 'missing project pass never leaks the synthetic root value' "$out" "$SYN_ROOT_PASS"
assert_not_contains 'missing project pass never emits a derived value' "$out" "${SYN_USER}_dev"
[ ! -s "$dir/docker.argv.log" ] && ok 'no docker call before env validation' || bad 'docker was invoked before env validation'

# 2. Empty MONGO_PROJECT_PASSWORD -> exit 1, name-only error.
dir="$(make_sandbox empty-proj-pass '{"ok":1}' 0)"
set +e
out="$(
  clean_env
  export MONGO_ROOT_USER=admin
  export MONGO_ROOT_PASSWORD=$SYN_ROOT_PASS
  export MONGO_PROJECT_PASSWORD=
  run_case "$dir" "$SYN_PROJ"
)"
status=$?
set -e
[ "$status" -eq 1 ] && ok 'empty project pass exits 1' || bad "empty project pass exits $status (want 1)"
assert_contains 'empty project pass error is name-only' "$out" 'MONGO_PROJECT_PASSWORD'

# 3. Missing MONGO_ROOT_PASSWORD -> exit 1, name-only error.
dir="$(make_sandbox no-root-pass '{"ok":1}' 0)"
set +e
out="$(
  clean_env
  export MONGO_PROJECT_PASSWORD=$SYN_PROJ_PASS
  run_case "$dir" "$SYN_PROJ"
)"
status=$?
set -e
[ "$status" -eq 1 ] && ok 'missing root pass exits 1' || bad "missing root pass exits $status (want 1)"
assert_contains 'missing root pass error is name-only' "$out" 'MONGO_ROOT_PASSWORD'

# 4. Positive path, mongosh 2.x object shape -> exit 0, URI emitted, env transit.
dir="$(make_sandbox happy-object '{"ok":1}' 0)"
set +e
out="$(
  clean_env
  export MONGO_ROOT_USER=admin
  export MONGO_ROOT_PASSWORD=$SYN_ROOT_PASS
  export MONGO_PROJECT_PASSWORD="$SYN_PROJ_PASS"
  export OELITE_MONGO_HOST=localhost
  export OELITE_MONGO_PORT=27017
  run_case "$dir" "$SYN_PROJ"
)"
status=$?
set -e
[ "$status" -eq 0 ] && ok 'object-shape auth exits 0 (#272)' || bad "object-shape auth exits $status (want 0)"
assert_contains 'project db name printed' "$out" "$SYN_PROJ"
assert_contains 'project user name printed' "$out" "$SYN_USER"
assert_matches 'consumer URI line emitted' "$out" "^${SYN_PROJ}: mongodb://${SYN_USER}:synthetic%20proj%2Fpass@localhost:27017/${SYN_PROJ}\\?authSource=${SYN_PROJ}$"
assert_not_contains 'root pass never echoed' "$out" "$SYN_ROOT_PASS"
assert_not_contains 'no derived value emitted' "$out" "${SYN_USER}_dev"
argv_log="$(cat "$dir/docker.argv.log")"
env_log="$(cat "$dir/docker.env.log")"
assert_contains 'docker env transit uses bare -e NAME' "$argv_log" '-e MONGO_PROJECT_PASS '
assert_not_contains 'project pass never on docker argv' "$argv_log" "$SYN_PROJ_PASS"
assert_not_contains 'no -e NAME=value value-bearing shape' "$argv_log" 'MONGO_PROJECT_PASS='
assert_not_contains 'no -u/-p argv auth shape' "$argv_log" ' -p '
assert_contains 'project pass delivered via the environment' "$env_log" "MONGO_PROJECT_PASS=$SYN_PROJ_PASS"

# #302: the project user is created/reconciled BEFORE the SCRAM verification.
# The stub answers the onboarding eval silently (exit 0), so the argv log's
# CALL order is execution order: the MONGO_AUTHENTICATE=1 onboarding exec must
# precede the AUTH_RESULT verification exec.
onb_line="$(grep -n 'MONGO_AUTHENTICATE=1' "$dir/docker.argv.log" | head -1 | cut -d: -f1)"
ver_line="$(grep -n 'AUTH_RESULT=' "$dir/docker.argv.log" | head -1 | cut -d: -f1)"
if [ -n "$onb_line" ] && [ -n "$ver_line" ] && [ "$onb_line" -lt "$ver_line" ]; then
  ok 'ensure_project_user runs before verify_project_auth (#302)'
else
  bad "ensure_project_user runs before verify_project_auth (#302) — onboarding line '${onb_line:-none}', verification line '${ver_line:-none}'"
fi

# 5. Legacy numeric shape still accepted (mongo shell compatibility).
dir="$(make_sandbox happy-numeric '1' 0)"
set +e
out="$(
  clean_env
  export MONGO_ROOT_USER=admin
  export MONGO_ROOT_PASSWORD=$SYN_ROOT_PASS
  export MONGO_PROJECT_PASSWORD="$SYN_PROJ_PASS"
  run_case "$dir" "$SYN_PROJ"
)"
status=$?
set -e
[ "$status" -eq 0 ] && ok 'legacy numeric auth shape exits 0' || bad "legacy numeric auth exits $status (want 0)"
assert_matches 'legacy shape still emits the consumer URI' "$out" "^${SYN_PROJ}: mongodb://"

# 6. ok:0 object -> fail closed, no URI.
dir="$(make_sandbox auth-denied '{"ok":0}' 0)"
set +e
out="$(
  clean_env
  export MONGO_ROOT_USER=admin
  export MONGO_ROOT_PASSWORD=$SYN_ROOT_PASS
  export MONGO_PROJECT_PASSWORD="$SYN_PROJ_PASS"
  run_case "$dir" "$SYN_PROJ"
)"
status=$?
set -e
[ "$status" -eq 1 ] && ok 'ok:0 result exits 1 (check discriminates)' || bad "ok:0 result exits $status (want 1)"
assert_contains 'ok:0 reports SCRAM verification failure' "$out" 'SCRAM verification failed'
assert_not_contains 'ok:0 emits no connection URI' "$out" 'mongodb://'

# 7. mongosh throw (non-zero exit) -> fail closed, no URI.
dir="$(make_sandbox auth-throws '{"ok":1}' 1)"
set +e
out="$(
  clean_env
  export MONGO_ROOT_USER=admin
  export MONGO_ROOT_PASSWORD=$SYN_ROOT_PASS
  export MONGO_PROJECT_PASSWORD="$SYN_PROJ_PASS"
  run_case "$dir" "$SYN_PROJ"
)"
status=$?
set -e
[ "$status" -eq 1 ] && ok 'throwing auth exits 1 (fail-closed preserved)' || bad "throwing auth exits $status (want 1)"
assert_not_contains 'throwing auth emits no connection URI' "$out" 'mongodb://'

# 8. --no-uri suppresses the URI for interactive runs.
dir="$(make_sandbox no-uri '{"ok":1}' 0)"
set +e
out="$(
  clean_env
  export MONGO_ROOT_USER=admin
  export MONGO_ROOT_PASSWORD=$SYN_ROOT_PASS
  export MONGO_PROJECT_PASSWORD="$SYN_PROJ_PASS"
  run_case "$dir" "$SYN_PROJ" --no-uri
)"
status=$?
set -e
[ "$status" -eq 0 ] && ok '--no-uri still succeeds' || bad "--no-uri exits $status (want 0)"
assert_not_contains '--no-uri emits no URI' "$out" 'mongodb://'
assert_contains '--no-uri explains the suppressed contract' "$out" 'NOT emitted'

# 9. Source-level contract: no derived fallback, no argv credential, and the
#    verification no longer compares db.auth() directly against the integer 1.
script="$STACK_DIR/scripts/init-per-project-dbs.sh"
if grep -qE '\$\{PROJECT_USER\}_dev' "$script"; then
  bad 'no derived project password remains in the script'
else
  ok 'no derived project password remains in the script'
fi
if grep -qE 'MONGO_PROJECT_PASSWORD:-[^}]' "$script"; then
  bad 'no MONGO_PROJECT_PASSWORD default remains in the script'
else
  ok 'no MONGO_PROJECT_PASSWORD default remains in the script'
fi
if grep -qE 'authResult !== 1' "$script"; then
  bad 'legacy `authResult !== 1` comparison removed (#272)'
else
  ok 'legacy `authResult !== 1` comparison removed (#272)'
fi
if grep -q 'AUTH_RESULT=' "$script"; then
  ok 'verification captures the serialized auth result'
else
  bad 'verification does not capture AUTH_RESULT'
fi
if grep -qE ' -p ' "$script"; then
  bad 'argv -p auth removed from the script'
else
  ok 'argv -p auth removed from the script'
fi
# #302: ensure_project_user must be DEFINED and CALLED — the original defect
# was a definition with no call site (the identifier appeared exactly once).
ensure_count="$(grep -c 'ensure_project_user' "$script")"
if [ "$ensure_count" -ge 2 ]; then
  ok "ensure_project_user is defined and called ($ensure_count occurrences) (#302)"
else
  bad "ensure_project_user defined but never called ($ensure_count occurrences) (#302)"
fi
if bash -n "$script"; then ok 'bash -n init-per-project-dbs.sh clean'; else bad 'bash -n init-per-project-dbs.sh failed'; fi

echo "Results: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
