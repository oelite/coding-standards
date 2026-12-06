#!/usr/bin/env zsh
# Regression suite for #282: `mr-merge` reported "[ERROR] Failed to merge ...
# (HTTP 405): expected SHA <sha>; observed SHA unavailable" after a merge that
# verifiably SUCCEEDED (origin-auth !1564 / !1565).
#
# Root cause: GitLab answers the merge PUT with 405 Method Not Allowed when the
# MR is ALREADY merged. The wrapper classified every non-2xx PUT as failure
# without re-reading MR state, so a landed-but-unread PUT (or a concurrent
# merge winning the race) was misreported as a failure.
#
# Fix contract under test:
#   * 405 -> re-read state + sha; success (exit 0) ONLY when state=merged AND
#     the source sha equals --expect-sha, reported as "verified post-hoc" and
#     naming the merge commit for the audit record.
#   * 405 with the re-read showing NOT merged / a different sha / an unreadable
#     MR stays a fail-closed error (exit 1) — no success without verification.
#   * The merge PUT is NEVER retried (exactly one PUT in every case).
#   * The ordinary 200 path is unchanged (no spurious "verified post-hoc").
#
# Offline: cmd_mr_merge runs with stubbed api_get/api_put/api_post/get_pat;
# no network, no live merge.
#
# Run from anywhere:
#   coding-standards/scripts/tests/test-mr-merge-405-readback.sh

set -euo pipefail

SCRIPT_DIR="${0:A:h}"
WRAPPER="$SCRIPT_DIR/../oelite-gitlab.sh"

PASS=0
FAIL=0
pass() { print -P "  %F{green}[PASS]%f $1"; PASS=$((PASS + 1)); }
fail() { print -P "  %F{red}[FAIL]%f $1"; FAIL=$((FAIL + 1)); }

TMPROOT="$(mktemp -d "${TMPDIR:-/tmp}/oelite-merge-405-test.XXXXXX")"
trap 'rm -rf "$TMPROOT"' EXIT

# #254 identity audit must stay inside the throwaway fixture.
export OELITE_IDENTITY_AUDIT="$TMPROOT/identity-audit.log"
# Supply only synthetic credentials when the wrapper sources its environment.
export OELITE_VALIDATE_PATS=false

REVIEWED_SHA='76801c606a97b823b97b8da12152d3dcea2074d5'
OTHER_SHA='0123456789abcdef0123456789abcdef01234567'
MERGE_COMMIT='bfcda2483485c6e8cee26fe9f67209b0940a100f'

security() {
  [[ "$1" == find-generic-password ]] || return 1
  print -r -- 'offline-merge-fixture'
}

source "$WRAPPER" help >/dev/null

# #289/#278: offline attribution capture must be deterministic — the invoking
# session id is environment-dependent; this suite asserts the no-attribution
# merge shape (no attribution note POST), so the session chain is cleared once.
unset OPENCODE_SESSION_ID CLAUDE_CODE_SESSION_ID CLAUDE_SESSION_ID OELITE_SESSION_ID 2>/dev/null || true

# ---------------------------------------------------------------------------
# Transport stubs. `put_status` / `reread_*` drive the scenario; every MR GET
# BEFORE the PUT answers the pre-merge (opened) view, every MR GET AFTER the
# PUT answers the post-merge view — modelling the exact 405 read-back window.
# ---------------------------------------------------------------------------
CALL_LOG="$TMPROOT/calls.log"
NOTE_LOG="$TMPROOT/notes.log"

put_status=405
put_body=""
reread_status=200
reread_state=merged
reread_sha="$REVIEWED_SHA"
reread_commit="$MERGE_COMMIT"
put_done=0
notes_body="$(mktemp "$TMPROOT/notes.XXXXXX")"
print -r -- '[{"id": 1, "system": false, "created_at": "2026-11-24T10:00:00Z", "author": {"username": "grace.phanes"}, "body": "## PASS"}]' > "$notes_body"

mr_json_pre() {
  print -r -- "{\"state\": \"opened\", \"sha\": \"$REVIEWED_SHA\", \"head_pipeline\": {\"status\": \"success\", \"sha\": \"$REVIEWED_SHA\", \"created_at\": \"2026-11-24T12:00:00Z\"}, \"author\": {\"username\": \"daniel.phanes\"}, \"diff_refs\": {\"head_sha\": \"$REVIEWED_SHA\"}}"
}

mr_json_post() {
  print -r -- "{\"state\": \"$reread_state\", \"sha\": \"$reread_sha\", \"merge_commit_sha\": \"$reread_commit\", \"diff_refs\": {\"head_sha\": \"$reread_sha\"}}"
}

api_get() {
  if [[ "$1" == "/user" ]]; then
    _API_STATUS=200
    _API_RESPONSE='{"username":"emma.phanes","id":7}'
    return 0
  fi
  print -r -- "GET:$1" >> "$CALL_LOG"
  case "$1" in
    */approvals)
      _API_STATUS=200
      # Two distinct non-author exact-head approvals -> reviewer coverage met.
      _API_RESPONSE='{"approvals_required": 0, "approved_by": [{"user": {"username": "grace.phanes"}, "approved_at": "2026-11-24T12:00:00Z"}, {"user": {"username": "felix.phanes"}, "approved_at": "2026-11-24T12:00:00Z"}]}'
      return 0 ;;
    */changes)
      _API_STATUS=200
      _API_RESPONSE='{"changes":[{"old_path":"scripts/tooling.sh","new_path":"scripts/tooling.sh"}]}'
      return 0 ;;
    */notes*)
      _API_STATUS=200
      _API_RESPONSE="$(<"$notes_body")"
      return 0 ;;
    *)
      # The MR itself. Post-PUT re-read answers the post-merge view.
      _API_STATUS=200
      if (( put_done == 1 )); then
        _API_STATUS="$reread_status"
        _API_RESPONSE="$(mr_json_post)"
      else
        _API_RESPONSE="$(mr_json_pre)"
      fi
      return 0 ;;
  esac
}

api_put() {
  print -r -- "PUT:$1" >> "$CALL_LOG"
  put_done=1
  _API_STATUS="$put_status"
  _API_RESPONSE="$put_body"
  return 0
}

api_post() { print -r -- "POST:$1" >> "$CALL_LOG"; print -r -- "${3:-}" >> "$NOTE_LOG"; _API_STATUS=201; _API_RESPONSE='{"id": 424242}'; return 0; }
api_call() { print -r -- "unexpected:$1" >> "$CALL_LOG"; return 99; }
get_pat() { print -r -- 'stub-token'; }
get_gitlab_project_path() { print -r -- oelite/test/project; }

# Reset all scenario state and run one merge.
merge_run() {
  : > "$CALL_LOG"; : > "$NOTE_LOG"
  put_done=0; put_status=405; put_body='{"message": "405 Method Not Allowed"}'
  reread_status=200; reread_state=merged; reread_sha="$REVIEWED_SHA"; reread_commit="$MERGE_COMMIT"
  RC=0
  OUT=$(cmd_mr_merge oelite/test/project 999 emma --sha "$REVIEWED_SHA" 2>&1) || RC=$?
  PUT_COUNT=$(grep -c '^PUT:' "$CALL_LOG" || true)
}

print "Part A — #282: 405 merge PUT classified by verified read-back"

# A1 (AC2/AC3): 405 but the MR is verifiably merged at the expected SHA ->
# success, "verified post-hoc", merge commit named, exit 0, PUT not retried.
merge_run
if [[ $RC -eq 0 && "$OUT" == *'[OK] MR !999 merged by emma'* &&
      "$OUT" == *'verified post-hoc'* &&
      "$OUT" == *"Merge commit: $MERGE_COMMIT"* &&
      "$OUT" != *'[ERROR]'* ]]; then
  pass "A1 405 + re-read merged@expected SHA => success (verified post-hoc, merge commit named)"
else
  fail "A1 got rc=$RC out=$OUT"
fi
[[ "$PUT_COUNT" -eq 1 ]] && pass "A1b merge PUT sent exactly once (no auto-retry)" \
  || fail "A1b expected 1 PUT, got $PUT_COUNT"

# A2: the post-hoc success also records the SELF_VERDICT note path only when a
# self-verdict exists; here there is none, so assert no spurious note POST.
[[ ! -s "$NOTE_LOG" ]] && pass "A2 no spurious SELF_VERDICT note on clean post-hoc merge" \
  || fail "A2 unexpected note POST: $(cat "$NOTE_LOG")"

# A3 (constraint): 405 and the re-read still shows state=opened -> fail closed.
: > "$CALL_LOG"; : > "$NOTE_LOG"; put_done=0; put_status=405
reread_status=200; reread_state=opened; reread_sha="$REVIEWED_SHA"
RC=0; OUT=$(cmd_mr_merge oelite/test/project 999 emma --sha "$REVIEWED_SHA" 2>&1) || RC=$?
PUT_COUNT=$(grep -c '^PUT:' "$CALL_LOG" || true)
if [[ $RC -ne 0 && "$OUT" == *'[ERROR] Failed to merge'* && "$OUT" != *'verified post-hoc'* ]]; then
  pass "A3 405 + re-read state=opened => fail-closed error (never success)"
else
  fail "A3 got rc=$RC out=$OUT"
fi
[[ "$PUT_COUNT" -eq 1 ]] && pass "A3b merge PUT not retried on failure" \
  || fail "A3b expected 1 PUT, got $PUT_COUNT"

# A4 (constraint): 405, merged, but at a DIFFERENT sha than --expect-sha ->
# fail closed: a wrong-SHA merge is not the reviewed commit.
: > "$CALL_LOG"; : > "$NOTE_LOG"; put_done=0; put_status=405
reread_status=200; reread_state=merged; reread_sha="$OTHER_SHA"
RC=0; OUT=$(cmd_mr_merge oelite/test/project 999 emma --sha "$REVIEWED_SHA" 2>&1) || RC=$?
if [[ $RC -ne 0 && "$OUT" == *'[ERROR] Failed to merge'* && "$OUT" != *'verified post-hoc'* ]]; then
  pass "A4 405 + re-read merged@other SHA => fail-closed (expected-SHA mismatch)"
else
  fail "A4 got rc=$RC out=$OUT"
fi

# A5: 405 and the post-PUT re-read itself fails (HTTP 500) -> fail closed; the
# wrapper cannot verify, so it must not claim success.
: > "$CALL_LOG"; : > "$NOTE_LOG"; put_done=0; put_status=405
reread_status=500; reread_state=merged; reread_sha="$REVIEWED_SHA"
RC=0; OUT=$(cmd_mr_merge oelite/test/project 999 emma --sha "$REVIEWED_SHA" 2>&1) || RC=$?
if [[ $RC -ne 0 && "$OUT" == *'[ERROR] Failed to merge'* && "$OUT" != *'verified post-hoc'* ]]; then
  pass "A5 405 + unreadable re-read (HTTP 500) => fail-closed"
else
  fail "A5 got rc=$RC out=$OUT"
fi

# A6: ordinary 200 success path unchanged — merge proceeds, no post-hoc line,
# and the merge commit is still surfaced for the audit record.
: > "$CALL_LOG"; : > "$NOTE_LOG"; put_done=0; put_status=200
reread_status=200; reread_state=merged; reread_sha="$REVIEWED_SHA"; reread_commit="$MERGE_COMMIT"
put_body="{\"state\": \"merged\", \"sha\": \"$REVIEWED_SHA\", \"merge_commit_sha\": \"$MERGE_COMMIT\", \"diff_refs\": {\"head_sha\": \"$REVIEWED_SHA\"}}"
RC=0; OUT=$(cmd_mr_merge oelite/test/project 999 emma --sha "$REVIEWED_SHA" 2>&1) || RC=$?
PUT_COUNT=$(grep -c '^PUT:' "$CALL_LOG" || true)
if [[ $RC -eq 0 && "$OUT" == *'[OK] MR !999 merged by emma'* &&
      "$OUT" != *'verified post-hoc'* && "$OUT" == *"Merge commit: $MERGE_COMMIT"* ]]; then
  pass "A6 ordinary 200 path unchanged (no post-hoc marker, merge commit named)"
else
  fail "A6 got rc=$RC out=$OUT"
fi
[[ "$PUT_COUNT" -eq 1 ]] && pass "A6b 200 path sends exactly one PUT" \
  || fail "A6b expected 1 PUT, got $PUT_COUNT"

# A7: 409 keeps its diagnostic branch and stays fail-closed (unchanged axis).
: > "$CALL_LOG"; : > "$NOTE_LOG"; put_done=0; put_status=409; put_body='{"message":"sha mismatch"}'
RC=0; OUT=$(cmd_mr_merge oelite/test/project 999 emma --sha "$REVIEWED_SHA" 2>&1) || RC=$?
if [[ $RC -ne 0 && "$OUT" == *'[ERROR] Failed to merge'* && "$OUT" == *'source HEAD precondition'* ]]; then
  pass "A7 409 still fails closed with the HEAD-precondition hint (unchanged)"
else
  fail "A7 got rc=$RC out=$OUT"
fi

print ""
print "Results: $PASS passed, $FAIL failed"
if [[ $FAIL -ne 0 ]]; then
  exit 1
fi
exit 0