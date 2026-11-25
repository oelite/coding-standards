#!/bin/bash
# Offline regression tests for the anchored single-name env reads in
# oelite-stack.sh repair-rabbitmq (#186, Emma 129327 unique item 1).
#
# Every run uses an isolated temporary sandbox, synthetic placeholder values,
# and a stubbed init-rabbitmq.sh on PATH: no real .env is read, no service or
# network is contacted, and no real credential value appears anywhere.
#
# Contract under test:
#   - repair-rabbitmq refuses to run when the stack .env is missing/empty, or
#     when any of RABBITMQ_DEFAULT_USER / RABBITMQ_DEFAULT_PASS /
#     RABBITMQ_PROJECT_PASSWORD is absent or empty; exit 1 with a NAME-ONLY
#     error and no invocation of init-rabbitmq.sh.
#   - the required names are read with anchored single-name reads
#     (`grep -E "^NAME=" ./.env | head -n 1 | cut -d= -f2-`), NOT by
#     sourcing the whole file: a name that is only a prefix of another, a
#     commented-out name, or an unrelated name is never picked up, and a value
#     that contains '=' is preserved verbatim.
#   - the whole .env is never sourced, so an unrelated name present in it is
#     never exported into the repair invocation.
#   - no credential value is ever printed by oelite-stack.sh on stdout/stderr.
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
  mkdir -p "$dir/scripts"
  # Copy the manager script into the sandbox so it runs relative to its own
  # directory (SCRIPT_DIR = the sandbox).
  cp "$STACK_DIR/oelite-stack.sh" "$dir/oelite-stack.sh"
  chmod +x "$dir/oelite-stack.sh"
  # Stub init-rabbitmq.sh: record the environment it receives, then succeed.
  # Values are written verbatim so the anchored-read contract can be asserted;
  # they are synthetic and the file lives in a temp dir.
  cat > "$dir/scripts/init-rabbitmq.sh" <<STUB
#!/bin/sh
{
  printf 'USER=%s\n' "\${RABBITMQ_DEFAULT_USER:-<unset>}"
  printf 'PASS=%s\n' "\${RABBITMQ_DEFAULT_PASS:-<unset>}"
  printf 'PROJ=%s\n' "\${RABBITMQ_PROJECT_PASSWORD:-<unset>}"
  printf 'UNRELATED=%s\n' "\${UNRELATED_NAME:-<unset>}"
} > "$dir/stub-seen.log"
exit 0
STUB
  chmod +x "$dir/scripts/init-rabbitmq.sh"
  printf '%s\n' "$dir"
}

# run a case: (dir, env-file-content, expected exit, expected stderr substring,
#              expect-stub-invoked boolean)
run_case() {
  local dir="$1" env_content="$2" want_status="$3" want_stderr="$4" want_stub="$5"
  rm -f "$dir/stub-seen.log"
  if [ -n "$env_content" ]; then
    printf '%s\n' "$env_content" > "$dir/.env"
  fi
  set +e
  out="$( cd "$dir" && RABBIT_HOST=localhost ./oelite-stack.sh repair-rabbitmq "$SYN_PROJ" 2>&1 )"
  status=$?
  set -e
  if [ "$status" -eq "$want_status" ]; then ok "exit $want_status"; else bad "exit $status (want $want_status)"; fi
  if [ -n "$want_stderr" ]; then
    if printf '%s' "$out" | grep -qF -- "$want_stderr"; then ok "stderr names $want_stderr"; else bad "stderr missing: $want_stderr"; fi
  fi
  # Name-only: when failing, the synthetic values must never leak.
  assert_not_contains "no synthetic value leak on failure" "$out" "$SYN_SUPER_PASS"
  assert_not_contains "no synthetic value leak on failure" "$out" "$SYN_PROJ_PASS"
  if [ "$want_stub" = "yes" ]; then
    if [ -f "$dir/stub-seen.log" ]; then ok "init stub invoked"; else bad "init stub not invoked"; fi
  else
    if [ -f "$dir/stub-seen.log" ]; then bad "init stub wrongly invoked"; else ok "init stub not invoked"; fi
  fi
}

echo "== offline anchored env_read regression: oelite-stack.sh repair-rabbitmq (#186, Emma 129327) =="
bash -n "$STACK_DIR/oelite-stack.sh" && ok "bash -n oelite-stack.sh clean" || bad "bash -n oelite-stack.sh failed"

# Case 1: .env missing entirely.
dir="$(make_sandbox no-env)"
run_case "$dir" "" 1 "stack .env not found" "no"

# Case 2: missing RABBITMQ_DEFAULT_USER.
dir="$(make_sandbox no-super-user)"
run_case "$dir" "RABBITMQ_DEFAULT_PASS=$SYN_SUPER_PASS
RABBITMQ_PROJECT_PASSWORD=$SYN_PROJ_PASS
" 1 "RABBITMQ_DEFAULT_USER is required" "no"

# Case 3: missing RABBITMQ_DEFAULT_PASS.
dir="$(make_sandbox no-super-pass)"
run_case "$dir" "RABBITMQ_DEFAULT_USER=$SYN_USER
RABBITMQ_PROJECT_PASSWORD=$SYN_PROJ_PASS
" 1 "RABBITMQ_DEFAULT_PASS is required" "no"

# Case 4: missing RABBITMQ_PROJECT_PASSWORD.
dir="$(make_sandbox no-proj-pass)"
run_case "$dir" "RABBITMQ_DEFAULT_USER=$SYN_USER
RABBITMQ_DEFAULT_PASS=$SYN_SUPER_PASS" 1 "RABBITMQ_PROJECT_PASSWORD is required" "no"

# Case 5: empty value.
dir="$(make_sandbox empty-proj-pass)"
run_case "$dir" "RABBITMQ_DEFAULT_USER=$SYN_USER
RABBITMQ_DEFAULT_PASS=$SYN_SUPER_PASS
RABBITMQ_PROJECT_PASSWORD=" 1 "RABBITMQ_PROJECT_PASSWORD is required" "no"

# Case 6: all present -> stub invoked, exact values exported, no value leak.
dir="$(make_sandbox all-present)"
run_case "$dir" "RABBITMQ_DEFAULT_USER=$SYN_USER
RABBITMQ_DEFAULT_PASS=$SYN_SUPER_PASS
RABBITMQ_PROJECT_PASSWORD=$SYN_PROJ_PASS
UNRELATED_NAME=should-not-be-exported" 0 "" "yes"
seen="$(cat "$dir/stub-seen.log")"
assert_contains "stub sees superuser user" "$seen" "USER=$SYN_USER"
assert_contains "stub sees superuser pass" "$seen" "PASS=$SYN_SUPER_PASS"
assert_contains "stub sees project pass" "$seen" "PROJ=$SYN_PROJ_PASS"
assert_contains "unrelated name is not exported" "$seen" "UNRELATED=<unset>"
# capture wrapper output explicitly for the value-free assertion
wrapped_out="$(cd "$dir" && RABBIT_HOST=localhost ./oelite-stack.sh repair-rabbitmq "$SYN_PROJ" 2>&1)"
assert_not_contains "wrapper stdout/stderr value-free (super pass)" "$wrapped_out" "$SYN_SUPER_PASS"
assert_not_contains "wrapper stdout/stderr value-free (proj pass)" "$wrapped_out" "$SYN_PROJ_PASS"

# Case 7: anchored read ignores a name that is only a prefix.
dir="$(make_sandbox prefix-decoy)"
run_case "$dir" "RABBITMQ_DEFAULT_USER_EXTRA=decoy
RABBITMQ_DEFAULT_USER=$SYN_USER
RABBITMQ_DEFAULT_PASS=$SYN_SUPER_PASS
RABBITMQ_PROJECT_PASSWORD=$SYN_PROJ_PASS
" 0 "" "yes"
seen="$(cat "$dir/stub-seen.log")"
assert_contains "prefix decoy ignored, real user used" "$seen" "USER=$SYN_USER"

# Case 8: commented-out name is ignored.
dir="$(make_sandbox commented)"
run_case "$dir" "# RABBITMQ_PROJECT_PASSWORD=commented
RABBITMQ_DEFAULT_USER=$SYN_USER
RABBITMQ_DEFAULT_PASS=$SYN_SUPER_PASS
RABBITMQ_PROJECT_PASSWORD=$SYN_PROJ_PASS
" 0 "" "yes"
seen="$(cat "$dir/stub-seen.log")"
assert_contains "commented line ignored, real value used" "$seen" "PROJ=$SYN_PROJ_PASS"

# Case 9: value containing '=' is preserved verbatim (anchored cut -d= -f2-).
dir="$(make_sandbox equals-value)"
run_case "$dir" "RABBITMQ_DEFAULT_USER=$SYN_USER
RABBITMQ_DEFAULT_PASS=a=b=c
RABBITMQ_PROJECT_PASSWORD=$SYN_PROJ_PASS
" 0 "" "yes"
seen="$(cat "$dir/stub-seen.log")"
assert_contains "equals-bearing value preserved" "$seen" "PASS=a=b=c"

echo ""
echo "Results: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ] && exit 0 || exit 1