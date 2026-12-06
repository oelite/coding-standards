#!/bin/zsh
# Offline #320 regression: a live-token HTTP 401 from the approve endpoint must
# not be reported as a bare token failure when GitLab's actual rejection could
# be a duplicate approval — and must never be turned into a success claim.
#
# Observed fact (2026-11-24): mr-approve -> HTTP 401 for reviewer agents whose
# PAT passes GET /user and can write MR notes; the same approve endpoint
# succeeds under another agent's identity on the same MR; an approval for the
# reviewer may already be listed. Those facts are consistent with a duplicate
# rejection, but the approvals endpoint exposes no approval-time field, so the
# wrapper cannot bind a record to the current head.
#
# Contract under test (cmd_mr_approve, 401 path with GET /user -> 200):
#   * readback lists the reviewer            -> approval_already_recorded,
#                                               fail closed, refresh guidance,
#                                               no success claim, one POST only;
#   * readback lists no approval for reviewer-> endpoint_http_401_approve_anomaly,
#                                               fail closed (problem #162);
#   * readback unavailable/malformed         -> fail closed, no duplicate claim;
#   * token probe itself rejected            -> endpoint_http_401 (unchanged);
#   * 403 / 404 classes unchanged.
# No exit 0 on any 401: GitLab rejects duplicate re-approval with 401, and a
# 401 is not evidence that an approval exists at the current head.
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

# ── Per-endpoint curl stub. Routes GET by URL suffix; POST has one status. ──
CURL_LOG="$repo/curl.log"
PAT_STUB="fixture-reviewer-token"
get_pat() { print -r -- "$PAT_STUB"; }

POST_STATUS=401
PROBE_STATUS=200 PROBE_BODY='{"username":"grace.phanes"}'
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
  local endpoint="${a[-1]}"
  print -r -- "$method $endpoint" >> "$CURL_LOG"
  : > "$headerfile"
  if [[ "$method" == POST ]]; then
    : > "$tmpfile"
    print -n -- "$POST_STATUS"
    return 0
  fi
  local st body
  case "$endpoint" in
    */user)                        st="$PROBE_STATUS"     body="$PROBE_BODY" ;;
    # #289 evidence routes: serve head-note evidence (grace note citing the MR
    # sha) and commits not authored by grace so the head-note and push-identity
    # gates pass and the #320 duplicate-approval classification is exercised.
    */merge_requests/*/notes*)     st=200 body='[{"id":1,"system":false,"author":{"username":"grace.phanes"},"body":"reviewed at '$HEAD_SHA'"}]' ;;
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
  OUT="$(cmd_mr_approve oelite/test/repo 283 grace 2>&1)" || RC=$?
}
post_count() { grep -c '^POST ' "$CURL_LOG" || true; }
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

print '\n== #320: recorded reviewer approval is named, never claimed as current-head success =='
record_reviewer
approve_run
if [[ $RC -ne 0 ]]; then pass 'recorded approval + 401 refuses (fail closed)'; else fail 'recorded approval + 401 must not exit 0'; fi
if [[ "$OUT" == *'approval_already_recorded'* ]]; then pass 'recorded approval named approval_already_recorded'; else fail "classification missing: $OUT"; fi
if [[ "$OUT" != *'[OK]'* && "$OUT" != *'already approved'* ]]; then pass 'no success or at-head claim'; else fail 'recorded approval wrongly claimed as current'; fi
if [[ "$OUT" == *'oelite-gitlab.sh mr-unapprove oelite/test/repo 283 grace'* && "$OUT" == *'oelite-gitlab.sh mr-approve   oelite/test/repo 283 grace'* ]]; then
  pass 'recorded approval offers the exact unapprove -> approve refresh'
else
  fail "refresh guidance missing: $OUT"
fi
if [[ "$(post_count)" == "1" ]]; then pass 'exactly one POST (no second approval attempt)'; else fail "unexpected POST count: $(post_count)"; fi
assert_no_secrets 'recorded-approval diagnostic carries no secrets'

print '\n== #320: live token, no recorded approval → #162 anomaly (fail closed) =='
APPROVALS_STATUS=200
APPROVALS_BODY='{"approvals_required":0,"approved_by":[{"user":{"username":"someone.else"}}]}'
approve_run
if [[ $RC -ne 0 && "$OUT" == *'endpoint_http_401_approve_anomaly'* ]]; then pass 'absent record classified endpoint_http_401_approve_anomaly'; else fail "absent record misclassified: $OUT"; fi
if [[ "$OUT" == *'project membership'* && "$OUT" == *'not a duplicate approval'* ]]; then pass 'anomaly diagnostic is actionable and distinguishes itself'; else fail "anomaly diagnostic missing: $OUT"; fi
if [[ "$OUT" != *"Run 'oelite-gitlab.sh setup'"* ]]; then pass 'live-token anomaly does not misreport a token failure'; else fail 'anomaly still misreported as a PAT failure'; fi
if [[ "$OUT" != *'[OK]'* ]]; then pass 'anomaly claims no approval'; else fail 'anomaly claimed success'; fi

print '\n== #320: readback unavailable / malformed fail closed without a duplicate claim =='
APPROVALS_STATUS=404 APPROVALS_BODY=''
approve_run
if [[ $RC -ne 0 && "$OUT" == *'approval_readback_unavailable'* ]]; then pass 'unavailable readback refuses'; else fail "unavailable readback accepted: $OUT"; fi
if [[ "$OUT" != *'approval_already_recorded'* ]]; then pass 'unavailable readback claims no duplicate'; else fail 'unavailable readback guessed a duplicate'; fi

APPROVALS_STATUS=200 APPROVALS_BODY='not json at all'
approve_run
if [[ $RC -ne 0 && "$OUT" == *'approval_readback_unavailable'* ]]; then pass 'malformed readback refuses'; else fail "malformed readback accepted: $OUT"; fi

APPROVALS_STATUS=200 APPROVALS_BODY='{"approvals_required":0}'
approve_run
if [[ $RC -ne 0 && "$OUT" == *'approval_readback_unavailable'* ]]; then pass 'readback without approved_by refuses rather than assuming absence'; else fail "missing approved_by assumed: $OUT"; fi

print '\n== #320: the token probe itself rejected stays a genuine auth failure =='
record_reviewer
PROBE_STATUS=401 PROBE_BODY='{"message":"401 Unauthorized"}'
approve_run
if [[ $RC -ne 0 && "$OUT" == *'endpoint_http_401'* ]]; then pass 'dead token classified endpoint_http_401'; else fail "dead token misclassified: $OUT"; fi
if [[ "$OUT" == *"Run 'oelite-gitlab.sh setup'"* ]]; then pass 'dead token keeps the PAT-validity hint'; else fail 'dead token hint missing'; fi
if [[ "$OUT" != *'duplicate_approval'* && "$OUT" != *'approval_already_recorded'* ]]; then pass 'dead token is not mislabelled a duplicate approval'; else fail 'dead token wrongly labelled duplicate'; fi
if [[ "$(post_count)" == "1" ]]; then pass 'dead token sends no extra approval attempt'; else fail "unexpected POST count: $(post_count)"; fi
PROBE_STATUS=200 PROBE_BODY='{"username":"grace.phanes"}'

print '\n== #320: 403 / 404 stay permission and visibility failures (unchanged) =='
POST_STATUS=403
approve_run
if [[ $RC -ne 0 && "$OUT" == *'endpoint_http_403'* ]]; then pass 'HTTP 403 classified endpoint_http_403'; else fail "HTTP 403 misclassified: $OUT"; fi
POST_STATUS=404
approve_run
if [[ $RC -ne 0 && "$OUT" == *'endpoint_http_404'* ]]; then pass 'HTTP 404 classified endpoint_http_404'; else fail "HTTP 404 misclassified: $OUT"; fi

print ""
print "Results: $PASS passed, $FAIL failed"
[[ $FAIL -eq 0 ]]