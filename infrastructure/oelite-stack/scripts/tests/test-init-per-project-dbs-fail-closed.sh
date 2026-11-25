#!/bin/bash
# Offline regression tests for init-per-project-dbs.sh fail-closed semantics
# (#193, TASK-186a remediation of the #186 family).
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
#     the stub's environment but NEVER in the docker argv and NEVER in
#     stdout (no connection-string echo, no derived <user>_dev value);
#   - the script source contains no derived/default fallback for
#     MONGO_PROJECT_PASSWORD and no -u/-p argv auth.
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
SYN_ROOT_PASS='synthetic-root-pass'
SYN_PROJ_PASS='synthetic-proj-pass'
SYN_PROJ='synthetic-proj'
SYN_USER='oelite_synthetic-proj'

# clean_env — drop every credential name so each case starts hermetic.
clean_env() {
  unset MONGO_ROOT_USER MONGO_ROOT_PASSWORD MONGO_PROJECT_PASSWORD \
        MONGO_ADMIN_USER MONGO_ADMIN_PASS MONGO_PROJECT_DB \
        MONGO_PROJECT_USER MONGO_PROJECT_PASS MONGO_AUTHENTICATE
}

make_sandbox() {
  local name="$1"
  local dir="$WORKDIR/$name"
  mkdir -p "$dir/scripts" "$dir/bin"
  cp "$STACK_DIR/scripts/init-per-project-dbs.sh" "$dir/scripts/init-per-project-dbs.sh"
  chmod +x "$dir/scripts/init-per-project-dbs.sh"
  # Stub docker: append argv to the argv log; record the environment values
  # received (including credentials passed via `-e NAME`). Always succeeds so
  # the ping, ensure, and verification paths take the success path offline.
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
exit 0
STUB
  chmod +x "$dir/bin/docker"
  printf '%s\n' "$dir"
}

# run_case <dir> <project-db> — the caller prepares the environment (clean_env
# + exports) before invoking; the sandbox is entered here.
run_case() {
  local dir="$1" proj="$2"
  cd "$dir" && PATH="$dir/bin:$PATH" \
    bash ./scripts/init-per-project-dbs.sh "$proj" 2>&1
}

echo "== offline fail-closed regression: init-per-project-dbs.sh (#193) =="

# 1. Missing MONGO_PROJECT_PASSWORD -> exit 1, name-only error, no docker call.
dir="$(make_sandbox no-proj-pass)"
rm -f "$dir/docker.argv.log"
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
dir="$(make_sandbox empty-proj-pass)"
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

# 3. Missing MONGO_ROOT_PASSWORD -> exit 1, name-only error (existing guard
#    still holds after the change).
dir="$(make_sandbox no-root-pass)"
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

# 4. Positive path: all names present -> exit 0, environment transit, no
#    value on docker argv, no value echoed, no connection string emitted.
dir="$(make_sandbox happy-path)"
rm -f "$dir/docker.argv.log" "$dir/docker.env.log"
set +e
out="$(
  clean_env
  export MONGO_ROOT_USER=admin
  export MONGO_ROOT_PASSWORD=$SYN_ROOT_PASS
  export MONGO_PROJECT_PASSWORD=$SYN_PROJ_PASS
  run_case "$dir" "$SYN_PROJ"
)"
status=$?
set -e
[ "$status" -eq 0 ] && ok 'positive path exits 0' || bad "positive path exits $status (want 0)"
assert_contains 'project db name printed' "$out" "$SYN_PROJ"
assert_contains 'project user name printed' "$out" "$SYN_USER"
assert_not_contains 'project pass never echoed' "$out" "$SYN_PROJ_PASS"
assert_not_contains 'root pass never echoed' "$out" "$SYN_ROOT_PASS"
assert_not_contains 'no connection string emitted' "$out" 'mongodb://'
assert_not_contains 'no derived value emitted' "$out" "${SYN_USER}_dev"
argv_log="$(cat "$dir/docker.argv.log")"
env_log="$(cat "$dir/docker.env.log")"
assert_contains 'docker env transit uses bare -e NAME' "$argv_log" '-e MONGO_PROJECT_PASS '
assert_not_contains 'project pass never on docker argv' "$argv_log" "$SYN_PROJ_PASS"
assert_not_contains 'no -e NAME=value value-bearing shape' "$argv_log" 'MONGO_PROJECT_PASS='
assert_not_contains 'no -u/-p argv auth shape' "$argv_log" ' -p '
assert_contains 'project pass delivered via the environment' "$env_log" "MONGO_PROJECT_PASS=$SYN_PROJ_PASS"
assert_contains 'root pass delivered via the environment' "$env_log" "MONGO_ADMIN_PASS=$SYN_ROOT_PASS"

# 5. Source-level contract: no derived/default fallback remains in the
#    script, and the secret-on-argv shapes are gone.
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
if grep -q 'mongodb://' "$script"; then
  bad 'connection string echo removed from the script'
else
  ok 'connection string echo removed from the script'
fi
if grep -qE ' -p ' "$script"; then
  bad 'argv -p auth removed from the script'
else
  ok 'argv -p auth removed from the script'
fi
if bash -n "$script"; then ok 'bash -n init-per-project-dbs.sh clean'; else bad 'bash -n init-per-project-dbs.sh failed'; fi

echo "Results: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]