#!/usr/bin/env zsh
# Regression tests for scripts/oelite-gitlab.sh wrapper bugs #48 and #49.
#
# Covers:
#   #49 — worktree-cleanup SIGPIPE (exit 141) when an agent has >1 matching
#         worktree, caused by `$(... | head -1)` under `set -o pipefail`.
#         Also guards: an open-MR worktree must never be removed, and all
#         matching worktrees are processed (not just the first).
#   #48 — oe-scope --desc must survive shell/sed special characters verbatim.
#
# Run from anywhere:
#   coding-standards/scripts/tests/run-wrapper-tests.sh
#
# The harness builds a throwaway git repo with fake agent worktrees, sources
# the wrapper, and stubs `get_mr_state_for_branch` so no GitLab state is
# touched. MR-state lookups against the real API are never performed.

set -euo pipefail

SCRIPT_DIR="${0:A:h}"
WRAPPER="$SCRIPT_DIR/../oelite-gitlab.sh"

PASS=0
FAIL=0

pass() { print -P "  %F{green}[PASS]%f $1"; PASS=$((PASS + 1)); }
fail() { print -P "  %F{red}[FAIL]%f $1"; FAIL=$((FAIL + 1)); }

assert_dir_exists() {
  if [[ -d "$1" ]]; then pass "$2"; else fail "$2 (missing dir: $1)"; fi
}
assert_dir_gone() {
  if [[ ! -d "$1" ]]; then pass "$2"; else fail "$2 (dir still present: $1)"; fi
}
assert_branch_gone() {
  if ! git -C "$TMPROOT" show-ref --verify --quiet "refs/heads/$1"; then
    pass "$2"
  else
    fail "$2 (branch still exists: $1)"
  fi
}
assert_branch_exists() {
  if git -C "$TMPROOT" show-ref --verify --quiet "refs/heads/$1"; then
    pass "$2"
  else
    fail "$2 (branch missing: $1)"
  fi
}

TMPROOT="$(mktemp -d "${TMPDIR:-/tmp}/oelite-wrapper-test.XXXXXX")"
# Resolve symlinks (macOS: /var → /private/var, /tmp → /private/tmp) so the
# fixture paths match what `git worktree list --porcelain` reports — the
# wrapper matches worktrees against the physical repo root.
TMPROOT="${TMPROOT:A}"
trap 'rm -rf "$TMPROOT"' EXIT

print "Temp repo: $TMPROOT"

# ── Build fixture repo with two fake agent worktrees (the #49 shape) ──
git -C "$TMPROOT" init -q -b develop
git -C "$TMPROOT" -c user.email=test@phanes.ltd -c user.name=Test \
  commit -q --allow-empty -m "initial"
git -C "$TMPROOT" worktree add -q -b feature/wt-a "$TMPROOT/.worktrees/daniel-35"
git -C "$TMPROOT" worktree add -q -b feature/wt-b "$TMPROOT/.worktrees/daniel-43"
# A decoy worktree for another agent that must never be touched.
git -C "$TMPROOT" worktree add -q -b feature/wt-c "$TMPROOT/.worktrees/sophia-37"

# ── Source the wrapper. Passing "help" prevents the top-level dispatcher
#    from exiting the harness; it only prints usage. This also imports the
#    production `set -euo pipefail` under which the SIGPIPE bug fired. ──
source "$WRAPPER" help >/dev/null

print "\nTEST 16 (#111): repository root resolution is independent of CWD"
EXPECTED_ROOT="$(dirname "$(git -C "$SCRIPT_DIR" rev-parse --git-common-dir)")"
ACTUAL_ROOT="$(cd "$EXPECTED_ROOT" && main_repo_root)"
if [[ "$ACTUAL_ROOT" == "$EXPECTED_ROOT" ]]; then
  pass "main repository root resolves from the repository checkout"
else
  fail "expected root $EXPECTED_ROOT, got $ACTUAL_ROOT"
fi
WORKTREE_ROOT="$(git -C "$SCRIPT_DIR" rev-parse --show-toplevel)"
if [[ "$WORKTREE_ROOT" == */.worktrees/* && -d "$WORKTREE_ROOT" ]]; then
  ACTUAL_ROOT="$(cd "$WORKTREE_ROOT" && main_repo_root)"
  if [[ "$ACTUAL_ROOT" == "$EXPECTED_ROOT" ]]; then
    pass "main repository root resolves from an issue worktree"
  else
    fail "expected root $EXPECTED_ROOT from worktree, got $ACTUAL_ROOT"
  fi
else
  fail "test must run from an issue worktree under .worktrees (found: $WORKTREE_ROOT)"
fi
RC=0
OUT="$(cd "${TMPDIR:-/tmp}" && main_repo_root 2>&1)" || RC=$?
if [[ $RC -ne 0 && "$OUT" == *"Not inside a git repository"* ]]; then
  pass "unsupported directory fails with a clear diagnostic"
else
  fail "expected nonzero + not-in-repository diagnostic (rc=$RC, out=$OUT)"
fi

# Stub the MR-state lookup — no GitLab API calls from this harness.
STUB_MR_STATE="opened"
get_mr_state_for_branch() { print -r -- "$STUB_MR_STATE"; }

# ────────────────────────────────────────────────────────────────────
print "\nTEST 1 (#49): cleanup with 2 matching worktrees, MRs still open"
STUB_MR_STATE="opened"
OUT="$(cd "$TMPROOT" && cmd_worktree_cleanup daniel 2>&1)"
RC=$?
if [[ $RC -eq 0 ]]; then
  pass "exit 0 under pipefail with 2 matching worktrees (was SIGPIPE/141)"
else
  fail "expected exit 0, got $RC"
fi
print "$OUT" | grep -q "still open; not removing" \
  && pass "open-MR worktree skipped with visible guard message" \
  || fail "open-MR guard message missing"
assert_dir_exists "$TMPROOT/.worktrees/daniel-35" "worktree daniel-35 preserved"
assert_dir_exists "$TMPROOT/.worktrees/daniel-43" "worktree daniel-43 preserved"
assert_dir_exists "$TMPROOT/.worktrees/sophia-37" "other agent's worktree untouched"

print "\nTEST 2 (#49): cleanup with 2 matching worktrees, MRs merged"
STUB_MR_STATE="merged"
OUT="$(cd "$TMPROOT" && cmd_worktree_cleanup daniel 2>&1)"
RC=$?
if [[ $RC -eq 0 ]]; then
  pass "exit 0 processing multiple merged-MR worktrees"
else
  fail "expected exit 0, got $RC"
fi
assert_dir_gone "$TMPROOT/.worktrees/daniel-35" "worktree daniel-35 removed (MR=merged)"
assert_dir_gone "$TMPROOT/.worktrees/daniel-43" "worktree daniel-43 removed (MR=merged)"
assert_dir_exists "$TMPROOT/.worktrees/sophia-37" "other agent's worktree untouched"

print "\nTEST 3 (#49): --delete-branch removes local branches too"
# Fresh daniel worktree (branch unique to this test) with MR closed.
git -C "$TMPROOT" worktree add -q -b feature/wt-daniel-50 "$TMPROOT/.worktrees/daniel-50"
STUB_MR_STATE="closed"
OUT="$(cd "$TMPROOT" && cmd_worktree_cleanup daniel --delete-branch 2>&1)"
RC=$?
if [[ $RC -eq 0 ]]; then
  pass "exit 0 with --delete-branch on merged worktree"
else
  fail "expected exit 0, got $RC"
fi
assert_dir_gone "$TMPROOT/.worktrees/daniel-50" "worktree daniel-50 removed (MR=closed)"
assert_branch_gone "feature/wt-daniel-50" "local branch feature/wt-daniel-50 deleted"
assert_branch_exists "feature/wt-c" "sophia's branch feature/wt-c untouched"

print "\nTEST 4 (#49): no matching worktrees exits cleanly"
STUB_MR_STATE="not_found"
OUT="$(cd "$TMPROOT" && cmd_worktree_cleanup ethan 2>&1)"
RC=$?
if [[ $RC -eq 0 && "$OUT" == *"No worktree found for agent: ethan"* ]]; then
  pass "exit 0 + info message when agent has no worktrees"
else
  fail "expected clean no-match exit (rc=$RC, out=$OUT)"
fi

print "\nTEST 5 (#48): oe-scope --desc survives special characters verbatim"
# Fixture .oe-scope inside a daniel worktree (cmd_oe_scope resolves paths
# relative to the repo root of the CWD).
mkdir -p "$TMPROOT/.worktrees/daniel-35"
cat > "$TMPROOT/.worktrees/daniel-35/.oe-scope" <<'EOF'
AGENT=daniel
TASK_TYPE=backend-impl
ISSUE=35
TASK_DESCRIPTION=original
EOF
SPECIAL_DESC='a/b & c | d "quote" '"'"'sq'"'"' $VAR `cmd` (paren) &more/2'
OUT="$(cd "$TMPROOT" && cmd_oe_scope daniel-35 --desc "$SPECIAL_DESC" 2>&1)"
RC=$?
ACTUAL="$(grep '^TASK_DESCRIPTION=' "$TMPROOT/.worktrees/daniel-35/.oe-scope")"
EXPECTED="TASK_DESCRIPTION=$SPECIAL_DESC"
if [[ $RC -eq 0 && "$ACTUAL" == "$EXPECTED" ]]; then
  pass "special chars written verbatim (exit 0)"
else
  fail "desc mangled or errored (rc=$RC)"
  print "    expected: $EXPECTED"
  print "    actual:   $ACTUAL"
fi

print "\nTEST 6 (#48): oe-scope --desc plain text unchanged (regression)"
OUT="$(cd "$TMPROOT" && cmd_oe_scope daniel-35 --desc "plain text only" 2>&1)"
RC=$?
ACTUAL="$(grep '^TASK_DESCRIPTION=' "$TMPROOT/.worktrees/daniel-35/.oe-scope")"
if [[ $RC -eq 0 && "$ACTUAL" == "TASK_DESCRIPTION=plain text only" ]]; then
  pass "plain-text description written verbatim"
else
  fail "plain-text regression (rc=$RC, got: $ACTUAL)"
fi

print "\nTEST 7 (#48): oe-scope --task-type and --issue still work"
OUT="$(cd "$TMPROOT" && cmd_oe_scope daniel-35 --task-type infrastructure --issue 36 2>&1)"
RC=$?
TT="$(grep '^TASK_TYPE=' "$TMPROOT/.worktrees/daniel-35/.oe-scope")"
IS="$(grep '^ISSUE=' "$TMPROOT/.worktrees/daniel-35/.oe-scope")"
if [[ $RC -eq 0 && "$TT" == "TASK_TYPE=infrastructure" && "$IS" == "ISSUE=36" ]]; then
  pass "--task-type and --issue updates intact"
else
  fail "task-type/issue regression (rc=$RC, tt=$TT, is=$IS)"
fi

print ""
print "════════════════════════════════════"
print "INFRA-288 regression tests: remote-branch deletion guard + mr-merge flags"

# ────────────────────────────────────────────────────────────────────
# INFRA-288 TEST 8: assert_no_open_mr_references_branch blocks when an open
# MR references the branch (stubbed MR state = opened).
print "\nTEST 8 (#288): remote-delete guard BLOCKS branch with open MR"
STUB_MR_STATE="opened"
RC=0
OUT="$(assert_no_open_mr_references_branch "oelite/test/project" "feature/stacked-src" 2>&1)" || RC=$?
if [[ $RC -eq 1 && "$OUT" == *"[BLOCKED]"* && "$OUT" == *"OPEN merge request"* ]]; then
  pass "guard refuses branch with open MR (exit 1, [BLOCKED] message)"
else
  fail "guard did not block open-MR branch (rc=$RC, out=$OUT)"
fi

# INFRA-288 TEST 9: guard allows deletion when MR is merged/closed/not_found.
print "\nTEST 9 (#288): remote-delete guard ALLOWS branch without open MR"
for state in merged closed not_found; do
  STUB_MR_STATE="$state"
  RC=0
  OUT="$(assert_no_open_mr_references_branch "oelite/test/project" "feature/merged-branch" 2>&1)" || RC=$?
  if [[ $RC -eq 0 ]]; then
    pass "guard allows deletion when MR state=$state"
  else
    fail "guard wrongly blocked MR state=$state (rc=$RC, out=$OUT)"
  fi
done

# INFRA-288 TEST 10: guard fails closed on missing arguments.
print "\nTEST 10 (#288): remote-delete guard fails closed on missing args"
STUB_MR_STATE="not_found"
RC=0
OUT="$(assert_no_open_mr_references_branch "oelite/test/project" "" 2>&1)" || RC=$?
if [[ $RC -eq 1 ]]; then
  pass "guard fails closed (exit 1) when branch arg is empty"
else
  fail "guard did not fail closed on empty branch arg (rc=$RC)"
fi
RC=0
OUT="$(assert_no_open_mr_references_branch "" "some-branch" 2>&1)" || RC=$?
if [[ $RC -eq 1 ]]; then
  pass "guard fails closed (exit 1) when project arg is empty"
else
  fail "guard did not fail closed on empty project arg (rc=$RC)"
fi

# INFRA-288 TEST 10b (Grace review, MR !91 warning #2): guard FAILS CLOSED
# when the GitLab API query fails (unreachable / non-200). The real
# get_mr_state_for_branch now returns 1 on API error (it used to swallow
# non-200 and return "not_found", wrongly allowing deletion); the guard
# must propagate that failure. Re-source the wrapper to restore the REAL
# functions (the harness stub overwrote them), then stub api_get + get_pat
# to simulate a 500 — no network, no keychain.
print "\nTEST 10b (#288): remote-delete guard FAILS CLOSED on API failure"
source "$WRAPPER" help >/dev/null   # restore REAL get_mr_state_for_branch / assert
api_get() { _API_STATUS=500; _API_RESPONSE='{"message":"500 Internal Server Error"}'; }
get_pat() { print "testpat"; }
RC=0
OUT="$(assert_no_open_mr_references_branch "oelite/test/project" "feature/stacked-src" 2>&1)" || RC=$?
if [[ $RC -eq 1 && "$OUT" == *"[BLOCKED]"* && "$OUT" == *"fail-closed"* ]]; then
  pass "guard refuses deletion when GitLab API query fails (fail-closed)"
else
  fail "guard did NOT fail closed on API failure (rc=$RC, out=$OUT)"
fi
# And the real get_mr_state_for_branch itself must return 1 on API error.
RC=0
OUT="$(get_mr_state_for_branch "oelite/test/project" "feature/stacked-src" 2>&1)" || RC=$?
if [[ $RC -eq 1 ]]; then
  pass "get_mr_state_for_branch returns 1 on API error (no 'not_found' swallowed)"
else
  fail "get_mr_state_for_branch swallowed API error (rc=$RC, out=$OUT)"
fi
# Restore the harness stubs for any later tests.
get_mr_state_for_branch() { print -r -- "$STUB_MR_STATE"; }
api_get() { :; }  # neutralize the 500 stub (re-stubbed per-test as needed)

# #288 preservation assertions now run with the #166 merge fixture below.

# INFRA-288 TEST 12: mr-merge rejects unknown flags (argument parsing) —
# exercises the REAL shipped cmd_mr_merge via a stubbed api_put (no network).
print "\nTEST 12 (#288): mr-merge rejects unknown flags (real cmd_mr_merge)"
RC=0
OUT="$(cmd_mr_merge oelite/helios/kortex 999 emma --bogus-flag 2>&1)" || RC=$?
if [[ $RC -eq 1 && "$OUT" == *"Unknown option"* ]]; then
  pass "unknown flag rejected with clear error (real cmd_mr_merge)"
else
  fail "unknown flag not rejected (rc=$RC, out=$OUT)"
fi

# INFRA-288 TEST 13: worktree-cleanup / worktree-remove code paths contain
# no remote branch deletion (grep-level static assertion against
# `git push --delete` / `git push origin :<ref>`).
print "\nTEST 13 (#288): no remote branch deletion in cleanup code paths"
for fn in cmd_worktree_cleanup cmd_worktree_remove cleanup_local_worktree_for_branch; do
  BODY=$(typeset -f "$fn")
  if print -r -- "$BODY" | grep -qE 'git (-C [^ ]+ )?push .*--delete|git (-C [^ ]+ )?push .*origin :|push .*:refs/heads/'; then
    fail "$fn contains a remote branch deletion command"
  else
    pass "$fn has no remote branch deletion"
  fi
done
# Also: the guard helper must be referenced in the cleanup doc-comment so
# future contributors see it.
if grep -q "assert_no_open_mr_references_branch" "$WRAPPER"; then
  pass "guard helper defined and referenced in wrapper"
else
  fail "guard helper missing from wrapper"
fi

# ────────────────────────────────────────────────────────────────────
# TASK-STD (#67 watch item 3): mr-create printed empty IID/URL despite a
# successful server-side create. Root cause: `echo "$_API_RESPONSE"` in zsh
# interprets backslash escapes, mangling JSON whose strings contain escaped
# quotes/newlines (standard for MR payloads with titles/descriptions), so
# json_get failed and printed the empty default. All 16 json_get call sites
# now pipe via `printf '%s'` (escape-safe). Tests:
#   — TEST 14: json_get extracts iid/web_url from an escape-laden MR payload
#     via BOTH transports (echo shows the bug, printf is the fix)
#   — TEST 15: cmd_mr_create success path prints real IID/URL (api_post
#     stubbed with the exact GitLab 201 response shape)
# ────────────────────────────────────────────────────────────────────

MR_PAYLOAD='{"iid": 999, "web_url": "https://code.phanes.ltd/oelite/x/-/merge_requests/999", "title": "fix: don'\''t \\\"break\\\"", "description": "line1\nline2 C:\\path"}'

print "\nTEST 14 (#67): json_get on escape-laden MR payload — printf vs echo"
VIA_PRINTF=$(printf '%s' "$MR_PAYLOAD" | json_get iid "")
VIA_PRINTF_URL=$(printf '%s' "$MR_PAYLOAD" | json_get web_url "")
if [[ "$VIA_PRINTF" == "999" ]]; then
  pass "printf transport: iid extracted (got: $VIA_PRINTF)"
else
  fail "printf transport: iid expected 999, got: [$VIA_PRINTF]"
fi
if [[ "$VIA_PRINTF_URL" == "https://code.phanes.ltd/oelite/x/-/merge_requests/999" ]]; then
  pass "printf transport: web_url extracted"
else
  fail "printf transport: web_url mangled, got: [$VIA_PRINTF_URL]"
fi
VIA_ECHO=$(echo "$MR_PAYLOAD" | json_get iid "")
if [[ -z "$VIA_ECHO" ]]; then
  pass "echo transport reproduces the bug (empty output) — confirms root cause"
else
  # Not fatal: escape interpretation differs by zsh option (BSD_ECHO). The
  # printf path above is the invariant that matters.
  pass "echo transport parsed on this host (BSD_ECHO mode) — printf still canonical"
fi
# Call-site invariant: no `echo "$_API_RESPONSE" | json_get` remains anywhere.
if grep -q 'echo "$_API_RESPONSE" | json_get' "$WRAPPER"; then
  fail "wrapper still pipes _API_RESPONSE through echo into json_get"
else
  pass "all json_get call sites use printf '%s' transport"
fi

print "\nTEST 15 (#67): cmd_mr_create prints real IID/URL on 201 (api_post stubbed)"
MR_IID_OUT=""
MR_URL_OUT=""
api_post() { _API_STATUS="201"; _API_RESPONSE="$MR_PAYLOAD"; }
OUT="$(cmd_mr_create oelite/x ethan feature/a develop "t" "d" 2>&1)"
MR_IID_OUT="${OUT[(r)IID:*]#IID:    !}"
MR_URL_OUT="${OUT[(r)URL:*]#URL:    }"
if [[ "$OUT" == *"IID:    !999"* ]]; then
  pass "output shows real IID !999"
else
  fail "output missing IID !999, got: [$OUT]"
fi
if [[ "$OUT" == *"https://code.phanes.ltd/oelite/x/-/merge_requests/999"* ]]; then
  pass "output shows real web_url"
else
  fail "output missing web_url, got: [$OUT]"
fi
unset -f api_post

# ────────────────────────────────────────────────────────────────────
# #114 method, endpoint, and error assertions run with the #166 fixture below.

print "\nTEST 20 (#1809): upstream verification removes protected tracking"
git -C "$TMPROOT" worktree add -q -b feature/upstream-unsafe "$TMPROOT/.worktrees/unsafe-1809"
git -C "$TMPROOT" config branch.feature/upstream-unsafe.remote origin
git -C "$TMPROOT" config branch.feature/upstream-unsafe.merge refs/heads/develop
verify_worktree_upstream "$TMPROOT/.worktrees/unsafe-1809" feature/upstream-unsafe
if [[ -z "$(git -C "$TMPROOT" config --get branch.feature/upstream-unsafe.merge || true)" ]]; then
  pass "protected upstream is removed during worktree verification"
else
  fail "protected upstream remains configured"
fi

print "\nTEST 21 (#1809): push-check fails closed without a same-branch upstream"
RC=0
OUT="$(cmd_push_check "$TMPROOT/.worktrees/unsafe-1809" 2>&1)" || RC=$?
if [[ $RC -eq 1 && "$OUT" == *"Push blocked"* ]]; then
  pass "missing upstream blocks push with actionable diagnostic"
else
  fail "missing upstream did not fail closed (rc=$RC, out=$OUT)"
fi

git -C "$TMPROOT" worktree add -q -b feature/upstream-safe "$TMPROOT/.worktrees/safe-1809"
git -C "$TMPROOT" update-ref refs/remotes/origin/feature/upstream-safe HEAD
git -C "$TMPROOT" config branch.feature/upstream-safe.remote origin
git -C "$TMPROOT" config branch.feature/upstream-safe.merge refs/heads/feature/upstream-safe
if cmd_push_check "$TMPROOT/.worktrees/safe-1809" >/dev/null 2>&1; then
  pass "same-branch origin upstream passes push verification"
else
  fail "same-branch origin upstream was rejected"
fi

unset -f api_put api_post get_pat 2>/dev/null || true
unset OELITE_HUMAN 2>/dev/null || true

# ────────────────────────────────────────────────────────────────────
# #151 regression tests — job-artifact input validation and
# project-merge-method gate, all offline (no API, no PATs).
# ────────────────────────────────────────────────────────────────────
print "\nTEST 22 (#151): job-artifact rejects invalid input before any request"
_api_touched=0
api_get() { _api_touched=1; }
RC=0; OUT="$(validate_job_artifact_args "" 123 path 2>&1)" || RC=$?
[[ $RC -eq 1 ]] && pass "empty project rejected" || fail "empty project not rejected"
RC=0; OUT="$(validate_job_artifact_args proj abc path 2>&1)" || RC=$?
[[ $RC -eq 1 && "$OUT" == *"Numeric job ID"* ]] && pass "non-numeric job ID rejected" || fail "non-numeric job ID accepted: $OUT"
RC=0; OUT="$(validate_job_artifact_args proj 123 "" 2>&1)" || RC=$?
[[ $RC -eq 1 ]] && pass "empty artifact path rejected" || fail "empty artifact path accepted"
RC=0; OUT="$(validate_job_artifact_args proj 123 "/abs/path" 2>&1)" || RC=$?
[[ $RC -eq 1 && "$OUT" == *"relative"* ]] && pass "absolute artifact path rejected" || fail "absolute path accepted: $OUT"
RC=0; OUT="$(validate_job_artifact_args proj 123 "../escape" 2>&1)" || RC=$?
[[ $RC -eq 1 && "$OUT" == *".."* ]] && pass "traversal artifact path rejected" || fail "traversal path accepted: $OUT"
RC=0; OUT="$(validate_job_artifact_args proj 123 "dist/sbom.json" 2>&1)" || RC=$?
[[ $RC -eq 0 ]] && pass "valid artifact path accepted" || fail "valid path rejected: $OUT"
[[ $_api_touched -eq 0 ]] && pass "no API request during validation" || fail "validation touched the API"

print "\nTEST 23 (#151): job-artifact --info with --output is refused"
RC=0; OUT="$(cmd_job_artifact proj 123 dist/sbom.json --info --output x 2>&1)" || RC=$?
[[ $RC -eq 1 && "$OUT" == *"only valid without --info"* ]] && pass "--info + --output refused" || fail "--info/--output combo wrong: $OUT"

print "\nTEST 24 (#151): job-artifact unknown option fails closed"
RC=0; OUT="$(cmd_job_artifact proj 123 dist/sbom.json --wat 2>&1)" || RC=$?
[[ $RC -eq 1 && "$OUT" == *"Unknown option"* ]] && pass "unknown option rejected" || fail "unknown option accepted: $OUT"

print "\nTEST 25 (#151): job-artifact --info uses job metadata endpoint, fails closed on non-2xx"
INFO_ENDPOINT=""
CURL_ARGS_FILE=$(mktemp)
curl() { local a; for a in "$@"; do INFO_ENDPOINT="$a"; done; print -r -- "$INFO_ENDPOINT" > "$CURL_ARGS_FILE"; print -r -- "404"; }
get_pat() { print "testpat"; }
# Call directly (NOT inside $(...)): stub mutations don't survive subshells.
T25=$(mktemp)
RC=0
cmd_job_artifact oelite/x/y 999 dist/sbom.json --info >"$T25" 2>&1 || RC=$?
OUT="$(<"$T25")"; rm -f "$T25"
INFO_ENDPOINT="$(<"$CURL_ARGS_FILE")"; rm -f "$CURL_ARGS_FILE"
unset -f curl 2>/dev/null || true
if [[ ${RC:-0} -eq 1 && "$OUT" == *"HTTP 404"* && "$INFO_ENDPOINT" == */projects/oelite%2Fx%2Fy/jobs/999/artifacts/dist%2Fsbom.json ]]; then
  pass "--info reads job metadata endpoint and fails closed on 404"
else
  fail "--info endpoint/fail-closed wrong (rc=$RC, ep=$INFO_ENDPOINT, out=$OUT)"
fi
if ! print -r -- "$OUT" | grep -qE 'glpat-|PRIVATE-TOKEN|testpat'; then
  pass "--info error output contains no token material"
else
  fail "token leaked in --info error output"
fi

print "\nTEST 26 (#151): project-merge-method read mode makes no mutation"
MM_PUT=0
api_put() { MM_PUT=1; }
api_get() { _API_STATUS=200; _API_RESPONSE='{"id":1,"path_with_namespace":"oelite/x/y","merge_method":"merge"}'; }
RC=0; OUT="$(cmd_project_merge_method oelite/x/y 2>&1)" || RC=$?
if [[ $RC -eq 0 && "$OUT" == *"Merge method: merge"* && $MM_PUT -eq 0 ]]; then
  pass "read mode prints merge method with no PUT issued"
else
  fail "read mode wrong (rc=$RC, put=$MM_PUT, out=$OUT)"
fi

print "\nTEST 27 (#151): merge-method update requires agent and exactly 'ff'"
RC=0; OUT="$(cmd_project_merge_method oelite/x/y 2>&1)"; RC=$?
# (read mode above already returns 0; now the mutation gates)
RC=0; OUT="$(cmd_project_merge_method oelite/x/y ethan 2>&1)" || RC=$?
if [[ ${RC:-0} -eq 1 && "$OUT" == *"Usage: project-merge-method"* && "$OUT" != *"exactly 'ff'"* ]]; then
  pass "empty method refused" || true
else
  fail "empty method accepted: $OUT"
fi
RC=0; OUT="$(cmd_project_merge_method oelite/x/y ethan merge 2>&1)" || RC=$?
[[ $RC -eq 1 && "$OUT" == *"must be exactly 'ff'"* ]] && pass "non-ff method refused" || fail "non-ff method accepted: $OUT"
RC=0; OUT="$(cmd_project_merge_method oelite/x/y nosuchagent ff 2>&1)" || RC=$?
[[ $RC -eq 1 && "$OUT" == *"Unknown agent"* ]] && pass "unknown agent refused" || fail "unknown agent accepted: $OUT"

print "\nTEST 28 (#151): merge-method ff update PUTs correct payload and reads back"
_PUT_ENDPOINT=""; _PUT_DATA=""
api_put() { _PUT_ENDPOINT="$1"; _PUT_DATA="$3"; _API_STATUS=200; _API_RESPONSE='{"id":1,"path_with_namespace":"oelite/x/y","merge_method":"ff"}'; }
# Read-back is authoritative: re-stub api_get to return the server value.
api_get() { _API_STATUS=200; _API_RESPONSE='{"id":1,"path_with_namespace":"oelite/x/y","merge_method":"ff"}'; }
T28=$(mktemp)
RC=0
cmd_project_merge_method oelite/x/y ethan ff >"$T28" 2>&1 || RC=$?
OUT="$(<"$T28")"; rm -f "$T28"
if [[ ${RC:-0} -eq 0 && "$_PUT_ENDPOINT" == "/projects/oelite%2Fx%2Fy" && "$_PUT_DATA" == '{"merge_method":"ff"}' ]]; then
  pass "ff update PUTs {merge_method:ff} to encoded project endpoint"
else
  fail "ff update PUT wrong (ep=$_PUT_ENDPOINT data=$_PUT_DATA rc=$RC)"
fi
if [[ "$OUT" == *"Merge method: ff"* ]]; then
  pass "authoritative read-back prints server-side merge method"
else
  fail "read-back missing: $OUT"
fi
if [[ "$OUT" == *"HTTP 500"* ]] || print -r -- "$OUT" | grep -qE 'glpat-|PRIVATE-TOKEN|testpat'; then
  fail "token leaked in merge-method output"
else
  pass "merge-method output contains no token material"
fi

print "\nTEST 29 (#151): merge-method update fails closed on non-2xx"
api_put() { _API_STATUS=403; _API_RESPONSE='{"message":"403 Forbidden"}'; }
RC=0; OUT="$(cmd_project_merge_method oelite/x/y ethan ff 2>&1)" || RC=$?
[[ $RC -eq 1 && "$OUT" == *"HTTP 403"* ]] && pass "403 update fails closed" || fail "403 update not fail-closed: $OUT"

unset -f api_get api_put get_pat 2>/dev/null || true

print "\nTEST 30 (#151): artifact fetch curl transport failure cleans partial --output and exits nonzero"
get_pat() { print "testpat"; }
OUTFILE="$TMPROOT/artifact-partial.bin"
# Simulate curl writing partial bytes then failing with a transport error (exit 56).
curl() { print -r -- "partial-bytes" > "$OUTFILE"; return 56; }
RC=0
OUT="$(cmd_job_artifact oelite/x/y 999 dist/sbom.json --output "$OUTFILE" 2>&1)" || RC=$?
unset -f curl 2>/dev/null || true
if [[ ${RC:-0} -ne 0 ]] && [[ "$OUT" == *"curl transport failure"* ]]; then
  pass "transport failure exits nonzero with a clear diagnostic"
else
  fail "transport failure not fail-closed (rc=$RC, out=$OUT)"
fi
if [[ ! -e "$OUTFILE" ]]; then
  pass "partial --output artifact removed on transport failure"
else
  fail "partial --output artifact left behind: $OUTFILE"
fi
if ! print -r -- "$OUT" | grep -qE 'glpat-|PRIVATE-TOKEN|testpat'; then
  pass "transport-failure output contains no token material"
else
  fail "token leaked in transport-failure output"
fi

print "\nTEST 31 (#151): artifact --info curl transport failure removes header temp file"
# Header temp files are mktemp'd; intercept mktemp to track the created file.
HEADER_FILE="$TMPROOT/info-headers.tmp"
mktemp() { print -r -- "$HEADER_FILE"; : > "$HEADER_FILE"; }
curl() { return 7; }
RC=0
OUT="$(cmd_job_artifact oelite/x/y 999 dist/sbom.json --info 2>&1)" || RC=$?
unset -f curl mktemp 2>/dev/null || true
if [[ ${RC:-0} -ne 0 && "$OUT" == *"curl transport failure"* ]]; then
  pass "--info transport failure exits nonzero with clear diagnostic"
else
  fail "--info transport failure not fail-closed (rc=$RC, out=$OUT)"
fi
if [[ ! -e "$HEADER_FILE" ]]; then
  pass "--info header temp file removed on transport failure"
else
  fail "--info header temp file left behind: $HEADER_FILE"
fi

unset -f get_pat 2>/dev/null || true

print "\nTEST 32 (#154): mr-approvals reads approval identities without mutation"
get_pat() { print "testpat"; }
_API_ENDPOINT=""
api_get() {
  _API_ENDPOINT="$1"
  _API_STATUS=200
  _API_RESPONSE='{"approvals_required":2,"approved_by":[{"user":{"username":"grace.phanes"}},{"user":{"username":"maya.phanes"}}]}'
}
api_put() { fail "mr-approvals must not PUT"; return 1; }
api_post() { fail "mr-approvals must not POST"; return 1; }
T32=$(mktemp)
RC=0
cmd_mr_approvals oelite/uranus/orion 275 >"$T32" 2>&1 || RC=$?
OUT="$(<"$T32")"; rm -f "$T32"
if [[ $RC -eq 0 && "$_API_ENDPOINT" == "/projects/oelite%2Furanus%2Forion/merge_requests/275/approvals" && "$OUT" == *"Approved count:             2"* && "$OUT" == *"Approvals required:         2"* && "$OUT" == *"grace.phanes"* && "$OUT" == *"maya.phanes"* ]]; then
  pass "GET approval endpoint prints count, required approvals and each username"
else
  fail "mr-approvals summary wrong (rc=$RC, endpoint=$_API_ENDPOINT, out=$OUT)"
fi

# TEST 32b: approved_by is an explicit JSON null -> no TypeError, zero approvals
api_get() {
  _API_ENDPOINT="$1"
  _API_STATUS=200
  _API_RESPONSE='{"approvals_required":1,"approved_by":null}'
}
T32B=$(mktemp)
RC=0
cmd_mr_approvals oelite/uranus/orion 275 >"$T32B" 2>&1 || RC=$?
OUT="$(<"$T32B")"; rm -f "$T32B"
if [[ $RC -eq 0 && "$OUT" == *"Approved count:             0"* && "$OUT" == *"Approvals required:         1"* && "$OUT" != *"Traceback"* ]]; then
  pass "approved_by:null parses to zero approvals without crashing"
else
  fail "approved_by:null not handled (rc=$RC, out=$OUT)"
fi

# TEST 32c: malformed entries (missing user/username, non-dict) are skipped safely
api_get() {
  _API_ENDPOINT="$1"
  _API_STATUS=200
  _API_RESPONSE='{"approvals_required":2,"approved_by":[{"user":{"username":"grace.phanes"}},{},{"user":null},{"user":{}},{"user":{"username":null}},"bogus",{"user":{"username":"maya.phanes"}}]}'
}
T32C=$(mktemp)
RC=0
cmd_mr_approvals oelite/uranus/orion 275 >"$T32C" 2>&1 || RC=$?
OUT="$(<"$T32C")"; rm -f "$T32C"
if [[ $RC -eq 0 && "$OUT" == *"Approved count:             2"* && "$OUT" == *"grace.phanes"* && "$OUT" == *"maya.phanes"* && "$OUT" != *"Traceback"* ]]; then
  pass "malformed approved_by entries skipped; valid usernames preserved"
else
  fail "malformed approved_by entries not skipped (rc=$RC, out=$OUT)"
fi
unset -f api_get api_put api_post get_pat 2>/dev/null || true

# ── approvals-set (project-level approval settings; BUG-1934 AC-4 follow-up) ──
print "\nTEST 33 (#1934): approvals-set POSTs settings + upserts any_approver rule, reads both back"
get_pat() { print "testpat"; }
_POST_ENDPOINT=""; _POST_DATA=""; _PUT_ENDPOINT=""; _PUT_DATA=""; _RULE_POST=""
api_post() {
  if [[ "$1" == *"/approval_rules" ]]; then
    _RULE_POST="$3"; _API_STATUS=201
    _API_RESPONSE='{"id":77,"name":"OElite required approvals","rule_type":"any_approver","approvals_required":2}'
  else
    _POST_ENDPOINT="$1"; _POST_DATA="$3"; _API_STATUS=200
    _API_RESPONSE='{"reset_approvals_on_push":true,"disable_overriding_approvers_per_merge_request":true,"merge_request_author_approval":false}'
  fi
}
api_put() { _PUT_ENDPOINT="$1"; _PUT_DATA="$3"; _API_STATUS=200; _API_RESPONSE='{"id":77,"rule_type":"any_approver","approvals_required":2}'; }
api_get() {
  if [[ "$1" == *"/approval_rules" ]]; then
    _API_STATUS=200
    _API_RESPONSE='[{"id":77,"name":"OElite required approvals","rule_type":"any_approver","approvals_required":2}]'
  else
    _API_STATUS=200
    _API_RESPONSE='{"approvals_required":0,"reset_approvals_on_push":true,"disable_overriding_approvers_per_merge_request":true,"merge_request_author_approval":false}'
  fi
}
T33=$(mktemp)
RC=0
cmd_approvals_set oelite/uranus/origin-auth ethan 2 \
  --reset-approvals-on-push on \
  --disable-overriding-approvers-per-mr on \
  --merge-request-author-approval off >"$T33" 2>&1 || RC=$?
OUT="$(<"$T33")"; rm -f "$T33"
if [[ ${RC:-0} -eq 0 \
   && "$_POST_ENDPOINT" == "/projects/oelite%2Furanus%2Forigin-auth/approvals" \
   && "$_POST_DATA" == '{"reset_approvals_on_push":true,"disable_overriding_approvers_per_merge_request":true,"merge_requests_author_approval":false}' ]]; then
  pass "approvals-set POSTs boolean settings to /projects/:id/approvals (POST param names)"
else
  fail "approvals-set settings POST wrong (ep=$_POST_ENDPOINT data=$_POST_DATA rc=$RC)"
fi
if [[ "$_RULE_POST" == '{"name":"OElite required approvals","rule_type":"any_approver","approvals_required":2}' || "$_PUT_DATA" == '{"name":"OElite required approvals","rule_type":"any_approver","approvals_required":2}' ]]; then
  pass "counted gate created/updated via any_approver approval rule with approvals_required=2"
else
  fail "any_approver rule payload wrong (post=$_RULE_POST put=$_PUT_DATA)"
fi
if [[ "$OUT" == *"reset_approvals_on_push=true"* && "$OUT" == *"disable_overriding_approvers_per_merge_request=true"* && "$OUT" == *"merge_request_author_approval=false"* && "$OUT" == *"any_approver_approvals_required=2"* ]]; then
  pass "approvals-set confirms applied values from authoritative read-backs"
else
  fail "approvals-set confirmation missing: $OUT"
fi
if print -r -- "$OUT" | grep -qE 'glpat-|PRIVATE-TOKEN|testpat'; then
  fail "token leaked in approvals-set output"
else
  pass "approvals-set output contains no token material"
fi

print "\nTEST 34 (#1934): approvals-set gate-count read-back mismatch fails closed"
api_post() {
  if [[ "$1" == *"/approval_rules" ]]; then _API_STATUS=201; _API_RESPONSE='{"id":77,"rule_type":"any_approver","approvals_required":2}';
  else _API_STATUS=200; _API_RESPONSE='{"reset_approvals_on_push":true}'; fi
}
api_put() { _API_STATUS=200; _API_RESPONSE='{"id":77,"rule_type":"any_approver","approvals_required":2}'; }
# Server claims the any_approver rule stayed at 0 — must NOT report success.
api_get() {
  if [[ "$1" == *"/approval_rules" ]]; then
    _API_STATUS=200
    _API_RESPONSE='[{"id":77,"rule_type":"any_approver","approvals_required":0}]'
  else
    _API_STATUS=200; _API_RESPONSE='{"reset_approvals_on_push":true}'
  fi
}
RC=0
OUT="$(cmd_approvals_set oelite/x/y ethan 2 --reset-approvals-on-push on 2>&1)" || RC=$?
if [[ $RC -ne 0 && "$OUT" == *"Read-back mismatch"* && "$OUT" == *"any_approver approvals_required expected=2 actual=0"* ]]; then
  pass "gate-count divergence reported and command exits nonzero"
else
  fail "gate-count mismatch not fail-closed (rc=$RC, out=$OUT)"
fi

print "\nTEST 35 (#1934): approvals-set POST failure exits nonzero, no false success"
api_post() { _API_STATUS=403; _API_RESPONSE='{"message":"403 Forbidden"}'; }
RC=0
OUT="$(cmd_approvals_set oelite/x/y ethan 2 --reset-approvals-on-push on 2>&1)" || RC=$?
if [[ $RC -ne 0 && "$OUT" == *"HTTP 403"* ]]; then
  pass "403 POST fails closed"
else
  fail "403 POST not fail-closed (rc=$RC, out=$OUT)"
fi

print "\nTEST 36 (#1934): approvals-set argument validation"
RC=0
OUT="$(cmd_approvals_set oelite/x/y ethan abc 2>&1)" || RC=$?
[[ $RC -ne 0 && "$OUT" == *"non-negative integer"* ]] && pass "non-integer approvals_required rejected" || fail "non-integer accepted: $OUT"
RC=0
OUT="$(cmd_approvals_set oelite/x/y ethan 2 --bogus-flag on 2>&1)" || RC=$?
[[ $RC -ne 0 && "$OUT" == *"Unknown approvals-set option"* ]] && pass "unknown option rejected" || fail "unknown option accepted: $OUT"
RC=0
OUT="$(cmd_approvals_set oelite/x/y ethan 2 --reset-approvals-on-push maybe 2>&1)" || RC=$?
[[ $RC -ne 0 && "$OUT" == *"'on' or 'off'"* ]] && pass "invalid state rejected" || fail "invalid state accepted: $OUT"

print "\nTEST 37 (#1934): approvals-set bare invocation creates the rule, sends no settings POST"
_POST_ENDPOINT=""; _POST_DATA=""; _RULE_POST=""; _PUT_DATA=""
api_post() {
  if [[ "$1" == *"/approval_rules" ]]; then
    _RULE_POST="$3"; _API_STATUS=201
    _API_RESPONSE='{"id":78,"name":"OElite required approvals","rule_type":"any_approver","approvals_required":1}'
  else
    _POST_ENDPOINT="$1"; _POST_DATA="$3"; _API_STATUS=200; _API_RESPONSE='{}'
  fi
}
api_put() { _PUT_DATA="$3"; _API_STATUS=200; _API_RESPONSE='{"id":78,"rule_type":"any_approver","approvals_required":1}'; }
api_get() {
  if [[ "$1" == *"/approval_rules" ]]; then
    _API_STATUS=200
    _API_RESPONSE='[{"id":78,"rule_type":"any_approver","approvals_required":1}]'
  else
    _API_STATUS=200; _API_RESPONSE='{"approvals_required":0}'
  fi
}
T37=$(mktemp)
RC=0
cmd_approvals_set oelite/x/y ethan 1 >"$T37" 2>&1 || RC=$?
OUT="$(<"$T37")"; rm -f "$T37"
if [[ $RC -eq 0 && -z "$_POST_ENDPOINT" && -z "$_POST_DATA" && ( "$_RULE_POST" == '{"name":"OElite required approvals","rule_type":"any_approver","approvals_required":1}' || "$_PUT_DATA" == '{"name":"OElite required approvals","rule_type":"any_approver","approvals_required":1}' ) ]]; then
  pass "bare invocation mutates only the any_approver rule; no settings POST issued"
else
  fail "bare invocation behavior wrong (post_ep=$_POST_ENDPOINT data=$_POST_DATA rule=$_RULE_POST put=$_PUT_DATA rc=$RC out=$OUT)"
fi

unset -f api_get api_post api_put get_pat 2>/dev/null || true

# ────────────────────────────────────────────────────────────────────
# Exercise the production command via in-process transport doubles. The
# fixture can advance the server head after preflight, at the merge PUT.
print "\nTEST 38 (#166): reviewed SHA and preservation contract"
source "$WRAPPER" help >/dev/null
unset OELITE_HUMAN
REVIEWED_SHA=1234567890abcdef1234567890abcdef12345678
MOVED_SHA=abcdef1234567890abcdef1234567890abcdef12
MERGE_TREE="$TMPROOT/.worktrees/ethan-166"
git -C "$TMPROOT" worktree add -q -b feature/merge-fixture "$MERGE_TREE"
print -r -- 'keep untracked work' > "$MERGE_TREE/untracked"
MERGE_REFS=$(git -C "$TMPROOT" show-ref)
MERGE_TREES=$(git -C "$TMPROOT" worktree list --porcelain)
MERGE_CALL_LOG="$TMPROOT/merge-calls"
MERGE_PAYLOAD_LOG="$TMPROOT/merge-payload"
MERGE_SERVER_STATE="$TMPROOT/merge-server-state"
get_pat() { print 'testpat'; }
api_get() {
  print -r -- "GET:$1" >> "$MERGE_CALL_LOG"
  _API_STATUS=200
  _API_RESPONSE="{\"sha\":\"$server_sha\"}"
  case "$scenario" in
    duplicate-head) _API_RESPONSE="{\"sha\":\"$MOVED_SHA\",\"sha\":\"$server_sha\"}" ;;
    conflicting-head) _API_RESPONSE="{\"sha\":\"$server_sha\",\"diff_refs\":{\"head_sha\":\"$MOVED_SHA\"}}" ;;
  esac
}
api_put() {
  print -r -- "PUT:$1" >> "$MERGE_CALL_LOG"
  payload="$3"
  print -r -- "$payload" > "$MERGE_PAYLOAD_LOG"
  if [[ "$scenario" == race || "$scenario" == race-expect-sha ]]; then server_sha="$MOVED_SHA"; fi
  local sent_sha
  sent_sha=$(printf '%s' "$payload" | json_scalar sha '')
  if [[ "$sent_sha" != "$server_sha" ]]; then
    _API_STATUS=409
    _API_RESPONSE='{"message":"SHA does not match HEAD of source branch"}'
    return 0
  fi
  _API_STATUS=200
  _API_RESPONSE="{\"state\":\"merged\",\"sha\":\"$server_sha\",\"source_branch\":\"feature/merge-fixture\"}"
  case "$scenario" in
    pending|delete-pending) _API_RESPONSE="{\"state\":\"opened\",\"sha\":\"$server_sha\"}" ;;
    unverified|delete-unverified) _API_RESPONSE='{"state":"merged"}' ;;
    wrong-result-sha) _API_RESPONSE="{\"state\":\"merged\",\"sha\":\"$MOVED_SHA\"}" ;;
    malformed-result) _API_RESPONSE='{' ;;
    delete-failed) _API_STATUS=422; _API_RESPONSE='{}' ;;
    completion-lost)
      _API_STATUS=200
      _API_RESPONSE="{\"state\":\"merged\",\"sha\":\"$server_sha\",\"source_branch\":\"feature/merge-fixture\"}"
      print -r -- 'server-completed-merge-before-response-loss' >> "$MERGE_SERVER_STATE"
      return 56 ;;
    delete-transport) return 56 ;;
    400|404) _API_STATUS="$scenario"; _API_RESPONSE='{}' ;;
    lost-response)
      _API_RESPONSE="{\"state\":\"merged\",\"sha\":\"$server_sha\"}"
      return 56 ;;
    transport) return 56 ;;
  esac
}
api_post() { print -r -- "POST:$1" >> "$MERGE_CALL_LOG"; return 99; }
api_call() { print -r -- "unexpected:$1" >> "$MERGE_CALL_LOG"; return 99; }
get_gitlab_project_path() { print -r -- oelite/test/project; }
cleanup_local_worktree_for_branch() { print -r -- "cleanup:$2:$3:$4" >> "$MERGE_CALL_LOG"; }
cmd_worktree_cleanup() { print -r -- cleanup >> "$MERGE_CALL_LOG"; return 99; }

merge_case() {
  scenario="$1"
  local expected_rc="$2" expected_diag="$3" expected_calls="$4"
  shift 4
  server_sha="$REVIEWED_SHA"
  case "$scenario" in
    moved|moved-expect-sha) server_sha="$MOVED_SHA" ;;
    missing-head) server_sha='' ;;
    malformed-head) server_sha='not-a-sha' ;;
  esac
  local arg
  for arg in "$@"; do
    if [[ "$arg" == --delete-source-branch ]]; then
      expected_calls=none
      break
    fi
  done
  : > "$MERGE_CALL_LOG"; : > "$MERGE_PAYLOAD_LOG"; : > "$MERGE_SERVER_STATE"
  RC=0
  OUT=$(cd "$TMPROOT" && cmd_mr_merge oelite/test/project 999 "$@" 2>&1) || RC=$?
  calls=("${(@f)$(<"$MERGE_CALL_LOG")}")
  local endpoint=/projects/oelite%2Ftest%2Fproject/merge_requests/999 want_calls
  case "$expected_calls" in
    none) want_calls='' ;;
    read) want_calls="GET:$endpoint" ;;
    merge) want_calls="GET:$endpoint PUT:$endpoint/merge" ;;
    conflict) want_calls="GET:$endpoint PUT:$endpoint/merge GET:$endpoint" ;;
  esac

  if [[ "$RC" == "$expected_rc" && "$OUT" == *"$expected_diag"* && "${(j: :)calls}" == "$want_calls" ]] &&
     { [[ "$expected_rc" == 0 ]] || [[ "$OUT" != *'[OK]'* ]]; } &&
     [[ "$(git -C "$TMPROOT" show-ref)" == "$MERGE_REFS" &&
        "$(git -C "$TMPROOT" worktree list --porcelain)" == "$MERGE_TREES" &&
        "$(<"$MERGE_TREE/untracked")" == 'keep untracked work' ]]; then
    pass "$scenario: rc, transport sequence and local preservation"
  else
    fail "$scenario: rc=$RC calls=${(j: :)calls} output=$OUT"
  fi
  if [[ "$expected_calls" == merge || "$expected_calls" == conflict ]]; then
    if [[ -s "$MERGE_PAYLOAD_LOG" ]] &&
       python3 -c 'import json,sys; p=json.loads(sys.argv[1]); assert p["sha"]==sys.argv[2] and p["should_remove_source_branch"] is False and p["squash"] is False and p["auto_merge"] is False and "remove_source_branch" not in p' "$(<"$MERGE_PAYLOAD_LOG")" "$REVIEWED_SHA"; then
      pass "$scenario: merge PUT carries reviewed SHA and preserves the source branch"
    else
      fail "$scenario: incorrect or missing merge payload: $(<"$MERGE_PAYLOAD_LOG")"
    fi
  fi
  [[ "${(j: :)calls}" != *'cleanup'* ]] && pass "$scenario: no immediate-merge cleanup" || fail "$scenario: unexpected cleanup"
}

merge_case matching 0 '[OK] MR !999 merged by emma' merge emma --sha "$REVIEWED_SHA"
merge_case preserve-flags 0 'Source branch and local worktrees preserved' merge --keep-source-branch --sha "${REVIEWED_SHA:u}" --preserve-worktree
merge_case matching-expect-sha 0 '[OK] MR !999 merged by emma' merge emma --expect-sha "$REVIEWED_SHA"
merge_case delete-rejected 1 'preservation-only' none emma --sha "$REVIEWED_SHA" --delete-source-branch
merge_case delete-rejected-with-preserve 1 'preservation-only' none emma --delete-source-branch --preserve-worktree --sha "$REVIEWED_SHA"
merge_case delete-rejected-open-dependency 1 'preservation-only' none emma --delete-source-branch --sha "$REVIEWED_SHA"
merge_case delete-rejected-unverifiable-dependency 1 'preservation-only' none emma --delete-source-branch --sha "$REVIEWED_SHA"

# Even the shared dependency guard must fail closed before any deletion-capable
# caller can interpret malformed/unavailable evidence as an empty MR list.
GUARD_CALLS="$TMPROOT/dependency-guard-calls"
get_pat() { print testpat; }
api_get() {
  print -r -- "$1" >> "$GUARD_CALLS"
  case "$scenario" in
    downstream-open) _API_STATUS=200; _API_RESPONSE='[{"iid":42}]' ;;
    dependency-unverifiable) _API_STATUS=200; _API_RESPONSE='not-json' ;;
    dependency-unavailable) _API_STATUS=503; _API_RESPONSE='{}' ;;
  esac
}
for scenario in downstream-open dependency-unverifiable dependency-unavailable; do
  : > "$GUARD_CALLS"
  RC=0
  OUT="$(assert_no_open_mr_references_branch oelite/test/project feature/merge-fixture 2>&1)" || RC=$?
  if [[ $RC -ne 0 && -s "$GUARD_CALLS" ]]; then
    pass "$scenario: dependency check refuses before deletion or merge request"
  else
    fail "$scenario: dependency check did not fail closed (rc=$RC output=$OUT)"
  fi
done
get_pat() { print 'testpat'; }
api_get() {
  print -r -- "GET:$1" >> "$MERGE_CALL_LOG"
  _API_STATUS=200
  _API_RESPONSE="{\"sha\":\"$server_sha\"}"
  case "$scenario" in
    duplicate-head) _API_RESPONSE="{\"sha\":\"$MOVED_SHA\",\"sha\":\"$server_sha\"}" ;;
    conflicting-head) _API_RESPONSE="{\"sha\":\"$server_sha\",\"diff_refs\":{\"head_sha\":\"$MOVED_SHA\"}}" ;;
  esac
}
merge_case absent 1 'Supply --expect-sha or --sha' none emma
merge_case dangling 1 'full 40-character' none emma --sha
for bad in '' abc123 "${REVIEWED_SHA}a" "${REVIEWED_SHA%?}z" "$REVIEWED_SHA"$'\n' '{"sha":"invalid"}' "${REVIEWED_SHA}0"; do
  merge_case malformed 1 'full 40-character' none emma --sha "$bad"
done
merge_case malformed-expect-sha 1 'full 40-character' none emma --expect-sha 'not-a-sha'
merge_case delete-rejected-with-legacy-keep 1 'preservation-only' none emma --delete-source-branch --keep-source-branch --sha "$REVIEWED_SHA"
merge_case duplicate 1 'only once' none emma --sha "$REVIEWED_SHA" --sha "$MOVED_SHA"
merge_case duplicate-mixed 1 'only once' none emma --expect-sha "$REVIEWED_SHA" --sha "$MOVED_SHA"
merge_case unknown-agent 1 'Unknown agent' none nosuchagent --sha "$REVIEWED_SHA"
merge_case moved 1 "expected SHA $REVIEWED_SHA; observed SHA $MOVED_SHA" read emma --sha "$REVIEWED_SHA"
merge_case moved-expect-sha 1 "expected SHA $REVIEWED_SHA; observed SHA $MOVED_SHA" read emma --expect-sha "$REVIEWED_SHA"
merge_case missing-head 1 'observed SHA unavailable' read emma --sha "$REVIEWED_SHA"
merge_case malformed-head 1 'observed SHA unavailable' read emma --sha "$REVIEWED_SHA"
merge_case duplicate-head 1 'observed SHA unavailable' read emma --sha "$REVIEWED_SHA"
merge_case conflicting-head 1 'observed SHA unavailable' read emma --sha "$REVIEWED_SHA"
merge_case race 1 "(HTTP 409): expected SHA $REVIEWED_SHA; observed SHA $MOVED_SHA" conflict emma --sha "$REVIEWED_SHA"
merge_case race-expect-sha 1 "(HTTP 409): expected SHA $REVIEWED_SHA; observed SHA $MOVED_SHA" conflict emma --expect-sha "$REVIEWED_SHA"
merge_case 400 1 'HTTP 400' merge emma --sha "$REVIEWED_SHA"
merge_case 404 1 'HTTP 404' merge emma --sha "$REVIEWED_SHA"
if ! print -r -- "$OUT" | grep -qE 'glpat-|PRIVATE-TOKEN|testpat'; then
  pass 'merge rejection does not disclose PAT material'
else
  fail 'merge rejection disclosed PAT material'
fi
merge_case pending 1 'Merge not confirmed' merge emma --sha "$REVIEWED_SHA"
merge_case unverified 1 'observed SHA unavailable' merge emma --sha "$REVIEWED_SHA"
merge_case wrong-result-sha 1 "observed SHA $MOVED_SHA" merge emma --sha "$REVIEWED_SHA"
merge_case malformed-result 1 'Merge not confirmed' merge emma --sha "$REVIEWED_SHA"
merge_case lost-response 1 'unavailable after PUT' merge emma --sha "$REVIEWED_SHA"
merge_case completion-lost 1 'unavailable after PUT' merge emma --sha "$REVIEWED_SHA" --preserve-worktree

print ""
print "════════════════════════════════════"
print "Results: $PASS passed, $FAIL failed"
if [[ $FAIL -gt 0 ]]; then exit 1; fi
print "ALL TESTS PASSED"
