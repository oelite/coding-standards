#!/bin/zsh
# Offline #138 regression: the three enforcement gaps from the !1297
# premature-merge incident that survived #165/#162/#131.
#
# Gap 1 (AC-1): mr-merge rejects any non-emma agent identity client-side,
#   fail-closed, before a single request is sent; no bypass exists.
# Gap 2: merging while the head pipeline is definitively FAILED requires the
#   explicit --i-understand-failed-pipeline override; running/unknown states
#   and missing evidence refuse even with the flag; the exact-head SHA and
#   independent-approval axes stay enforced.
# Gap 3: a fresh-approve HTTP 401 is classified with a read-only GET /user
#   probe using the same credential — a live token yields the #162 anomaly
#   class (endpoint_http_401_approve_anomaly); a rejected probe yields the
#   token-invalid class; a probe that fails before an HTTP response yields
#   the token_probe_unverified class. No approval is ever claimed from a
#   401 and no secret material is printed.
#
# Fully offline: the wrapper is sourced from a temp-dir copy with a stub
# environment, HTTP is intercepted with a curl stub, and no live approval
# probe or merge PUT is ever attempted. No Keychain or network access.
set -euo pipefail

wrapper="${0:A:h:h:h}/scripts/oelite-gitlab.sh"
repo=$(mktemp -d)
repo=${repo:A}
trap 'rm -rf -- "$repo"' EXIT

export OELITE_IDENTITY_AUDIT="$repo/identity-audit.log"
export GIT_CONFIG_GLOBAL=/dev/null
export GIT_CONFIG_SYSTEM=/dev/null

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

CURL_LOG="$repo/curl.log"
PAT_STUB="fixture-reviewer-token"

get_pat() { print -r -- "$PAT_STUB"; }

# Endpoint-keyed GET responses; PUT/POST share per-method status/body.
GET_MR_STATUS=200 GET_MR_BODY=''
GET_APPROVALS_STATUS=200 GET_APPROVALS_BODY=''
# #172 identity binding: the merge path probes GET /user under the caller's PAT
# and fails closed without a usable username. Every merge-path case here
# simulates emma (non-emma callers refuse at the #138 gate before any request),
# so the default probe response must authenticate as emma.phanes. Gap-3 cases
# override this stub explicitly for their own /user probes.
GET_USER_STATUS=200 GET_USER_BODY='{"username":"emma.phanes"}' GET_USER_RC=0
GET_NOTES_BODY='[]'
# #289 evidence stub: the mr-approve push-identity gate reads the branch
# commits; serve commits authored by the MR author (daniel), never by the
# approver (grace), so the gate passes and the gap-3 classification is reached.
GET_COMMITS_BODY='[{"id":"a1","author_email":"daniel@phanes.ltd","committer_email":"daniel@phanes.ltd"}]'
PUT_STATUS=200 PUT_BODY='' PUT_RC=0
POST_STATUS=201 POST_BODY='' POST_RC=0

curl() {
  local -a a=("$@")
  local i req='' ep='' headerfile='' tmpfile=''
  for (( i = 1; i <= $#a; i++ )); do
    case "${a[i]}" in
      -D) headerfile="${a[i+1]}" ;;
      -o) tmpfile="${a[i+1]}" ;;
      --request) req="${a[i+1]}"; ep="${a[i+2]}" ;;
    esac
  done
  local resp='' code=000 trc=0
  case "$req" in
    GET)
      case "$ep" in
        */approvals) resp="$GET_APPROVALS_BODY" code="$GET_APPROVALS_STATUS" ;;
        */changes)   resp='{"changes":[{"old_path":"scripts/tooling.sh","new_path":"scripts/tooling.sh"}]}' code=200 ;;  # #190c non-security diff
        */user)      resp="$GET_USER_BODY" code="$GET_USER_STATUS" trc="$GET_USER_RC" ;;
        */notes*)    resp="$GET_NOTES_BODY" code=200 ;;  # #173/#209: roster clearing verdict at the head
        */commits*)  resp="$GET_COMMITS_BODY" code=200 ;;  # #289: push-identity evidence for mr-approve
        *)           resp="$GET_MR_BODY" code="$GET_MR_STATUS" ;;
      esac ;;
    PUT) resp="$PUT_BODY" code="$PUT_STATUS" trc="$PUT_RC" ;;
    *)   resp="$POST_BODY" code="$POST_STATUS" trc="$POST_RC" ;;
  esac
  if [[ -n "$tmpfile" ]]; then
    if [[ -n "$resp" ]]; then print -r -- "$resp" > "$tmpfile"; else : > "$tmpfile"; fi
  fi
  print -r -- "$req $ep" >> "$CURL_LOG"
  if [[ "$req" != GET ]]; then
    # The merge PUT carries the reviewed SHA on stdin; log it for assertions.
    local payload=''
    payload=$(cat)
    if [[ -n "$payload" ]]; then print -r -- "$req-DATA $payload" >> "$CURL_LOG"; fi
  fi
  (( trc != 0 )) && return "$trc"
  print -n -- "$code"
  return 0
}

# ── Merge-path fixtures ─────────────────────────────────────────────
SHA=$(printf 'a%.0s' {1..40})
PIPELINE_CREATED='2026-11-24T00:00:00Z'
APPROVED_AT='2026-11-24T01:00:00Z'
mr_endpoint='/projects/oelite%2Fexample/merge_requests/99'
mr_url="https://gitlab.invalid/api/v4$mr_endpoint"
MR_JSON=$(printf '{"iid":99,"state":"opened","sha":"%s","author":{"username":"daniel.phanes"},"head_pipeline":{"id":7,"sha":"%s","status":"%s","created_at":"%s"},"diff_refs":{"head_sha":"%s"}}' "$SHA" "$SHA" success "$PIPELINE_CREATED" "$SHA")
FAILED_MR_JSON=${MR_JSON/\"status\":\"success\"/\"status\":\"failed\"}
RUNNING_MR_JSON=${MR_JSON/\"status\":\"success\"/\"status\":\"running\"}
PENDING_MR_JSON=${MR_JSON/\"status\":\"success\"/\"status\":\"pending\"}
CANCELED_MR_JSON=${MR_JSON/\"status\":\"success\"/\"status\":\"canceled\"}
NO_PIPELINE_MR_JSON=$(printf '{"iid":99,"state":"opened","sha":"%s","author":{"username":"daniel.phanes"},"head_pipeline":null,"diff_refs":{"head_sha":"%s"}}' "$SHA" "$SHA")
# FAILED head pipeline whose pipeline sha is a DIFFERENT head: the override
# is status-axis-only, so this must still refuse on the pipeline_sha axis.
OTHER_SHA=$(printf 'b%.0s' {1..40})
FAILED_OTHER_SHA_MR_JSON=$(printf '{"iid":99,"state":"opened","sha":"%s","author":{"username":"daniel.phanes"},"head_pipeline":{"id":7,"sha":"%s","status":"failed","created_at":"%s"},"diff_refs":{"head_sha":"%s"}}' "$SHA" "$OTHER_SHA" "$PIPELINE_CREATED" "$SHA")
APPROVALS_JSON=$(printf '{"approvals_required":0,"approved_by":[{"user":{"username":"grace.phanes"},"approved_at":"%s"},{"user":{"username":"felix.phanes"},"approved_at":"%s"}]}' "$APPROVED_AT" "$APPROVED_AT")
APPROVALS_EMPTY='{"approvals_required":0,"approved_by":[]}'
# #209: consent is positive evidence. This fixture is one bare roster clearing
# verdict (grace) at the reviewed head, so the merge path has real verdict
# evidence; a zero-verdict history now refuses (see the #209 case below).
# #289: a second, non-verdict grace note cites the head SHA — the mr-approve
# head-note rule consumes it (a review note at this head) while the verdict
# classifier leaves a no-verdict-token note inert, so "## PASS" stays grace's
# latest verdict statement.
NOTES_CLEAR_JSON='[{"id":900001,"system":false,"created_at":"2026-11-24T00:30:00Z","author":{"username":"grace.phanes"},"body":"## PASS"},{"id":900002,"system":false,"created_at":"2026-11-24T00:35:00Z","author":{"username":"grace.phanes"},"body":"reviewed at '$SHA'"}]'
MERGED_JSON=$(printf '{"state":"merged","sha":"%s","diff_refs":{"head_sha":"%s"}}' "$SHA" "$SHA")

reset_merge_fixture() {
  : > "$CURL_LOG"
  GET_MR_STATUS=200 GET_MR_BODY="$MR_JSON"
  GET_APPROVALS_STATUS=200 GET_APPROVALS_BODY="$APPROVALS_JSON"
  GET_USER_STATUS=200 GET_USER_BODY='{"username":"emma.phanes"}' GET_USER_RC=0
  GET_NOTES_BODY="$NOTES_CLEAR_JSON"
  PUT_STATUS=200 PUT_BODY="$MERGED_JSON" PUT_RC=0
  POST_STATUS=201 POST_BODY='' POST_RC=0
}

http_calls() { grep -cE '^(GET|PUT|POST) ' "$CURL_LOG" || true; }
merge_puts() { grep -cE "^PUT $mr_url/merge( |$)" "$CURL_LOG" || true; }

# ────────────────────────────────────────────────────────────────────
# Gap 1 (AC-1): non-emma identities are rejected before any request.
# ────────────────────────────────────────────────────────────────────
for invoker in grace felix daniel; do
  reset_merge_fixture
  rc=0
  out=$(cmd_mr_merge oelite/example 99 "$invoker" --expect-sha "$SHA" 2>&1) || rc=$?
  if [[ $rc -ne 0 && "$out" == *'mr-merge is Emma-only'* && "$out" == *"$invoker"* && "$out" == *'No request was sent'* ]]; then
    pass "gap 1: $invoker identity rejected with the Emma-only diagnostic"
  else
    fail "gap 1: $invoker rejection (rc=$rc, out=$out)"
  fi
  if [[ $(http_calls) -eq 0 ]]; then
    pass "gap 1: $invoker rejection sent no HTTP request"
  else
    fail "gap 1: $invoker rejection reached the API ($(cat "$CURL_LOG"))"
  fi
done

# The emma identity (explicit) passes the gate and reaches exactly one PUT.
reset_merge_fixture
rc=0
out=$(cmd_mr_merge oelite/example 99 emma --expect-sha "$SHA" 2>&1) || rc=$?
if [[ $rc -eq 0 && "$out" == *'[OK] MR !99 merged by emma'* && $(merge_puts) -eq 1 ]]; then
  pass 'gap 1: emma identity passes the gate and merges once'
else
  fail "gap 1: emma merge path broken (rc=$rc, out=$out, log=$(cat "$CURL_LOG"))"
fi

# No bypass: the human-maintenance escape must not unlock non-emma merges.
reset_merge_fixture
rc=0
out=$(OELITE_HUMAN=1 cmd_mr_merge oelite/example 99 grace --expect-sha "$SHA" 2>&1) || rc=$?
if [[ $rc -ne 0 && "$out" == *'mr-merge is Emma-only'* && $(http_calls) -eq 0 ]]; then
  pass 'gap 1: OELITE_HUMAN=1 does not bypass the Emma-only gate'
else
  fail "gap 1: bypass leaked through OELITE_HUMAN (rc=$rc, out=$out)"
fi

# ────────────────────────────────────────────────────────────────────
# Gap 2: failed head pipeline requires the explicit override; other
# non-success states refuse even with it; axes stay enforced.
# ────────────────────────────────────────────────────────────────────
# Failed pipeline without the flag: refused, no PUT, hint names the flag.
reset_merge_fixture
GET_MR_BODY="$FAILED_MR_JSON"
rc=0
out=$(cmd_mr_merge oelite/example 99 emma --expect-sha "$SHA" 2>&1) || rc=$?
if [[ $rc -ne 0 && "$out" == *"head pipeline is 'failed'"* &&
      "$out" == *'--i-understand-failed-pipeline'* && "$out" == *'No merge sent'* ]] &&
   [[ $(merge_puts) -eq 0 ]]; then
  pass 'gap 2: failed pipeline refuses without the override and names the flag'
else
  fail "gap 2: failed-pipeline refusal wrong (rc=$rc, out=$out)"
fi

# Failed pipeline WITH the flag: proceeds, warns, still merges on the SHA.
reset_merge_fixture
GET_MR_BODY="$FAILED_MR_JSON"
rc=0
out=$(cmd_mr_merge oelite/example 99 emma --expect-sha "$SHA" --i-understand-failed-pipeline 2>&1) || rc=$?
if [[ $rc -eq 0 && "$out" == *'[WARN] MR !99 head pipeline is FAILED'* &&
      "$out" == *'--i-understand-failed-pipeline'* && "$out" == *'[OK] MR !99 merged by emma'* ]] &&
   [[ $(merge_puts) -eq 1 ]]; then
  pass 'gap 2: failed pipeline merges only under the explicit override with a warning'
else
  fail "gap 2: override path wrong (rc=$rc, out=$out)"
fi
if grep -qE "^PUT-DATA .*\"sha\": \"$SHA\"" "$CURL_LOG"; then
  pass 'gap 2: override merge PUT still carries the reviewed SHA'
else
  fail "gap 2: override merge PUT payload missing the reviewed SHA ($(cat "$CURL_LOG"))"
fi

# Running pipeline with the flag: still refused (fail closed).
reset_merge_fixture
GET_MR_BODY="$RUNNING_MR_JSON"
rc=0
out=$(cmd_mr_merge oelite/example 99 emma --expect-sha "$SHA" --i-understand-failed-pipeline 2>&1) || rc=$?
if [[ $rc -ne 0 && "$out" == *"head pipeline is 'running'"* && $(merge_puts) -eq 0 ]]; then
  pass 'gap 2: running pipeline refuses even with the override'
else
  fail "gap 2: running-state override leaked (rc=$rc, out=$out)"
fi

# Missing pipeline evidence with the flag: still refused (fail closed).
reset_merge_fixture
GET_MR_BODY="$NO_PIPELINE_MR_JSON"
rc=0
out=$(cmd_mr_merge oelite/example 99 emma --expect-sha "$SHA" --i-understand-failed-pipeline 2>&1) || rc=$?
if [[ $rc -ne 0 && "$out" == *'no head pipeline evidence'* && $(merge_puts) -eq 0 ]]; then
  pass 'gap 2: missing pipeline evidence refuses even with the override'
else
  fail "gap 2: missing-pipeline override leaked (rc=$rc, out=$out)"
fi

# Override does not weaken the approval axis: zero approvals still refuse.
reset_merge_fixture
GET_MR_BODY="$FAILED_MR_JSON"
GET_APPROVALS_BODY="$APPROVALS_EMPTY"
rc=0
out=$(cmd_mr_merge oelite/example 99 emma --expect-sha "$SHA" --i-understand-failed-pipeline 2>&1) || rc=$?
if [[ $rc -ne 0 && "$out" == *'zero recorded approvals'* && $(merge_puts) -eq 0 ]]; then
  pass 'gap 2: override keeps the independent-approval axis enforced'
else
  fail "gap 2: approval axis weakened under override (rc=$rc, out=$out)"
fi

# #209: verdict absence is fail-closed on the same path. With approvals_required=0,
# a green/overridden pipeline and ZERO verdict notes there is no reviewer consent:
# refuse verdict_absent naming the head and send no PUT.
reset_merge_fixture
GET_NOTES_BODY='[]'
GET_MR_BODY="$FAILED_MR_JSON"
rc=0
out=$(cmd_mr_merge oelite/example 99 emma --expect-sha "$SHA" --i-understand-failed-pipeline 2>&1) || rc=$?
if [[ $rc -ne 0 && "$out" == *"NO recognised clearing verdict at the reviewed SHA $SHA"* &&
      "$out" == *'verdict_absent'* && $(merge_puts) -eq 0 ]]; then
  pass 'gap 2: zero verdicts refuse verdict_absent even under the failed-pipeline override (#209)'
else
  fail "#209 zero-verdict override path leaked (rc=$rc, out=$out)"
fi

# Override is status-axis-only: a FAILED verdict bound to a DIFFERENT SHA
# still refuses on the pipeline_sha axis even with the flag (the red verdict
# must belong to the exact reviewed head).
reset_merge_fixture
GET_MR_BODY="$FAILED_OTHER_SHA_MR_JSON"
rc=0
out=$(cmd_mr_merge oelite/example 99 emma --expect-sha "$SHA" --i-understand-failed-pipeline 2>&1) || rc=$?
if [[ $rc -ne 0 && "$out" == *'belongs to a different head'* &&
      "$out" == *"$OTHER_SHA"* && $(merge_puts) -eq 0 ]]; then
  pass 'gap 2: failed verdict on a different SHA refuses even with the override (pipeline_sha axis)'
else
  fail "gap 2: failed-pipeline SHA binding weakened under override (rc=$rc, out=$out)"
fi

# Other determinate non-success states refuse even with the override.
for st in pending canceled; do
  reset_merge_fixture
  GET_MR_BODY="${MR_JSON/\"status\":\"success\"/\"status\":\"$st\"}"
  rc=0
  out=$(cmd_mr_merge oelite/example 99 emma --expect-sha "$SHA" --i-understand-failed-pipeline 2>&1) || rc=$?
  if [[ $rc -ne 0 && "$out" == *"head pipeline is '$st'"* && $(merge_puts) -eq 0 ]]; then
    pass "gap 2: $st pipeline refuses even with the override"
  else
    fail "gap 2: $st-state override leaked (rc=$rc, out=$out)"
  fi
done

# ────────────────────────────────────────────────────────────────────
# Gap 3: fresh-approve 401 classification via the /user probe.
# ────────────────────────────────────────────────────────────────────
# Probe confirms the token is live: anomaly class, no success claim.
# (#320: the anomaly class now requires an approvals readback showing no
# recorded approval for the reviewer; a recorded approval routes to the
# duplicate-approval classes covered by test_issue320_duplicate_approval.zsh.)
reset_merge_fixture
POST_STATUS=401 POST_BODY='{"message":"401 Unauthorized"}'
GET_USER_STATUS=200 GET_USER_BODY='{"username":"grace.phanes"}'
GET_APPROVALS_BODY="$APPROVALS_EMPTY"
rc=0
out=$(cmd_mr_approve oelite/example 99 grace 2>&1) || rc=$?
if [[ $rc -ne 0 && "$out" == *'endpoint_http_401_approve_anomaly'* &&
      "$out" == *'issue #162'* && "$out" == *'no approval is recorded'* ]] &&
   [[ $(grep -cE '^GET .*/user$' "$CURL_LOG" || true) -ge 1 ]] &&
   [[ $(grep -cE '^POST ' "$CURL_LOG" || true) -eq 1 ]]; then
  pass 'gap 3: live-token approve 401 classified as the #162 anomaly class'
else
  fail "gap 3: anomaly classification wrong (rc=$rc, out=$out)"
fi

# Probe also rejected: token-invalid class, setup hint preserved.
reset_merge_fixture
POST_STATUS=401 POST_BODY='{"message":"401 Unauthorized"}'
GET_USER_STATUS=401 GET_USER_BODY='{"message":"401 Unauthorized"}'
rc=0
out=$(cmd_mr_approve oelite/example 99 grace 2>&1) || rc=$?
if [[ $rc -ne 0 && "$out" == *'(endpoint_http_401)'* &&
      "$out" == *"Run 'oelite-gitlab.sh setup' to verify PAT validity"* &&
      "$out" != *'anomaly'* ]] && [[ $(grep -cE '^POST ' "$CURL_LOG" || true) -eq 1 ]]; then
  pass 'gap 3: rejected probe keeps the token-invalid classification'
else
  fail "gap 3: token-invalid classification wrong (rc=$rc, out=$out)"
fi

# Probe fails before an HTTP response (transport): token_probe_unverified
# class — the token was never rejected, so neither the anomaly class nor the
# token-invalid class may be claimed.
reset_merge_fixture
POST_STATUS=401 POST_BODY='{"message":"401 Unauthorized"}'
GET_USER_RC=99 GET_USER_STATUS=000 GET_USER_BODY=''
rc=0
out=$(cmd_mr_approve oelite/example 99 grace 2>&1) || rc=$?
if [[ $rc -ne 0 && "$out" == *'(token_probe_unverified)'* &&
      "$out" != *'anomaly'* && "$out" != *'(endpoint_http_401)'* ]] &&
   [[ $(grep -cE '^GET .*/user$' "$CURL_LOG" || true) -eq 1 ]]; then
  pass 'gap 3: transport-failed probe classified as token_probe_unverified'
else
  fail "gap 3: probe-transport classification wrong (rc=$rc, out=$out)"
fi

# Neither classification prints credential material.
reset_merge_fixture
POST_STATUS=401
GET_USER_STATUS=200 GET_USER_BODY='{"username":"grace.phanes"}'
rc=0
out=$(cmd_mr_approve oelite/example 99 grace 2>&1) || rc=$?
reset_merge_fixture
POST_STATUS=401
GET_USER_STATUS=401
rc2=0
out2=$(cmd_mr_approve oelite/example 99 grace 2>&1) || rc2=$?
if ! print -r -- "$out"$'\n'"$out2" | grep -qE 'glpat-|PRIVATE-TOKEN|fixture-reviewer-token'; then
  pass 'gap 3: 401 diagnostics contain no credential material'
else
  fail 'gap 3: credential material leaked in 401 diagnostics'
fi

# A 401 never claims an approval in either class.
if [[ "$out" != *'[OK]'* && "$out2" != *'[OK]'* ]]; then
  pass 'gap 3: 401 responses never claim a recorded approval'
else
  fail 'gap 3: success claimed on a 401'
fi

print ''
print "════════════════════════════════════"
print "Results: $PASS passed, $FAIL failed"
[[ $FAIL -eq 0 ]]
