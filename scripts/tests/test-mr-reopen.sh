#!/usr/bin/env zsh
# Regression tests for issue #276 — sanctioned mr-reopen wrapper verb.
#
# Covers the issue acceptance criteria:
#   1. closed MR + reopen  -> opened at the SAME head, state printed
#   2. merged MR + reopen  -> refused, no write issued
#   3. opened MR + reopen  -> no-op reporting current state (not an error)
#   4. reopen records no approval/verdict, never merges or moves the head
#   5. operation is attributed to the caller's PAT (get_pat receives the agent)
# Plus fail-closed behaviour the gate relies on:
#   * API read failure      -> non-zero, no write
#   * write accepted but MR still closed -> non-zero (no false success)
#   * head moved on reopen  -> non-zero
#
# No network access: api_get/api_put are stubbed at the function boundary,
# exactly like the other wrapper regression suites.

emulate -L zsh
set -euo pipefail

SCRIPT_DIR="${0:A:h}"
WRAPPER="$SCRIPT_DIR/../oelite-gitlab.sh"

PASS=0
FAIL=0
pass() { print -P "  %F{green}[PASS]%f $1"; PASS=$((PASS + 1)); }
fail() { print -P "  %F{red}[FAIL]%f $1"; FAIL=$((FAIL + 1)); }

TMPROOT="$(mktemp -d "${TMPDIR:-/tmp}/oelite-mr-reopen-test.XXXXXX")"
TMPROOT="${TMPROOT:A}"
trap 'rm -rf "$TMPROOT"' EXIT

# Source the wrapper through `help` so the dispatcher does not run a command.
source "$WRAPPER" help >/dev/null
export OELITE_IDENTITY_AUDIT="$TMPROOT/identity-audit.log"
export OELITE_VALIDATE_PATS=false
get_pat() { print -r -- "$1" >> "$TMPROOT/pat.seen"; print -r -- "pat-for-$1"; }

# ── Stubs ─────────────────────────────────────────────────────────────
# Counters live in files: every command runs inside a command-substitution
# subshell, so in-memory arrays would never survive back to the assertions.
GET_STATUS=""; GET_BODY=""
PUT_STATUS=""; PUT_BODY=""
reset_writes() { : > "$TMPROOT/put.calls"; : > "$TMPROOT/put.bodies"; }
write_count() { awk 'END{print NR}' "$TMPROOT/put.calls" 2>/dev/null || print 0; }
last_body() { [[ -s "$TMPROOT/put.bodies" ]] && tail -1 "$TMPROOT/put.bodies" || print ''; }
reset_writes
api_get()  { _API_STATUS="$GET_STATUS"; _API_RESPONSE="$GET_BODY"; }
api_put()  { print -r -- "$1" >> "$TMPROOT/put.calls"; print -r -- "${3:-}" >> "$TMPROOT/put.bodies"; _API_STATUS="$PUT_STATUS"; _API_RESPONSE="$PUT_BODY"; }
api_post() { fail "mr-reopen must never POST"; }
api_delete() { fail "mr-reopen must never DELETE"; }
url_encode_path() { print -r -- "$1" }
api_error_hint() { :; }
identity_audit_run() { local fn="$4"; shift 4; "$fn" "$@" }   # run the impl without a durable log
mr_json() { print -r -- "{\"state\":\"$1\",\"sha\":\"$2\"}"; }

HEAD_A="aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"

# ── 1. closed MR reopens at the same head ─────────────────────────────
print "\nTEST 1 (#276): closed MR reopens and reports the same head"
GET_STATUS=200; GET_BODY="$(mr_json closed "$HEAD_A")"
PUT_STATUS=200; PUT_BODY="$(mr_json opened "$HEAD_A")"
reset_writes
RC=0
OUT="$(cmd_mr_reopen oelite/test/project 7 ethan 2>&1)" || RC=$?
if [[ $RC -eq 0 && "$OUT" == *"[OK] MR !7 reopened by ethan"* && "$OUT" == *"State: opened"* && "$OUT" == *"Head:  $HEAD_A"* ]]; then
  pass "reopen reports opened state at the same head"
else
  fail "unexpected reopen output (rc=$RC): $OUT"
fi
if [[ "$(write_count)" -eq 1 && "$(last_body)" == *'"state_event": "reopen"'* ]]; then
  pass "exactly one PUT carrying state_event=reopen"
else
  fail "unexpected write (calls=$(write_count), body=$(last_body))"
fi

# ── 2. merged MR is refused with no write ─────────────────────────────
print "\nTEST 2 (#276): merged MR is refused, no write issued"
GET_STATUS=200; GET_BODY="$(mr_json merged "$HEAD_A")"
reset_writes
RC=0
OUT="$(cmd_mr_reopen oelite/test/project 7 ethan 2>&1)" || RC=$?
if [[ $RC -ne 0 && "$OUT" == *"merged"* && "$OUT" == *"cannot be reopened"* ]]; then
  pass "merged MR refused with a clear reason"
else
  fail "merged MR not refused (rc=$RC): $OUT"
fi
if [[ "$(write_count)" -eq 0 ]]; then
  pass "no state change attempted on a merged MR"
else
  fail "a write was issued against a merged MR"
fi

# ── 3. already-open MR is a reporting no-op ───────────────────────────
print "\nTEST 3 (#276): already-open MR is a no-op, not an error"
GET_STATUS=200; GET_BODY="$(mr_json opened "$HEAD_A")"
reset_writes
RC=0
OUT="$(cmd_mr_reopen oelite/test/project 7 ethan 2>&1)" || RC=$?
if [[ $RC -eq 0 && "$OUT" == *"already open; nothing to do"* && "$OUT" == *"State: opened"* ]]; then
  pass "open MR reports current state without error"
else
  fail "open MR handled incorrectly (rc=$RC): $OUT"
fi
if [[ "$(write_count)" -eq 0 ]]; then
  pass "no write issued for an already-open MR"
else
  fail "unexpected write for an already-open MR"
fi

# ── 4. no approval/verdict language, no merge, head pinned ────────────
print "\nTEST 4 (#276): reopen never records consent, merges or moves the head"
GET_STATUS=200; GET_BODY="$(mr_json closed "$HEAD_A")"
PUT_STATUS=200; PUT_BODY="$(mr_json opened "$HEAD_A")"
RC=0
OUT="$(cmd_mr_reopen oelite/test/project 7 ethan 2>&1)" || RC=$?
if [[ $RC -eq 0 && "$OUT" == *"records no approval or verdict"* ]]; then
  pass "output states that no consent is recorded"
else
  fail "consent disclaimer missing (rc=$RC): $OUT"
fi
if [[ "$(last_body)" != *approv* && "$(last_body)" != *verdict* && "$(last_body)" != *merge* ]]; then
  pass "write body carries only the state event"
else
  fail "write body carries approval/verdict/merge material: $(last_body)"
fi
if [[ "$OUT" != *"Head:  $HEAD_A"* ]]; then
  fail "report does not pin the unchanged head"
else
  pass "report pins the unchanged head"
fi

# ── 5. read failure fails closed, no write ────────────────────────────
print "\nTEST 5 (#276): read failure fails closed with no write"
GET_STATUS=500; GET_BODY='{"message":"boom"}'
reset_writes
RC=0
OUT="$(cmd_mr_reopen oelite/test/project 7 ethan 2>&1)" || RC=$?
if [[ $RC -ne 0 && "$OUT" == *"Failed to read MR !7"* && "$(write_count)" -eq 0 ]]; then
  pass "read failure refused with no write"
else
  fail "read failure mishandled (rc=$RC, writes=$(write_count)): $OUT"
fi

# ── 6. write accepted but still closed -> fail closed ─────────────────
print "\nTEST 6 (#276): write that does not reopen fails closed"
GET_STATUS=200; GET_BODY="$(mr_json closed "$HEAD_A")"
PUT_STATUS=200; PUT_BODY="$(mr_json closed "$HEAD_A")"
RC=0
OUT="$(cmd_mr_reopen oelite/test/project 7 ethan 2>&1)" || RC=$?
if [[ $RC -ne 0 && "$OUT" == *"did not reopen"* && "$OUT" != *"[OK]"* ]]; then
  pass "no false success when the MR stays closed"
else
  fail "false success on an ineffective reopen (rc=$RC): $OUT"
fi

# ── 7. head moved during reopen -> fail closed ────────────────────────
print "\nTEST 7 (#276): head change during reopen fails closed"
GET_STATUS=200; GET_BODY="$(mr_json closed "$HEAD_A")"
PUT_STATUS=200; PUT_BODY="$(mr_json opened "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb")"
RC=0
OUT="$(cmd_mr_reopen oelite/test/project 7 ethan 2>&1)" || RC=$?
if [[ $RC -ne 0 && "$OUT" == *"head changed during reopen"* && "$OUT" != *"[OK]"* ]]; then
  pass "head move refused, no false success"
else
  fail "head move not refused (rc=$RC): $OUT"
fi

# ── 8. attribution: the caller's PAT is the one used ──────────────────
print "\nTEST 8 (#276): operation is attributed to the caller's PAT"
GET_STATUS=200; GET_BODY="$(mr_json closed "$HEAD_A")"
PUT_STATUS=200; PUT_BODY="$(mr_json opened "$HEAD_A")"
EXPECTED_PAT="pat-for-maya"
RC=0
OUT="$(cmd_mr_reopen oelite/test/project 7 maya 2>&1)" || RC=$?
if [[ $RC -eq 0 && "$OUT" == *"reopened by maya"* ]]; then
  pass "reopen attributed to maya"
else
  fail "attribution incorrect (rc=$RC): $OUT"
fi
if [[ "$(tail -1 "$TMPROOT/pat.seen" 2>/dev/null)" == "maya" ]]; then
  pass "the caller's PAT identity was the one loaded"
else
  fail "wrong identity loaded (last=$(tail -1 "$TMPROOT/pat.seen" 2>/dev/null), expected=maya)"
fi

print "\n════════════════════════════════════"
print "Passed: $PASS"
print "Failed: $FAIL"
print "════════════════════════════════════"
[[ $FAIL -eq 0 ]]