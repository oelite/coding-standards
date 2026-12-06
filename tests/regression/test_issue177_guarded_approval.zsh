#!/bin/zsh
# Offline #177 regression: opt-in guarded approval.
#
# Contract under test (cmd_mr_approve <project> <iid> <agent> --expect-sha <40-hex>):
#   * guarded success  -> the full reviewed SHA is sent as GitLab's native
#                         `sha` approve precondition, the acting credential is
#                         bound to the declared reviewer via a read-only
#                         GET /user probe, and the approval is only reported
#                         after the readback lists that reviewer;
#   * native 409       -> approval_sha_conflict, fail closed, no retry and no
#                         unguarded fallback (exactly one POST);
#   * unverifiable     -> transport / HTTP / malformed identity probe and
#                         unavailable / malformed readback all fail closed
#                         without a success claim;
#   * identity         -> a credential authenticating as another user fails
#                         closed before any approval request (identity_mismatch);
#   * malformed SHA    -> refused client-side before any credential or request;
#   * legacy           -> invocations without --expect-sha keep the exact
#                         unguarded behavior (empty body, no identity probe,
#                         unchanged classes and success message).
# No PAT value, request header, or response body may appear in diagnostics.
#
# Fully offline: the wrapper is sourced from a temp-dir copy with a stub
# environment, HTTP is intercepted by a curl stub. No Keychain or network use.
set -euo pipefail

wrapper="${0:A:h:h:h}/scripts/oelite-gitlab.sh"
repo=$(mktemp -d)
repo=${repo:A}
trap 'rm -rf -- "$repo"' EXIT

export OELITE_IDENTITY_AUDIT="$repo/identity-audit.log"
export GIT_CONFIG_GLOBAL=/dev/null
export GIT_CONFIG_SYSTEM=/dev/null
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR \
      GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES \
      GIT_CONFIG_COUNT GIT_AUTHOR_NAME GIT_AUTHOR_EMAIL GIT_COMMITTER_NAME GIT_COMMITTER_EMAIL

mkdir -p "$repo/cli"
cp "$wrapper" "$repo/cli/oelite-gitlab.sh"
cat > "$repo/cli/oelite-gitlab-env.sh" <<'EOF'
print reached > "$LOADER_MARKER"
curl() { print reached > "$API_MARKER"; return 99; }
export OELITE_GITLAB_HOST="https://gitlab.invalid"
export OELITE_GITLAB_API="https://gitlab.invalid/api/v4"
EOF
export LOADER_MARKER="$repo/loader" API_MARKER="$repo/api"
export OELITE_VALIDATE_PATS=false
source "$repo/cli/oelite-gitlab.sh" help >/dev/null
[[ -s "$LOADER_MARKER" && ! -e "$API_MARKER" ]]
print 'PASS: fixture startup loads only the stubbed environment'

PASS=0
FAIL=0
pass() { print "PASS: $1"; PASS=$((PASS + 1)); }
fail() { print "FAIL: $1"; FAIL=$((FAIL + 1)); }

HEAD_SHA='d85f43f1045fd4a2c9658cd0b2e3d58addd1742d'
MOVED_SHA='0badc0ffee1234567890abcdef1234567890abcd'

# ── Per-endpoint curl stub. The POST body (stdin) is captured verbatim. ──
CURL_LOG="$repo/curl.log"
PAT_STUB="fixture-reviewer-token"
get_pat() { print -r -- "$PAT_STUB"; }

POST_STATUS=201
POST_FAIL=0
PROBE_STATUS=200 PROBE_FAIL=0 PROBE_BODY='{"username":"grace.phanes"}'
APPROVALS_STATUS=200 APPROVALS_BODY=''
MR_STATUS=200 MR_BODY='{"iid":283,"sha":"'$HEAD_SHA'","author":{"username":"daniel.phanes"}}'

curl() {
  local -a a=("$@")
  local i method='' headerfile='' tmpfile=''
  for (( i = 1; i <= $#a; i++ )); do
    case "${a[i]}" in
      -D) headerfile="${a[i+1]}" ;;
      -o) tmpfile="${a[i+1]}" ;;
      --request) method="${a[i+1]}" ;;
    esac
  done
  local endpoint=''
  for (( i = 1; i <= $#a; i++ )); do
    case "${a[i]}" in
      http://*|https://*) endpoint="${a[i]}"; break ;;
    esac
  done
  : > "$headerfile"
  if [[ "$method" == POST ]]; then
    local body; body="$(cat)"
    print -r -- "POST $endpoint body=$body" >> "$CURL_LOG"
    : > "$tmpfile"
    if (( POST_FAIL )); then return 99; fi
    print -n -- "$POST_STATUS"
    return 0
  fi
  print -r -- "$method $endpoint" >> "$CURL_LOG"
  if [[ "$endpoint" == */user ]] && (( PROBE_FAIL )); then
    : > "$tmpfile"
    return 99
  fi
  local st body
  case "$endpoint" in
    */user)                        st="$PROBE_STATUS"     body="$PROBE_BODY" ;;
    # #289 evidence routes: the head-note and push-identity gates read MR notes
    # and branch commits before the approve POST. The head-note body cites the
    # CURRENT MR sha (read back from MR_BODY) so the 409 case — whose MR payload
    # carries the moved head — still passes the gate with matching evidence.
    */merge_requests/*/notes*)
      st=200
      local note_sha
      note_sha=$(printf '%s' "$MR_BODY" | python3 -c 'import json,sys
try: print(json.load(sys.stdin).get("sha",""))
except Exception: print("")')
      body=$(printf '[{"id":1,"system":false,"author":{"username":"grace.phanes"},"body":"reviewed at %s"}]' "$note_sha") ;;
    */merge_requests/*/commits*)   st=200 body='[{"id":"a1","author_email":"daniel@phanes.ltd","committer_email":"daniel@phanes.ltd"}]' ;;
    */merge_requests/*/approvals)  st="$APPROVALS_STATUS" body="$APPROVALS_BODY" ;;
    */merge_requests/*)            st="$MR_STATUS"        body="$MR_BODY" ;;
    *)                             st=404                 body='' ;;
  esac
  print -r -- "$body" > "$tmpfile"
  print -n -- "$st"
  return 0
}

approve_run() {
  RC=0
  : > "$CURL_LOG"
  OUT="$(cmd_mr_approve "$@" 2>&1)" || RC=$?
}
post_count() { grep -c '^POST ' "$CURL_LOG" || true; }
user_get_count() { grep -c '^GET .*/user$' "$CURL_LOG" || true; }
post_body() { sed -n 's/^POST [^ ]* body=//p' "$CURL_LOG"; }
assert_no_secrets() {
  if [[ "$OUT" != *'sk-fake-secret-value'* && "$OUT" != *'PRIVATE-TOKEN'* && "$OUT" != *"$PAT_STUB"* ]]; then
    pass "$1"
  else
    fail "$1 (secret or header material in output)"
  fi
}
record_reviewer() {
  APPROVALS_STATUS=200
  APPROVALS_BODY='{"approvals_required":0,"approved_by":[{"user":{"username":"grace.phanes"}}]}'
}
reset_stubs() {
  POST_STATUS=201; POST_FAIL=0
  PROBE_STATUS=200; PROBE_FAIL=0; PROBE_BODY='{"username":"grace.phanes"}'
  APPROVALS_STATUS=200; APPROVALS_BODY=''
  MR_STATUS=200; MR_BODY='{"iid":283,"sha":"'$HEAD_SHA'","author":{"username":"daniel.phanes"}}'
}

print '\n== #177: guarded exact-head success sends the sha precondition =='
reset_stubs; record_reviewer
approve_run oelite/test/repo 283 grace --expect-sha "$HEAD_SHA"
if [[ $RC -eq 0 ]]; then pass 'guarded approval at the reviewed head exits 0'; else fail "guarded approval refused: $OUT"; fi
if [[ "$OUT" == *'[OK]'* && "$OUT" == *"$HEAD_SHA"* && "$OUT" == *'guarded approval recorded'* ]]; then
  pass 'guarded success names the accepted sha precondition'
else
  fail "guarded success message missing binding: $OUT"
fi
if [[ "$(post_body)" == "{\"sha\": \"$HEAD_SHA\"}" ]]; then
  pass 'approve POST body carries exactly the native sha field'
else
  fail "unexpected POST body: $(post_body)"
fi
if [[ "$(user_get_count)" == "1" ]]; then pass 'guarded call probes GET /user once'; else fail "identity probe count: $(user_get_count)"; fi
if [[ "$(head -1 "$CURL_LOG")" == "GET https://gitlab.invalid/api/v4/user" ]]; then
  pass 'identity probe precedes the approval POST'
else
  fail "probe not first: $(head -1 "$CURL_LOG")"
fi
if [[ "$OUT" != *'unguarded'* ]]; then pass 'success does not advertise an unguarded fallback'; else fail 'success message mentions unguarded fallback'; fi
assert_no_secrets 'guarded success diagnostic carries no secrets'

print '\n== #177: --sha alias and uppercase SHA are equivalent =='
reset_stubs; record_reviewer
approve_run oelite/test/repo 283 grace --sha "${HEAD_SHA:u}"
if [[ $RC -eq 0 && "$(post_body)" == "{\"sha\": \"$HEAD_SHA\"}" ]]; then
  pass '--sha accepts and lowercases a full uppercase SHA'
else
  fail "alias/uppercase path failed: rc=$RC body=$(post_body)"
fi

print '\n== #177: a malformed SHA is refused client-side, before any request =='
reset_stubs
approve_run oelite/test/repo 283 grace --expect-sha 'd85f43f1'
if [[ $RC -ne 0 && "$OUT" == *'40-character hexadecimal'* ]]; then pass 'short SHA refused'; else fail "short SHA not refused: $OUT"; fi
approve_run oelite/test/repo 283 grace --expect-sha 'zz5f43f1045fd4a2c9658cd0b2e3d58addd1742d'
if [[ $RC -ne 0 && "$OUT" == *'40-character hexadecimal'* ]]; then pass 'non-hex SHA refused'; else fail "non-hex SHA not refused: $OUT"; fi
approve_run oelite/test/repo 283 grace --expect-sha
if [[ $RC -ne 0 && "$OUT" == *'40-character hexadecimal'* ]]; then pass 'missing SHA value refused'; else fail "empty SHA not refused: $OUT"; fi
if [[ ! -s "$CURL_LOG" ]]; then pass 'malformed SHA sent no request at all'; else fail "malformed SHA reached the network: $(cat "$CURL_LOG")"; fi

print '\n== #177: unknown options fail closed (no silent unguarded approval) =='
reset_stubs; record_reviewer
approve_run oelite/test/repo 283 grace --expect_sha "$HEAD_SHA"
if [[ $RC -ne 0 && "$OUT" == *'Unknown mr-approve option'* ]]; then pass 'mistyped flag refused'; else fail "mistyped flag accepted: $OUT"; fi
if [[ ! -s "$CURL_LOG" ]]; then pass 'unknown option sent no request'; else fail 'unknown option reached the network'; fi

print '\n== #177: native 409 head drift fails closed with no retry =='
reset_stubs
POST_STATUS=409; MR_BODY='{"iid":283,"sha":"'$MOVED_SHA'","author":{"username":"daniel.phanes"}}'
approve_run oelite/test/repo 283 grace --expect-sha "$HEAD_SHA"
if [[ $RC -ne 0 && "$OUT" == *'approval_sha_conflict'* ]]; then pass '409 classified approval_sha_conflict'; else fail "409 misclassified: $OUT"; fi
if [[ "$OUT" == *"$MOVED_SHA"* ]]; then pass '409 diagnostic reports the observed head'; else fail "observed head missing: $OUT"; fi
if [[ "$OUT" != *'[OK]'* ]]; then pass '409 claims no approval'; else fail '409 claimed success'; fi
if [[ "$(post_count)" == "1" ]]; then pass '409 sends exactly one POST (no retry)'; else fail "unexpected POST count: $(post_count)"; fi
assert_no_secrets '409 diagnostic carries no secrets'

print '\n== #177: identity binding refuses an unverifiable or foreign credential =='
reset_stubs
PROBE_FAIL=1
approve_run oelite/test/repo 283 grace --expect-sha "$HEAD_SHA"
if [[ $RC -ne 0 && "$OUT" == *'identity_probe_unverified'* ]]; then pass 'transport-failed probe fails closed'; else fail "probe transport misclassified: $OUT"; fi
if [[ "$(post_count)" == "0" ]]; then pass 'failed probe sends no approval'; else fail "failed probe still POSTed: $(post_count)"; fi

reset_stubs
PROBE_STATUS=500 PROBE_BODY='{"message":"boom"}'
approve_run oelite/test/repo 283 grace --expect-sha "$HEAD_SHA"
if [[ $RC -ne 0 && "$OUT" == *'identity_probe_http_500'* ]]; then pass 'non-200 probe fails closed'; else fail "probe HTTP misclassified: $OUT"; fi
if [[ "$(post_count)" == "0" ]]; then pass 'non-200 probe sends no approval'; else fail 'non-200 probe still POSTed'; fi

reset_stubs
PROBE_STATUS=200 PROBE_BODY='{"id":15}'
approve_run oelite/test/repo 283 grace --expect-sha "$HEAD_SHA"
if [[ $RC -ne 0 && "$OUT" == *'identity_probe_malformed'* ]]; then pass 'username-less probe fails closed'; else fail "probe malformed misclassified: $OUT"; fi

reset_stubs
PROBE_STATUS=200 PROBE_BODY='{"username":"emma.phanes"}'
approve_run oelite/test/repo 283 grace --expect-sha "$HEAD_SHA"
if [[ $RC -ne 0 && "$OUT" == *'identity_mismatch'* ]]; then pass 'credential of another user refused'; else fail "identity mismatch accepted: $OUT"; fi
if [[ "$OUT" == *'emma.phanes'* && "$OUT" == *'grace.phanes'* ]]; then pass 'mismatch names both the acting and declared identities'; else fail "mismatch identities missing: $OUT"; fi
if [[ "$(post_count)" == "0" ]]; then pass 'identity mismatch records no approval'; else fail 'identity mismatch still POSTed'; fi

print '\n== #177: guarded transport and read-back failures fail closed =='
reset_stubs
POST_FAIL=1
approve_run oelite/test/repo 283 grace --expect-sha "$HEAD_SHA"
if [[ $RC -ne 0 && "$OUT" == *'endpoint_transport'* ]]; then pass 'guarded transport failure fails closed'; else fail "guarded transport misclassified: $OUT"; fi
if [[ "$OUT" != *'[OK]'* ]]; then pass 'guarded transport failure claims no approval'; else fail 'transport failure claimed success'; fi

reset_stubs
record_reviewer; APPROVALS_STATUS=404; APPROVALS_BODY=''
# Grace review of !280 suspected a stale PROBE_BODY leaking from the
# username-less case above. reset_stubs already restores it, but set it
# explicitly so this case cannot depend on stub ordering.
PROBE_STATUS=200; PROBE_FAIL=0; PROBE_BODY='{"username":"grace.phanes"}'
approve_run oelite/test/repo 283 grace --expect-sha "$HEAD_SHA"
if [[ $RC -ne 0 && "$OUT" == *'approval_readback_unavailable'* ]]; then pass 'guarded readback outage fails closed'; else fail "guarded readback outage accepted: $OUT"; fi
if [[ "$(post_count)" == "1" ]]; then pass 'readback outage does not re-POST'; else fail "readback outage POST count: $(post_count)"; fi

reset_stubs
APPROVALS_STATUS=200; APPROVALS_BODY='not json at all'
approve_run oelite/test/repo 283 grace --expect-sha "$HEAD_SHA"
if [[ $RC -ne 0 && "$OUT" == *'approval_readback_malformed'* ]]; then pass 'guarded malformed readback fails closed'; else fail "guarded malformed readback accepted: $OUT"; fi

reset_stubs
APPROVALS_STATUS=200; APPROVALS_BODY='{"approvals_required":0,"approved_by":[{"user":{"username":"someone.else"}}]}'
approve_run oelite/test/repo 283 grace --expect-sha "$HEAD_SHA"
if [[ $RC -ne 0 && "$OUT" == *'approval_not_recorded'* ]]; then pass 'guarded readback without the reviewer fails closed'; else fail "guarded absent reviewer accepted: $OUT"; fi

print '\n== #177: legacy invocations (no --expect-sha) are unchanged =='
reset_stubs; record_reviewer
approve_run oelite/test/repo 283 grace
if [[ $RC -eq 0 ]]; then pass 'legacy approval at a green POST still exits 0'; else fail "legacy approval refused: $OUT"; fi
if [[ "$OUT" == *"[OK] MR !283 approved by grace (grace.phanes) — recorded approval verified via readback"* ]]; then
  pass 'legacy success message is byte-for-byte unchanged'
else
  fail "legacy success message drifted: $OUT"
fi
if [[ -z "$(post_body)" ]]; then pass 'legacy POST body stays empty (no sha field)'; else fail "legacy POST body changed: $(post_body)"; fi
if [[ "$(user_get_count)" == "0" ]]; then pass 'legacy path adds no identity probe'; else fail "legacy path probed /user: $(user_get_count)"; fi

reset_stubs
POST_STATUS=409
approve_run oelite/test/repo 283 grace
if [[ $RC -ne 0 && "$OUT" == *'endpoint_http_409'* ]]; then pass 'legacy 409 keeps the generic endpoint class'; else fail "legacy 409 class drifted: $OUT"; fi

reset_stubs
POST_STATUS=401; record_reviewer
approve_run oelite/test/repo 283 grace
if [[ $RC -ne 0 && "$OUT" == *'approval_already_recorded'* ]]; then pass 'legacy duplicate-approval classification (#320) preserved'; else fail "legacy #320 class lost: $OUT"; fi
if [[ "$(post_count)" == "1" ]]; then pass 'legacy duplicate sends exactly one POST'; else fail "legacy duplicate POST count: $(post_count)"; fi

print ""
print "Results: $PASS passed, $FAIL failed"
[[ $FAIL -eq 0 ]]
