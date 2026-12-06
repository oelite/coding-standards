#!/bin/zsh
# Offline #162 regression: mr-approve classification/readback + cleanup scope.
#
# Defect 1 (mr-approve): classify missing/empty PAT (local, no request),
# endpoint 401/403/404, transport failure, and 2xx — a 2xx is only reported
# as recorded after a read-only approvals readback confirms the reviewer.
# No PAT value, header, or response body may appear in any diagnostic.
# Defect 2 (worktree-cleanup): an agent-only selector matching multiple
# worktrees is refused; one exact worktree ID per invocation; targeted
# invocations that remove nothing fail closed; dirty/staged/untracked/
# unmerged worktrees are never removed; --all stays the only bulk mode.
#
# Fully offline: the wrapper is sourced from a temp-dir copy with a stub
# environment, HTTP is intercepted with a curl stub, and no live approval
# probe is ever attempted. No Keychain or network access.
set -euo pipefail

wrapper="${0:A:h:h:h}/scripts/oelite-gitlab.sh"
repo=$(mktemp -d)
repo=${repo:A}
trap 'rm -rf -- "$repo"' EXIT

export OELITE_IDENTITY_AUDIT="$repo/identity-audit.log"
# Neutralize machine git config so fixture cleanliness is reproducible.
export GIT_CONFIG_GLOBAL=/dev/null
export GIT_CONFIG_SYSTEM=/dev/null
# Also drop any ambient repo/index/identity redirects a runner environment
# might carry: with `git -C` fixtures, a stray GIT_INDEX_FILE or GIT_DIR
# makes status read a different index than the one the fixture built —
# exit 0, no stderr, indistinguishable from a lost unmerged path.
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
# Sourcing the copy keeps the real environment (Keychain) untouched.
source "$repo/cli/oelite-gitlab.sh" help >/dev/null
[[ -s "$LOADER_MARKER" && ! -e "$API_MARKER" ]]
print 'PASS: fixture startup loads only the stubbed environment'

PASS=0
FAIL=0
pass() { print "PASS: $1"; PASS=$((PASS + 1)); }
fail() { print "FAIL: $1"; FAIL=$((FAIL + 1)); }

# ────────────────────────────────────────────────────────────────────
# Defect 1: mr-approve classification + readback verification.
# ────────────────────────────────────────────────────────────────────
CURL_LOG="$repo/curl.log"
PAT_STUB="fixture-reviewer-token"
POST_STATUS=201 POST_RC=0 POST_BODY=''
GET_STATUS=200 GET_RC=0 GET_BODY=''
# #289 evidence stubs: the head-note and push-identity gates read the MR notes
# and branch commits before any approve POST is sent, so the fixture must serve
# evidence that passes both gates (an approver head-note citing the MR sha and
# commits not authored by the approver) — the same fixture treatment the #289
# commit applied to test-identity-audit.sh. The #162 classification paths below
# then exercise the approve POST/readback exactly as before.
HEAD_SHA='e15a9c04d1e2f3a4b5c6d7e8f9a0b1c2d3e4f506'
NOTES_BODY='[{"id":1,"system":false,"author":{"username":"grace.phanes"},"body":"reviewed at '$HEAD_SHA'"}]'
COMMITS_BODY='[{"id":"a1","author_email":"daniel@phanes.ltd","committer_email":"daniel@phanes.ltd"}]'
MR_BODY='{"iid":15,"sha":"'$HEAD_SHA'","author":{"username":"daniel.phanes"}}'

get_pat() { print -r -- "$PAT_STUB"; }

curl() {
  local -a a=("$@")
  local i method='' endpoint='' headerfile='' tmpfile=''
  for (( i = 1; i <= $#a; i++ )); do
    case "${a[i]}" in
      -D) headerfile="${a[i+1]}" ;;
      -o) tmpfile="${a[i+1]}" ;;
      --request) method="${a[i+1]}" ;;
    esac
  done
  endpoint="${a[-1]}"
  print -r -- "$method $endpoint" >> "$CURL_LOG"
  : > "$headerfile"
  if [[ "$method" == POST ]]; then
    if [[ -n "$tmpfile" ]]; then
      if [[ -n "$POST_BODY" ]]; then print -r -- "$POST_BODY" > "$tmpfile"; else : > "$tmpfile"; fi
    fi
    if (( POST_RC != 0 )); then return "$POST_RC"; fi
    print -n -- "$POST_STATUS"
    return 0
  fi
  # #254: the author-identity read is a GET on the MR itself. Route it to a
  # well-formed MR authored by daniel so the author check resolves without
  # consuming the per-case GET_STATUS/GET_BODY used by the /user probe and the
  # approvals readback. #289: the head-note (notes) and push-identity (commits)
  # evidence reads are routed first so the gates always see usable evidence
  # here; the sha-less-MR case below overrides MR_BODY to pin the
  # head_unverified refusal.
  if [[ "$method" == GET && "$endpoint" == */merge_requests/*/notes* ]]; then
    if [[ -n "$tmpfile" ]]; then print -r -- "$NOTES_BODY" > "$tmpfile"; fi
    print -n -- 200
    return 0
  fi
  if [[ "$method" == GET && "$endpoint" == */merge_requests/*/commits* ]]; then
    if [[ -n "$tmpfile" ]]; then print -r -- "$COMMITS_BODY" > "$tmpfile"; fi
    print -n -- 200
    return 0
  fi
  if [[ "$method" == GET && "$endpoint" == */merge_requests/* && "$endpoint" != */approvals ]]; then
    if [[ -n "$tmpfile" ]]; then print -r -- "$MR_BODY" > "$tmpfile"; fi
    print -n -- 200
    return 0
  fi
  if [[ -n "$tmpfile" ]]; then
    if [[ -n "$GET_BODY" ]]; then print -r -- "$GET_BODY" > "$tmpfile"; else : > "$tmpfile"; fi
  fi
  if (( GET_RC != 0 )); then return "$GET_RC"; fi
  print -n -- "$GET_STATUS"
  return 0
}

approve_run() {
  RC=0
  : > "$CURL_LOG"
  OUT="$(cmd_mr_approve oelite/test/repo 15 grace 2>&1)" || RC=$?
}
assert_no_secrets() {
  if [[ "$OUT" != *'sk-fake-secret-value'* && "$OUT" != *'PRIVATE-TOKEN'* ]]; then
    pass "$1"
  else
    fail "$1 (secret or header material in output)"
  fi
}

print '\n== #162 defect 1: missing/empty PAT is classified locally, no request sent =='
PAT_STUB=''
approve_run
if [[ $RC -ne 0 ]]; then pass 'empty PAT refuses with non-zero status'; else fail 'empty PAT must refuse'; fi
if [[ "$OUT" == *'local_missing_pat'* ]]; then pass 'empty PAT classified local_missing_pat'; else fail "missing local_missing_pat classification: $OUT"; fi
if [[ "$OUT" != *'endpoint_http_401'* ]]; then pass 'empty PAT is not misreported as an endpoint 401'; else fail 'synthetic 401 leaked into classification'; fi
if ! grep -q '^POST ' "$CURL_LOG"; then pass 'no request sent for missing PAT'; else fail 'request sent despite missing PAT'; fi
assert_no_secrets 'missing-PAT diagnostics carry no secrets'

print '\n== #162 defect 1: endpoint 401 classification =='
PAT_STUB='fixture-reviewer-token'
POST_BODY='{"message":"401 unauthorized","leak":"PRIVATE-TOKEN: sk-fake-secret-value"}'
POST_STATUS=401
# (a) the read-only token probe itself is rejected → dead/invalid token class.
GET_STATUS=401
approve_run
if [[ $RC -ne 0 && "$OUT" == *'endpoint_http_401'* ]]; then pass 'HTTP 401 classified endpoint_http_401'; else fail "endpoint 401 misclassified: $OUT"; fi
if [[ "$OUT" == *"Run 'oelite-gitlab.sh setup'"* ]]; then pass 'dead-token 401 diagnostic is actionable'; else fail 'dead-token 401 hint missing'; fi
assert_no_secrets 'endpoint 401 diagnostics never print the response body or headers'
# (b) token live, readback lists no approval for the reviewer → #162 anomaly.
#     The #320 classifier performs the readback instead of asserting it; the
#     approval-anomaly verdict replaces the misleading PAT hint.
GET_STATUS=200
GET_BODY='{"approvals_required":0,"approved_by":[{"user":{"username":"someone.else"}}]}'
approve_run
if [[ $RC -ne 0 && "$OUT" == *'endpoint_http_401_approve_anomaly'* ]]; then pass 'live-token 401 without a record classified endpoint_http_401_approve_anomaly'; else fail "live-token 401 misclassified: $OUT"; fi
if [[ "$OUT" == *'project membership'* && "$OUT" != *'[OK]'* ]]; then pass 'live-token 401 diagnostic is actionable and claims no approval'; else fail 'live-token 401 hint missing or wrongly claimed success'; fi
assert_no_secrets 'live-token 401 diagnostics never print the response body or headers'

POST_STATUS=403
approve_run
if [[ $RC -ne 0 && "$OUT" == *'endpoint_http_403'* ]]; then pass 'HTTP 403 classified endpoint_http_403 (membership/eligibility)'; else fail "endpoint 403 misclassified: $OUT"; fi

POST_STATUS=404
approve_run
if [[ $RC -ne 0 && "$OUT" == *'endpoint_http_404'* ]]; then pass 'HTTP 404 classified endpoint_http_404 (MR/project visibility)'; else fail "endpoint 404 misclassified: $OUT"; fi

print '\n== #162 defect 1: transport failure refuses without a success claim =='
POST_STATUS=201 POST_RC=56
approve_run
if [[ $RC -ne 0 && "$OUT" == *'endpoint_transport'* ]]; then pass 'curl transport failure classified endpoint_transport'; else fail "transport failure misclassified: $OUT"; fi
if [[ "$OUT" != *'[OK]'* ]]; then pass 'no success claim after transport failure'; else fail 'success claimed on transport failure'; fi
POST_RC=0

print '\n== #162 defect 1: 2xx success requires recorded readback attribution =='
POST_STATUS=201
GET_BODY='{"approvals_required":0,"approved_by":[{"user":{"username":"grace.phanes"}}]}'
approve_run
if [[ $RC -eq 0 && "$OUT" == *'[OK] MR !15 approved by grace (grace.phanes) — recorded approval verified via readback'* ]]; then
  pass 'HTTP 201 success verified via approvals readback'
else
  fail "success path broken: $OUT"
fi
grep -q '^POST .*merge_requests/15/approve$' "$CURL_LOG" \
  && pass 'approve endpoint requested' || fail 'approve endpoint not requested'
grep -q '^GET .*merge_requests/15/approvals$' "$CURL_LOG" \
  && pass 'read-only approvals readback performed after 2xx' || fail 'readback missing after 2xx'

for st in 200 204; do
  POST_STATUS=$st
  approve_run
  if [[ $RC -eq 0 ]]; then pass "HTTP $st accepted as a success status"; else fail "HTTP $st success refused"; fi
done

print '\n== #162 defect 1: 2xx without recorded approval refuses (fail closed) =='
POST_STATUS=201
GET_BODY='{"approvals_required":0,"approved_by":[{"user":{"username":"someone.else"}}]}'
approve_run
if [[ $RC -ne 0 && "$OUT" == *'approval_not_recorded'* ]]; then pass 'unrecorded 2xx approval refused (approval_not_recorded)'; else fail "unrecorded 2xx accepted: $OUT"; fi
if [[ "$OUT" != *'[OK]'* ]]; then pass 'no success claim when readback refutes the POST'; else fail 'success claimed despite absent record'; fi

GET_STATUS=404
approve_run
if [[ $RC -ne 0 && "$OUT" == *'approval_readback_unavailable'* ]]; then pass 'failed readback refuses (approval_readback_unavailable)'; else fail "failed readback accepted: $OUT"; fi

GET_STATUS=200
GET_BODY='not json at all'
approve_run
if [[ $RC -ne 0 && "$OUT" == *'approval_readback_malformed'* ]]; then pass 'malformed readback refuses (approval_readback_malformed)'; else fail "malformed readback accepted: $OUT"; fi

# #289 ordering pin: a 200 MR read whose payload carries NO usable head SHA is
# a genuinely unusable payload even though the transport succeeded — the gate
# refuses head_unverified before the approve POST (it must not fall through to
# the POST classification).
MR_BODY='{"iid":15,"author":{"username":"daniel.phanes"}}'
approve_run
MR_BODY='{"iid":15,"sha":"'$HEAD_SHA'","author":{"username":"daniel.phanes"}}'
if [[ $RC -ne 0 && "$OUT" == *'head_unverified'* ]]; then pass 'sha-less 200 MR read refuses head_unverified'; else fail "sha-less MR read not refused: $OUT"; fi
if ! grep -q '^POST ' "$CURL_LOG"; then pass 'sha-less MR read sends no approve POST'; else fail 'sha-less MR read still POSTed'; fi

# ────────────────────────────────────────────────────────────────────
# Defect 2: worktree-cleanup scope. Fixture mirrors the observed
# daniel-1921/1922/1923 shape plus another agent's sibling.
# ────────────────────────────────────────────────────────────────────
print '\n== #162 defect 2: cleanup scope =='
crepo="$repo/cleanrepo"
git init -q -b develop "$crepo"
git -C "$crepo" remote add origin https://gitlab.invalid/oelite/fixture.git
git -C "$crepo" -c user.name=F -c user.email=f@e.invalid commit -q --allow-empty -m initial
git -C "$crepo" worktree add -q -b feature/wt-1921 "$crepo/.worktrees/daniel-1921"
git -C "$crepo" worktree add -q -b feature/wt-1922 "$crepo/.worktrees/daniel-1922"
git -C "$crepo" worktree add -q -b feature/wt-1923 "$crepo/.worktrees/daniel-1923"
git -C "$crepo" worktree add -q -b feature/wt-999 "$crepo/.worktrees/sophia-999"

STUB_MR_STATE='opened'
get_mr_state_for_branch() { print -r -- "$STUB_MR_STATE"; }

cleanup_run() {
  RC=0
  OUT="$( (cd "$crepo" && cmd_worktree_cleanup "$@") 2>&1)" || RC=$?
}

cleanup_run daniel
if [[ $RC -ne 0 ]]; then pass 'agent-only cleanup with multiple matches refuses'; else fail 'agent-only sweep was not refused'; fi
if [[ "$OUT" == *"Refusing ambiguous agent-only cleanup: 'daniel' matches 3 worktrees"* ]]; then
  pass 'refusal names the selector and exact match count'
else
  fail "refusal diagnostic wrong: $OUT"
fi
if [[ "$OUT" == *'worktree-cleanup <worktree-id>'* ]]; then pass 'refusal prints the accepted exact-ID form'; else fail 'accepted form missing'; fi
for id in daniel-1921 daniel-1922 daniel-1923; do
  [[ "$OUT" == *"$id"* ]] && pass "refusal lists matched ID $id" || fail "matched ID $id not listed"
  [[ -d "$crepo/.worktrees/$id" ]] && pass "worktree $id untouched by refusal" || fail "worktree $id deleted by refused sweep"
done

print '\n== #162 defect 2: exact-ID cleanup removes only its target =='
STUB_MR_STATE='merged'
cleanup_run daniel-1921
if [[ $RC -eq 0 ]]; then pass 'exact-ID cleanup succeeds'; else fail "exact-ID cleanup failed: $OUT"; fi
if [[ ! -d "$crepo/.worktrees/daniel-1921" ]]; then pass 'targeted worktree daniel-1921 removed'; else fail 'targeted worktree not removed'; fi
for id in daniel-1922 daniel-1923 sophia-999; do
  [[ -d "$crepo/.worktrees/$id" ]] && pass "sibling $id preserved" || fail "sibling $id was removed"
done
if git -C "$crepo" show-ref --verify --quiet refs/heads/feature/wt-1921; then
  pass 'local branch retained on exact-ID cleanup'
else
  fail 'local branch deleted by checkout-only cleanup'
fi

print '\n== #162 defect 2: dirty/staged/untracked/unmerged worktree refuses (no force) =='
wt2="$crepo/.worktrees/daniel-1922"
print base > "$wt2/conflict.txt"
git -C "$wt2" add conflict.txt
git -C "$wt2" -c user.name=F -c user.email=f@e.invalid commit -qm conflict-base
git -C "$wt2" checkout -qb side-a
print A > "$wt2/conflict.txt"
git -C "$wt2" -c user.name=F -c user.email=f@e.invalid commit -qam side-a
git -C "$wt2" checkout -qb side-b HEAD~1
print B > "$wt2/conflict.txt"
git -C "$wt2" -c user.name=F -c user.email=f@e.invalid commit -qam side-b
# Merge needs a committer identity too: with GIT_CONFIG_GLOBAL/SYSTEM
# neutralized, macOS auto-detects one from the hostname, but container
# hostnames have no domain so git refuses before any merge — leaving no
# UU entry. Pass the same fixture identity as the commits (CI-alpine-verified).
git -C "$wt2" -c user.name=F -c user.email=f@e.invalid merge side-a || true   # leaves an unmerged path (UU)
print staged > "$wt2/staged.txt"
git -C "$wt2" add staged.txt
print untracked > "$wt2/untracked.txt"
# Plumbing read (ls-files -u) enumerates index stages directly: no refresh,
# no index rewrite, no porcelain text to misparse. Same detector class as
# the post-cleanup assertion below.
if [[ -n "$(git -C "$wt2" ls-files -u -- conflict.txt)" ]]; then
  pass 'fixture holds an unmerged path'
else
  fail 'fixture lacks the unmerged path'
fi
cleanup_run daniel-1922
if [[ $RC -ne 0 ]]; then pass 'dirty targeted cleanup fails closed'; else fail 'dirty targeted cleanup claimed success'; fi
if [[ "$OUT" == *'[BLOCKED]'* ]]; then pass 'dirty refusal reports safe metadata only'; else fail "dirty refusal diagnostic missing: $OUT"; fi
if [[ "$OUT" != *'--force'* ]]; then pass 'no automatic --force fallback offered'; else fail 'force fallback offered'; fi
[[ -d "$crepo/.worktrees/daniel-1922" ]] && pass 'dirty worktree survives' || fail 'dirty worktree was deleted'
# The invariant is the unmerged index state surviving the refused cleanup:
# stages 1/2/3 for conflict.txt (plumbing read — no refresh, no index
# rewrite, no pipe) AND the conflicted working-tree content intact.
if [[ -n "$(git -C "$wt2" ls-files -u -- conflict.txt)" ]] &&
   grep -q '^<<<<<<<' "$wt2/conflict.txt"; then
  pass 'unmerged path content preserved byte-for-byte'
else
  fail 'unmerged path lost'
fi

print '\n== #162 defect 2: targeted open-MR skip fails closed; --all stays bulk-only =='
STUB_MR_STATE='opened'
cleanup_run daniel-1923
if [[ $RC -ne 0 && -d "$crepo/.worktrees/daniel-1923" ]]; then
  pass 'open-MR targeted skip refuses and preserves the checkout'
else
  fail "open-MR targeted skip mishandled: rc=$RC"
fi
STUB_MR_STATE='merged'
cleanup_run --all
if [[ $RC -eq 0 ]]; then pass 'bulk --all remains an explicit non-refused mode'; else fail "bulk --all refused: $OUT"; fi
[[ -d "$crepo/.worktrees/daniel-1922" ]] && pass 'dirty worktree survives even the bulk sweep' || fail 'bulk sweep destroyed dirty worktree'
[[ ! -d "$crepo/.worktrees/sophia-999" ]] && pass 'other-agent clean checkout removed by bulk sweep (expected)' || fail 'bulk sweep did not remove eligible checkout'

print "\nResults: $PASS passed, $FAIL failed"
if (( FAIL == 0 )); then
  exit 0
fi
exit 1
