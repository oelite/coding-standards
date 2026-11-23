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

# INFRA-288 TEST 11: mr-merge payload honors --keep-source-branch /
# --delete-source-branch — exercises the REAL shipped cmd_mr_merge code
# (Grace review, MR !91 blocker #1: the previous version of this test
# rebuilt the payload with its OWN expression, testing a copy instead of
# the shipped code). api_put is stubbed to capture the JSON payload and
# get_pat is stubbed so no GitLab state is touched. The test FAILS if the
# truthiness bug (`[[ $delete_source_branch ]]` — always true for a
# non-empty string) is reintroduced, because --keep-source-branch would
# then still emit should_remove_source_branch: true.
print "\nTEST 11 (#288): mr-merge payload reflects source-branch flag (real cmd_mr_merge)"
_captured_data=""
api_put()   { _captured_data="$3"; _API_STATUS=200; _API_RESPONSE='{"state":"merged"}'; }
get_pat()   { print "testpat"; }
export OELITE_HUMAN=1  # skip post-merge local cleanup in cmd_mr_merge

# --keep-source-branch must produce should_remove_source_branch: false
_captured_data=""
cmd_mr_merge oelite/helios/kortex 999 emma --keep-source-branch >/dev/null 2>&1 || true
KEEP_PAYLOAD="$_captured_data"
if [[ "$KEEP_PAYLOAD" == *'"should_remove_source_branch": false'* ]]; then
  pass "--keep-source-branch payload has should_remove_source_branch=false (real cmd_mr_merge)"
else
  fail "--keep-source-branch payload wrong: $KEEP_PAYLOAD"
fi
if [[ "$KEEP_PAYLOAD" != *'"should_remove_source_branch": true'* ]]; then
  pass "--keep-source-branch payload does NOT contain true (truthiness-bug regression guard)"
else
  fail "TRUTHINESS BUG reintroduced: --keep-source-branch still sends true"
fi

# Default (no flag) must produce should_remove_source_branch: true (unchanged)
_captured_data=""
cmd_mr_merge oelite/helios/kortex 999 emma >/dev/null 2>&1 || true
DEFAULT_PAYLOAD="$_captured_data"
if [[ "$DEFAULT_PAYLOAD" == *'"should_remove_source_branch": true'* ]]; then
  pass "default payload has should_remove_source_branch=true (real cmd_mr_merge)"
else
  fail "default payload wrong: $DEFAULT_PAYLOAD"
fi

# Explicit --delete-source-branch must also produce true
_captured_data=""
cmd_mr_merge oelite/helios/kortex 999 emma --delete-source-branch >/dev/null 2>&1 || true
DELETE_PAYLOAD="$_captured_data"
if [[ "$DELETE_PAYLOAD" == *'"should_remove_source_branch": true'* ]]; then
  pass "--delete-source-branch payload has should_remove_source_branch=true (real cmd_mr_merge)"
else
  fail "--delete-source-branch payload wrong: $DELETE_PAYLOAD"
fi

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
# BUG-123 (#114): mr-merge returns HTTP 404 on this GitLab instance even
# for approved, mergeable MRs. Safe probes (wrong-sha PUT returns 409, no
# merge performed) proved the /merge route is method-sensitive here: PUT
# reaches the merge handler, POST 404s. The wrapper now issues PUT.
# Regression tests below stub the api_* helpers — no real merges, no
# network — and exercise the REAL shipped cmd_mr_merge.
#   — TEST 16: cmd_mr_merge issues PUT (not POST) to .../merge
#   — TEST 17: PUT 200 merged-state success path prints state + skips cleanup
#   — TEST 18: PUT 409 (sha mismatch / not mergeable) fails with HTTP in error
#   — TEST 19: endpoint construction encodes nested project paths correctly;
#     404 diagnostics include safe endpoint/status/body context, never PATs.
# ────────────────────────────────────────────────────────────────────

print "\nTEST 16 (#114): cmd_mr_merge sends PUT (not POST) to /merge endpoint"
# Restore REAL cmd_mr_merge in case earlier stubs lingered, then intercept
# BOTH verbs and record which one the shipped code actually calls.
set +e
unset -f api_put api_post 2>/dev/null
set -e
source "$WRAPPER" help >/dev/null
_merge_calls=""
api_put()  { _merge_calls="$1|PUT"; _API_STATUS=200; _API_RESPONSE='{"state":"merged","merged_at":"2026-11-05T00:00:00Z","source_branch":"feature/x"}'; }
api_post() { _merge_calls="$1|POST"; _API_STATUS=200; _API_RESPONSE='{"state":"merged","merged_at":"2026-11-05T00:00:00Z","source_branch":"feature/x"}'; }
get_pat()  { print "testpat"; }
export OELITE_HUMAN=1
cmd_mr_merge oelite/coding-standards 999 emma >/dev/null 2>&1 || true
ENDPOINT="${_merge_calls%%|*}"; VERB="${_merge_calls##*|}"
if [[ "$VERB" == "PUT" && "$ENDPOINT" == "/projects/oelite%2Fcoding-standards/merge_requests/999/merge" ]]; then
  pass "cmd_mr_merge issues PUT to /projects/<enc>/merge_requests/<iid>/merge"
else
  fail "wrong verb/endpoint: verb=$VERB endpoint=$ENDPOINT"
fi
if [[ "$ENDPOINT" == *"%2F"* && "$ENDPOINT" != *"/oelite/"* ]]; then
  pass "nested project path URL-encoded (%2F), no raw slashes in path segment"
else
  fail "project path not URL-encoded: $ENDPOINT"
fi
_merge_calls=""
cmd_mr_merge oelite/helios/nexus 93 emma >/dev/null 2>&1 || true
if [[ "$_merge_calls" == "/projects/oelite%2Fhelios%2Fnexus/merge_requests/93/merge|PUT" ]]; then
  pass "multi-segment namespace oelite/helios/nexus encoded and IID preserved"
else
  fail "Nexus endpoint/IID construction wrong: $_merge_calls"
fi

print "\nTEST 17 (#114): cmd_mr_merge success path reports merged state"
# Re-stub with a recording PUT; success branch must print State: merged and
# must NOT attempt any further verb fallback.
_merge_calls=""
api_put()  { _merge_calls="$_merge_calls PUT:$1"; _API_STATUS=200; _API_RESPONSE='{"state":"merged","merged_at":"2026-11-05T00:00:00Z","source_branch":"feature/x"}'; }
# Call directly (NOT inside $(...)): command substitution runs in a subshell,
# so mutations to _merge_calls would not propagate to this shell.
OUT_FILE=$(mktemp)
cmd_mr_merge oelite/helios/nexus 999 emma >"$OUT_FILE" 2>&1 || true
OUT="$(<"$OUT_FILE")"; rm -f "$OUT_FILE"
PUT_COUNT=$(print -r -- "$_merge_calls" | wc -w | tr -d ' ')
if [[ "$OUT" == *"State:      merged"* && "$OUT" == *"[OK] MR !999 merged by emma"* ]]; then
  pass "success output shows [OK] merged + State: merged"
else
  fail "success output wrong: $OUT"
fi
if [[ "$PUT_COUNT" -eq 1 ]]; then
  pass "exactly one merge request issued (no redundant fallback on 200)"
else
  fail "expected 1 PUT, got $PUT_COUNT ($_merge_calls)"
fi

print "\nTEST 18 (#114): cmd_mr_merge surfaces precise error on 409 (non-mergeable)"
api_put()  { _API_STATUS=409; _API_RESPONSE='{"message":"SHA does not match HEAD of source branch: abc123"}'; }
RC=0
OUT="$(cmd_mr_merge oelite/coding-standards 999 emma 2>&1)" || RC=$?
if [[ $RC -eq 1 && "$OUT" == *"HTTP 409"* && "$OUT" == *"SHA does not match"* ]]; then
  pass "409 fails with exit 1 and body context (no silent success, no issue side-effects)"
else
  fail "409 handling wrong (rc=$RC, out=$OUT)"
fi

print "\nTEST 19 (#114): merge error diagnostics never expose PAT material"
# The error path prints HTTP status + response body only. Assert no token-
# shaped secret appears in output for a failing call.
api_put()  { _API_STATUS=404; _API_RESPONSE='{"error":"404 Not Found"}'; }
RC=0
OUT="$(cmd_mr_merge oelite/coding-standards 999 emma 2>&1)" || RC=$?
if [[ $RC -eq 1 && "$OUT" == *"HTTP 404"* ]] && ! print -r -- "$OUT" | grep -qE 'glpat-|PRIVATE-TOKEN|testpat'; then
  pass "404 error includes endpoint context/status without any token leak"
else
  fail "404 diagnostics wrong or token leaked (rc=$RC, out=$OUT)"
fi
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
# TASK-MR-REVIEWED-SHA (#166): --sha binds immediate mr-merge to an
# explicitly reviewed source HEAD via GitLab's native merge `sha`
# precondition. Offline only: api_put / get_pat are stubbed, so no
# network call and no live merge.
#   — TEST 38: --sha adds `sha` to the same merge payload as the
#     existing parameters (all flag orders)
#   — TEST 39: default invocation keeps the historical payload with NO
#     sha key (caller compatibility)
#   — TEST 40: malformed/incomplete --sha input fails closed before
#     any API request (no truncated, non-hex, or injected values)
#   — TEST 41: HTTP 409 mismatch fails closed, one PUT only, explicit
#     mismatch diagnostic
#   — TEST 42: HTTP 400 required-sha rejection fails closed
#   — TEST 43: unknown/invalid flag combinations still rejected
# ────────────────────────────────────────────────────────────────────
set +e
unset -f api_put api_post get_pat 2>/dev/null
set -e
source "$WRAPPER" help >/dev/null

REVIEWED_SHA="00de935e78ca6f24a67c77ac89167023bb799fd3"

print "\nTEST 38 (#166): --sha binds reviewed HEAD in the same merge payload"
_api_calls=0
_captured_data=""
api_put() { _api_calls=$((_api_calls + 1)); _captured_data="$3"; _API_STATUS=200; _API_RESPONSE='{"state":"merged","merged_at":"2026-11-23T00:00:00Z","source_branch":"feature/x"}'; }
get_pat() { print "testpat"; }
export OELITE_HUMAN=1

_captured_data=""
cmd_mr_merge oelite/helios/kortex 999 emma --sha "$REVIEWED_SHA" >/dev/null 2>&1 || true
SHA_PAYLOAD="$_captured_data"
if [[ "$SHA_PAYLOAD" == *'"sha": "'"$REVIEWED_SHA"'"'* ]]; then
  pass "--sha payload carries the full reviewed SHA"
else
  fail "--sha payload missing/malformed SHA: $SHA_PAYLOAD"
fi
if [[ "$SHA_PAYLOAD" == *'"should_remove_source_branch": true'* && "$SHA_PAYLOAD" == *'"squash": false'* ]]; then
  pass "--sha merges with the pre-existing should_remove_source_branch/squash parameters"
else
  fail "--sha dropped existing merge parameters: $SHA_PAYLOAD"
fi
if python3 -c 'import json, sys; p=json.loads(sys.argv[1]); assert p.get("sha")=="'"$REVIEWED_SHA"'" and p.get("should_remove_source_branch") is True and p.get("squash") is False' "$SHA_PAYLOAD" 2>/dev/null; then
  pass "--sha payload is valid JSON with exactly the expected keys"
else
  fail "--sha payload is not valid JSON: $SHA_PAYLOAD"
fi

# Flag order must not drop either the sha or the source-branch choice.
_captured_data=""
cmd_mr_merge oelite/helios/kortex 999 emma --keep-source-branch --sha "$REVIEWED_SHA" >/dev/null 2>&1 || true
if [[ "$_captured_data" == *'"sha": "'"$REVIEWED_SHA"'"'* && "$_captured_data" == *'"should_remove_source_branch": false'* ]]; then
  pass "--keep-source-branch + --sha compose correctly"
else
  fail "--keep-source-branch + --sha payload wrong: $_captured_data"
fi
_captured_data=""
cmd_mr_merge oelite/helios/kortex 999 emma --sha "$REVIEWED_SHA" --keep-source-branch >/dev/null 2>&1 || true
if [[ "$_captured_data" == *'"sha": "'"$REVIEWED_SHA"'"'* && "$_captured_data" == *'"should_remove_source_branch": false'* ]]; then
  pass "--sha + --keep-source-branch (reversed order) composes correctly"
else
  fail "reversed-order payload wrong: $_captured_data"
fi

print "\nTEST 39 (#166): no --sha keeps the historical payload (no sha key)"
_captured_data=""
cmd_mr_merge oelite/helios/kortex 999 emma >/dev/null 2>&1 || true
if [[ "$_captured_data" == *'"should_remove_source_branch": true'* && "$_captured_data" != *'"sha"'* ]]; then
  pass "callers that omit --sha send no sha precondition (compatible)"
else
  fail "default payload changed unexpectedly: $_captured_data"
fi

print "\nTEST 40 (#166): malformed/incomplete --sha fails closed before any API call"
# A repeated --sha could silently let the first reviewed SHA be overwritten;
# the wrapper must refuse it instead of guessing.
_api_calls=0
RC=0
OUT="$(cmd_mr_merge oelite/helios/kortex 999 emma --sha "$REVIEWED_SHA" --sha 1111111111111111111111111111111111111111 2>&1)" || RC=$?
if [[ $RC -eq 1 && $_api_calls -eq 0 && "$OUT" == *"may be supplied only once"* ]]; then
  pass "repeated --sha rejected before API (ambiguous review binding)"
else
  fail "repeated --sha not rejected (rc=$RC calls=$_api_calls): $OUT"
fi
api_put() { _api_calls=$((_api_calls + 1)); _captured_data="$3"; _API_STATUS=200; _API_RESPONSE='{"state":"merged"}'; }
_invalid_cases=(
  "abc123"
  "${REVIEWED_SHA:0:39}"
  "${REVIEWED_SHA}zz"
  "SHA WITH SPACES${REVIEWED_SHA}"
  "'; DROP TABLE merges; --"
  '{"sha":"'"$REVIEWED_SHA"'"}'
)
for bad in "${_invalid_cases[@]}"; do
  _api_calls=0
  RC=0
  OUT="$(cmd_mr_merge oelite/helios/kortex 999 emma --sha "$bad" 2>&1)" || RC=$?
  if [[ $RC -eq 1 && $_api_calls -eq 0 && "$OUT" == *"--sha must be a full 40-character"* ]]; then
    pass "invalid --sha rejected before API: [${bad}]"
  else
    fail "invalid --sha accepted or reached API (rc=$RC calls=$_api_calls): [${bad}] :: $OUT"
  fi
done
_api_calls=0
RC=0
cmd_mr_merge oelite/helios/kortex 999 emma --sha '' >"$TMPROOT/merge-output" 2>&1 || RC=$?
OUT="$(<"$TMPROOT/merge-output")"
if [[ $RC -eq 1 && $_api_calls -eq 0 && "$OUT" == *"--sha must be a full 40-character hexadecimal SHA-1"* ]]; then
  pass "empty --sha rejected before API"
else
  fail "empty --sha not rejected (rc=$RC calls=$_api_calls, out=$OUT)"
fi

print "\nTEST 41 (#166): HTTP 409 SHA mismatch fails closed with no fallback"
_puts=0
api_put()  { _puts=$((_puts + 1)); _API_STATUS=409; _API_RESPONSE='{"message":"SHA does not match HEAD of source branch"}'; }
get_pat()  { print "testpat"; }
T41=$(mktemp)
RC=0
cmd_mr_merge oelite/uranus/origin-auth 1429 emma --sha "$REVIEWED_SHA" >"$T41" 2>&1 || RC=$?
OUT="$(<"$T41")"; rm -f "$T41"
if [[ $RC -eq 1 && $_puts -eq 1 ]]; then
  pass "mismatch exits 1 after exactly one PUT (no retry/fallback)"
else
  fail "mismatch handling let a fallback happen (rc=$RC puts=$_puts)"
fi
if [[ "$OUT" == *"does not match the MR source HEAD"* && "$OUT" == *"HTTP 409"* ]]; then
  pass "mismatch diagnostic names the server-side precondition explicitly"
else
  fail "mismatch diagnostic missing: $OUT"
fi
if [[ "$OUT" != *"[OK] MR"* ]]; then
  pass "mismatch never reports a successful merge"
else
  fail "mismatch reported success: $OUT"
fi

print "\nTEST 42 (#166): HTTP 400 required-sha rejection fails closed"
_puts=0
api_put() { _puts=$((_puts + 1)); _API_STATUS=400; _API_RESPONSE='{"message":"SHA must be provided when merging"}'; }
RC=0
T42=$(mktemp)
cmd_mr_merge oelite/uranus/origin-auth 1429 emma --sha "$REVIEWED_SHA" >"$T42" 2>&1 || RC=$?
OUT="$(<"$T42")"; rm -f "$T42"
if [[ $RC -eq 1 && $_puts -eq 1 && "$OUT" == *"server-side SHA requirement"* && "$OUT" != *"[OK] MR"* ]]; then
  pass "400 rejection fails closed (one PUT, explicit diagnostic, no success claim)"
else
  fail "400 handling wrong (rc=$RC puts=$_puts out=$OUT)"
fi

print "\nTEST 43 (#166): invalid options still rejected with --sha present"
RC=0
OUT="$(cmd_mr_merge oelite/helios/kortex 999 emma --bogus --sha "$REVIEWED_SHA" 2>&1)" || RC=$?
if [[ $RC -eq 1 && "$OUT" == *"Unknown option"* ]]; then
  pass "unknown flag rejected regardless of --sha"
else
  fail "unknown flag accepted: $OUT"
fi
RC=0
OUT="$(cmd_mr_merge oelite/helios/kortex 999 nosuchagent --sha "$REVIEWED_SHA" 2>&1)" || RC=$?
if [[ $RC -eq 1 && "$OUT" == *"Unknown agent"* ]]; then
  pass "unknown agent rejected regardless of --sha"
else
  fail "unknown agent accepted: $OUT"
fi
if ! print -r -- "$OUT" | grep -qE 'glpat-|PRIVATE-TOKEN|testpat'; then
  pass "--sha error surfaces contain no token material"
else
  fail "token leaked in --sha error output"
fi

unset -f api_get api_post api_put get_pat 2>/dev/null || true
unset OELITE_HUMAN 2>/dev/null || true

print ""
print "════════════════════════════════════"
print "Results: $PASS passed, $FAIL failed"
if [[ $FAIL -gt 0 ]]; then exit 1; fi
print "ALL TESTS PASSED"
