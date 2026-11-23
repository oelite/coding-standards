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

# Supply only synthetic credentials when the wrapper sources its environment.
security() {
  [[ "$1" == find-generic-password ]] || return 1
  print -r -- 'offline-wrapper-fixture'
}
export OELITE_VALIDATE_PATS=false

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

# Offline approvals-set fixtures (#164). Log to a file so independent GETs
# made in command substitutions are counted too.
approval_log="$TMPROOT/approval-calls"
approval_base='/projects/fixture%2Fproject'
approval_rules="$approval_base/approval_rules"
approval_settings="$approval_base/merge_request_approval_setting"
approval_marker='synthetic-sensitive-response'
fixture_gate() {
  print -r -- "[{\"id\":77,\"rule_type\":\"any_approver\",\"approvals_required\":$1,\"applies_to_all_protected_branches\":false,\"contains_hidden_groups\":false,\"users\":[],\"groups\":[],\"protected_branches\":[]}]"
}
get_pat() { print -r -- 'offline-fixture'; }
fixture_settings() {
  python3 -c '
import json, sys
keys = ("retain_approvals_on_push", "allow_author_approval",
        "allow_committer_approval", "allow_overrides_to_approver_list_per_merge_request")
snapshot = {key: {"value": False, "locked": False} for key in keys}
for key in sys.argv[1].split(","):
    if key:
        snapshot[key] = {"value": True, "locked": False}
print(json.dumps(snapshot))
' "$1"
}
fixture_reset() {
  : > "$approval_log"
  rules_before='[]'; rules_after=$(fixture_gate 2)
  settings_before=$(fixture_settings retain_approvals_on_push)
  settings_after=$(fixture_settings '')
  rules_http=200; settings_http=200; write_http=''; rule_headers=''; rule_headers_after=''
}
api_get() {
  print -r -- "GET $1" >> "$approval_log"
  local after=no
  grep -qE '^(POST|PUT) ' "$approval_log" && after=yes
  case "$1" in
    "$approval_rules?per_page=100&page=1")
      _API_STATUS=$rules_http; _API_HEADERS=$rule_headers
      if [[ "$after" == yes ]]; then
        _API_RESPONSE=$rules_after; _API_HEADERS=${rule_headers_after:-$rule_headers}
      else
        _API_RESPONSE=$rules_before
      fi ;;
    "$approval_settings")
      _API_STATUS=$settings_http
      if [[ "$after" == yes ]]; then _API_RESPONSE=$settings_after; else _API_RESPONSE=$settings_before; fi ;;
    *) return 1 ;;
  esac
  if [[ "$_API_STATUS" != 200 ]]; then _API_RESPONSE="$approval_marker"; fi
}
fixture_write() {
  local method="$1" ok_status="$2" endpoint="$3" payload="${4:-}"
  print -r -- "$method $endpoint $payload" >> "$approval_log"
  _API_STATUS=${write_http:-$ok_status}
  _API_RESPONSE="$approval_marker"
  print -u2 -r -- "$approval_marker"
  return 0
}
api_post() { fixture_write POST 201 "$1" "$3"; }
api_put() { fixture_write PUT 200 "$1" "$3"; }
run_approval_fixture() {
  RC=0
  OUT=$(cmd_approvals_set fixture/project ethan "$@" 2>&1) || RC=$?
  writes=$(grep -E '^(POST|PUT) ' "$approval_log" || true)
}
expect_approval_rejection() {
  if [[ $RC -ne 0 && "$OUT" == *"$2"* && "$OUT" != *'[OK]'* && "$OUT" != *"$approval_marker"* && -z "$writes" ]]; then
    pass "$1"
  else
    fail "$1 (rc=$RC, calls=$(<"$approval_log"), output=$OUT)"
  fi
}

print '\nTEST 33 (#164): verified single writes and no-op'
fixture_reset
run_approval_fixture 2
if [[ $RC -eq 0 && "$OUT" == *'independent read-back'* && "$OUT" != *"$approval_marker"* &&
      "$writes" == "POST $approval_rules "'{"name":"OElite required approvals","rule_type":"any_approver","approvals_required":2}' &&
      "$(<"$approval_log")" == "GET $approval_rules?per_page=100&page=1
GET $approval_settings
$writes
GET $approval_rules?per_page=100&page=1
GET $approval_settings" ]]; then
  pass 'creates and reads back a canonical rule'
else
  fail "rule creation (rc=$RC, output=$OUT, writes=$writes)"
fi
fixture_reset
rules_before=$(fixture_gate 2)
run_approval_fixture 2 --reset-approvals-on-push on
if [[ $RC -eq 0 && "$OUT" == *'independent read-back'* &&
      "$writes" == "PUT $approval_settings "'{"retain_approvals_on_push":false}' &&
      $(grep -c '^GET ' "$approval_log") == 4 ]]; then
  pass 'writes only one setting when count already matches, then verifies both'
else
  fail "settings write (rc=$RC, output=$OUT, writes=$writes)"
fi
fixture_reset
rules_before=$(fixture_gate 99); rules_after=$(fixture_gate 100)
rule_headers=$'Link: <https://fixture.invalid/rules?page=1>; rel="first", <https://fixture.invalid/rules?page=1>; rel="last"\r\nX-Page: 1\r\nX-Total-Pages: 1\r\n'
run_approval_fixture 100
[[ $RC -eq 0 && "$writes" == "PUT $approval_rules/77 "'{"approvals_required":100}' ]] &&
  pass 'accepts upper bound with a count-only update' || fail "upper bound (rc=$RC, output=$OUT, writes=$writes)"
fixture_reset
run_approval_fixture 0
[[ $RC -eq 0 && -z "$writes" && "$OUT" == *'no write needed'* ]] &&
  pass 'accepts zero as an already-confirmed count absent a rule' || fail "zero (rc=$RC, output=$OUT, writes=$writes)"

print '\nTEST 34 (#164): canonical decimal and option validation precede API calls'
for bad in '' '+2' '-1' ' 2' '2 ' '2.0' '1e2' '01' '101' '18446744073709551616' $'2\n'; do
  fixture_reset
  run_approval_fixture "$bad"
  expect_approval_rejection "rejects ${(qq)bad}" 'canonical decimal integer'
  [[ ! -s "$approval_log" ]] || fail 'invalid number reached the API'
done
fixture_reset
run_approval_fixture 2 --reset-approvals-on-push on --reset-approvals-on-push off
expect_approval_rejection 'duplicate flag rejected' 'Duplicate approvals-set option'

print '\nTEST 35 (#164): malformed, forbidden and ambiguous preflight fails before writes'
fixture_reset
rules_http=403
run_approval_fixture 2 --reset-approvals-on-push on
expect_approval_rejection 'rules entitlement failure' 'rules preflight: HTTP 403'
fixture_reset
rules_before=$(fixture_gate 2); settings_http=403
run_approval_fixture 2 --reset-approvals-on-push on
expect_approval_rejection 'settings entitlement failure' 'settings preflight: HTTP 403'
for bad in 'null' '{}' '[null]' '[{"id":77,"rule_type":"any_approver"}]' "$(fixture_gate '"2"')" "$(fixture_gate '2,"approvals_required":2')"; do
  fixture_reset
  rules_before="$bad"
  run_approval_fixture 0
  expect_approval_rejection 'malformed rule collection' 'malformed, scoped, or ambiguous'
done
fixture_reset
rules_before=$(fixture_gate 2)
rules_before=${rules_before/\"applies_to_all_protected_branches\":false/\"applies_to_all_protected_branches\":true}
run_approval_fixture 2
expect_approval_rejection 'scoped any-approver rule rejected' 'malformed, scoped, or ambiguous'
fixture_reset
one_rule=$(fixture_gate 2)
other_rule=${one_rule/77/78}
rules_before="${one_rule%\]},${other_rule#\[}"
run_approval_fixture 2
expect_approval_rejection 'multiple any-approver rules rejected' 'malformed, scoped, or ambiguous'
fixture_reset
rule_headers=$'X-Next-Page: 2\r\n'
run_approval_fixture 2
expect_approval_rejection 'incomplete rules page' 'paginated or ambiguous'
for bad in 'not-json' '{}' '{"retain_approvals_on_push":{"value":"false","locked":false}}' '{"retain_approvals_on_push":{"value":false}}'; do
  fixture_reset
  settings_before="$bad"
  run_approval_fixture 0 --reset-approvals-on-push on
  expect_approval_rejection 'malformed settings preflight' 'malformed, scoped, or ambiguous'
done

print '\nTEST 36 (#164): reject non-atomic and weakening operations'
fixture_reset
run_approval_fixture 2 --reset-approvals-on-push on
expect_approval_rejection 'count plus settings changes never write' 'cannot apply multiple changes atomically'
fixture_reset
settings_before=$(fixture_settings retain_approvals_on_push,allow_author_approval)
run_approval_fixture 0 --reset-approvals-on-push on --merge-request-author-approval off
expect_approval_rejection 'multiple settings changes never write' 'cannot apply multiple changes atomically'
fixture_reset
rules_before=$(fixture_gate 2)
run_approval_fixture 1
expect_approval_rejection 'existing count cannot decrease' 'refuses to reduce'
fixture_reset
settings_before=$(fixture_settings '')
run_approval_fixture 0 --reset-approvals-on-push off
expect_approval_rejection 'existing settings cannot weaken' 'refuses to weaken'
fixture_reset
settings_before=$(python3 -c '
import json
snap = json.loads(__import__("sys").argv[1])
snap["allow_author_approval"] = {"value": False, "locked": True}
print(json.dumps(snap))' "$(fixture_settings allow_author_approval)")
run_approval_fixture 0 --merge-request-author-approval on
expect_approval_rejection 'locked setting cannot change' 'locked setting'

print '\nTEST 37 (#164): unverified writes never claim success or echo responses'
for scenario in mismatch malformed forbidden setting-mismatch settings-schema pagination; do
  fixture_reset
  args=(2)
  case "$scenario" in
    mismatch) rules_after=$(fixture_gate 0) ;;
    malformed) rules_after=$(fixture_gate '"2"') ;;
    forbidden) write_http=403 ;;
    settings-schema) settings_after='{"retain_approvals_on_push":{"value":"false","locked":false}}' ;;
    setting-mismatch)
      args=(0 --reset-approvals-on-push on)
      rules_after='[]'; settings_after="$settings_before" ;;
    pagination) rule_headers_after=$'X-Total: 2\r\nX-Per-Page: 100\r\n' ;;
  esac
  run_approval_fixture "${args[@]}"
  if [[ $RC -ne 0 && "$OUT" == *'A single write was attempted'* && "$OUT" != *'[OK]'* &&
        "$OUT" != *"$approval_marker"* && $(grep -cE '^(POST|PUT) ' "$approval_log") == 1 ]]; then
    pass "$scenario remains unverified with one write attempt and redacted diagnostics"
  else
    fail "$scenario (rc=$RC, output=$OUT, writes=$writes)"
  fi
done

print '\nTEST 38 (#164): pagination metadata must agree with the rule list'
fixture_reset
rules_before=$(fixture_gate 2)
rule_headers=$'X-Total: 1\r\nX-Per-Page: 100\r\nX-Total-Pages: 1\r\nX-Page: 1\r\n'
run_approval_fixture 2
[[ $RC -eq 0 && -z "$writes" && "$OUT" == *'no write needed'* ]] &&
  pass 'consistent single-page metadata is accepted' || fail "consistent metadata (rc=$RC, output=$OUT)"
for headers in $'X-Total: 2\r\n' $'X-Per-Page: 1\r\n' $'X-Per-Page: 0\r\n' $'X-Total-Pages: 2\r\n' $'X-Page: 2\r\n'; do
  fixture_reset
  rules_before=$(fixture_gate 2)
  rule_headers="$headers"
  run_approval_fixture 0
  expect_approval_rejection "contradictory metadata ${(qq)headers}" 'paginated or ambiguous'
done
fixture_reset
rule_headers=$'X-Total: 1\r\nX-Per-Page: 100\r\nX-Next-Page: \r\nX-Prev-Page: \r\n'
run_approval_fixture 2
expect_approval_rejection 'empty page cannot imply an absent rule when X-Total is nonzero' 'paginated or ambiguous'
fixture_reset
rules_before='[{"id":1,"rule_type":"regular","approvals_required":1},{"id":2,"rule_type":"regular","approvals_required":1}]'
rule_headers=$'X-Total: 2\r\nX-Per-Page: 1\r\n'
run_approval_fixture 2
expect_approval_rejection 'rule list cannot exceed the advertised page size' 'paginated or ambiguous'
fixture_reset
rules_before=$(python3 -c '
import json
print(json.dumps([{"id": i + 1, "rule_type": "regular", "approvals_required": 1,
  "applies_to_all_protected_branches": False, "contains_hidden_groups": False,
  "users": [], "groups": [], "protected_branches": []} for i in range(100)]))')
run_approval_fixture 0
expect_approval_rejection 'full page without a total is not completeness evidence' 'paginated or ambiguous'

print '\nTEST 38b (#164): Link metadata must describe a canonical single page'
link_first_last='Link: <https://fixture.invalid/rules?page=1&per_page=100>; rel="first", <https://fixture.invalid/rules?page=1&per_page=100>; rel="last"'
fixture_reset
rule_headers="$link_first_last"$'\r\nX-Per-Page: 100\r\n'
run_approval_fixture 2
[[ $RC -eq 0 && $(grep -c '^POST ' "$approval_log") == 1 && "$OUT" == *'independent read-back'* ]] &&
  pass 'canonical first/last is accepted in preflight and read-back' ||
  fail "valid Link metadata (rc=$RC, output=$OUT)"
for link in \
  "${link_first_last%last\"}Last\"" \
  'Link: <https://fixture.invalid/rules?page=1&page=1>; rel="first", <https://fixture.invalid/rules?page=1>; rel="last"' \
  'Link: <https://fixture.invalid/rules?page=1&per_page=100&page=1>; rel="first", <https://fixture.invalid/rules?page=1>; rel="last"' \
  'Link: <https://fixture.invalid/rules?page=1&per_page=100&page=2>; rel="first", <https://fixture.invalid/rules?page=1>; rel="last"' \
  'Link: <https://fixture.invalid/rules?page=2&per_page=100>; rel="first", <https://fixture.invalid/rules?page=1>; rel="last"' \
  'Link: <https://fixture.invalid/rules?page=1&page=2>; rel="first", <https://fixture.invalid/rules?page=1>; rel="last"' \
  'Link: <https://fixture.invalid/rules?page=1>; rel="First", <https://fixture.invalid/rules?page=1>; rel="last"' \
  'Link: <https://fixture.invalid/rules?page=1>; rel="first", malformed' \
  'Link: <https://fixture.invalid/rules?page=1&%70age=1>; rel="first", <https://fixture.invalid/rules?page=1>; rel="last"' \
  "$link_first_last"$'\r\n\t, <https://fixture.invalid/rules?page=2>; rel="Prev"' \
  'Link: <https://fixture.invalid/rules?page=1>; rel="first", <https://fixture.invalid/rules?page=1>; rel="first"' \
  'Link: <https://fixture.invalid/rules?page=1>; rel="first", <https://fixture.invalid/rules?page=1>; rel="last", <https://fixture.invalid/rules?page=2>; rel="Next"' \
  "$link_first_last"', <https://fixture.invalid/rules?page=1>; rel="PrEv"' \
  "$link_first_last"$'\r\n'"$link_first_last" \
  'Link: <https://fixture.invalid/rules?page=1&per_page=50>; rel="first", <https://fixture.invalid/rules?page=1>; rel="last"' \
  'Link: <https://fixture.invalid/rules?page=1>; rel="self"' \
  'Link: <https://fixture.invalid/rules?page=1>; rel="first"; foo="bar"' \
  'Link: <https://fixture.invalid/rules?cursor=abc>; rel="first", <https://fixture.invalid/rules?page=1>; rel="last"'; do
  fixture_reset
  headers="$link"$'\r\nX-Per-Page: 100\r\n'
  rule_headers="$headers"
  run_approval_fixture 2
  expect_approval_rejection 'ambiguous Link blocks rule creation' 'rules preflight: paginated or ambiguous'

  fixture_reset
  rule_headers_after="$headers"
  run_approval_fixture 2
  if [[ $RC -ne 0 && $(grep -c '^POST ' "$approval_log") == 1 &&
        "$OUT" == *'rules read-back: paginated or ambiguous'* &&
        "$OUT" == *'A single write was attempted'* && "$OUT" != *'[OK]'* ]]; then
    pass 'ambiguous Link leaves the synthetic write unverified'
  else
    fail "Link read-back did not fail closed (rc=$RC, output=$OUT)"
  fi
done

print '\nTEST 39 (#164): count-only requests also require the settings surface'
fixture_reset
rules_before='[]'
settings_http=403
run_approval_fixture 2
expect_approval_rejection 'count-only creation blocked when settings unavailable' 'settings preflight: HTTP 403'
fixture_reset
settings_before='{}'
run_approval_fixture 2
expect_approval_rejection 'count-only creation blocked on malformed settings' 'malformed, scoped, or ambiguous'

print '\nTEST 40 (#164): CLI validates before credentials, suppresses tracing and rejects failed transfers'
shim_dir="$TMPROOT/shims"
mkdir -p "$shim_dir"
loader_marker="$TMPROOT/loader-called"
transport_marker="$TMPROOT/transport-called"
synthetic_secret='synthetic-credential-value'
cat > "$shim_dir/security" <<SHIM
#!/bin/zsh
print -r -- called >> "$loader_marker"
print -r -- '$synthetic_secret'
SHIM
cat > "$shim_dir/curl" <<'SHIM'
#!/bin/zsh
set -eu
method=GET body=/dev/null headers=/dev/null url=''
while (( $# > 0 )); do
  case "$1" in
    --request) method="$2"; shift 2 ;;
    -o) body="$2"; shift 2 ;;
    -D) headers="$2"; shift 2 ;;
    --header|-w|--data-binary) shift 2 ;;
    -s) shift ;;
    https://*) url="$1"; shift ;;
    *) exit 90 ;;
  esac
done
case "$url" in
  */user) print -r -- identity >> "$TRANSPORT_MARKER"; print -rn -- 200 ;;
  */approval_rules\?*)
    print -r -- "$method rules" >> "$TRANSPORT_MARKER"
    if grep -qx 'POST rules' "$TRANSPORT_MARKER"; then
      print -r -- "$RULE_RESPONSE" > "$body"
    else
      print -r -- '[]' > "$body"
    fi
    print -r -- 'HTTP/2 200' > "$headers"
    print -rn -- 200
    if [[ "$TRANSFER_PHASE" == preflight ]] || grep -qx 'POST rules' "$TRANSPORT_MARKER"; then
      exit 56
    fi ;;
  */merge_request_approval_setting)
    print -r -- "$method settings" >> "$TRANSPORT_MARKER"
    print -r -- "$SETTINGS_RESPONSE" > "$body"
    print -rn -- 200 ;;
  */approval_rules)
    [[ "$method" == POST ]] || exit 91
    print -r -- 'POST rules' >> "$TRANSPORT_MARKER"
    print -rn -- 201 ;;
  *) exit 92 ;;
esac
SHIM
chmod +x "$shim_dir/security" "$shim_dir/curl"
run_cli_fixture() {
  local phase="$1"
  shift
  rm -f "$loader_marker" "$transport_marker"
  RC=0
  CLI_OUT=$(env -i PATH="$shim_dir:$PATH" HOME="$TMPROOT" ZDOTDIR="$TMPROOT" TMPDIR="$TMPROOT" \
    OELITE_VALIDATE_PATS=true OELITE_PAT_CACHE_TTL=0 TRANSPORT_MARKER="$transport_marker" \
    RULE_RESPONSE="$(fixture_gate 2)" SETTINGS_RESPONSE="$(fixture_settings '')" TRANSFER_PHASE="$phase" \
    zsh -fx "$WRAPPER" approvals-set "$@" 2>&1) || RC=$?
}
run_cli_fixture preflight fixture/project ethan 02
if [[ $RC -ne 0 && ! -e "$loader_marker" && ! -e "$transport_marker" &&
      "$CLI_OUT" == *'canonical decimal integer'* ]]; then
  pass 'invalid count rejected at CLI entry without credential loading or network I/O'
else
  fail 'invalid count reached CLI bootstrap or lacked the validation diagnostic'
fi
run_cli_fixture preflight fixture/project ethan 2 --reset-approvals-on-push
if [[ $RC -ne 0 && ! -e "$loader_marker" && ! -e "$transport_marker" && "$CLI_OUT" == *"requires 'on' or 'off'"* ]]; then
  pass 'invalid flag value rejected before CLI bootstrap'
else
  fail 'invalid flag reached CLI bootstrap or lacked the validation diagnostic'
fi
run_cli_fixture preflight fixture/project ethan 2
if [[ $RC -ne 0 && -s "$loader_marker" && -f "$transport_marker" ]] &&
   grep -qx identity "$transport_marker" && grep -qx 'GET rules' "$transport_marker" &&
   ! grep -qE '^(POST|PUT) ' "$transport_marker" &&
   [[ "$CLI_OUT" == *'rules preflight: no usable HTTP response'* &&
      "$CLI_OUT" != *"$synthetic_secret"* && "$CLI_OUT" != *'PRIVATE-TOKEN'* ]]; then
  pass 'traced credential bootstrap is redacted; HTTP 200 plus failed transfer cannot authorize a write'
else
  fail 'CLI trace or failed preflight did not meet the offline expectations (output suppressed)'
fi
run_cli_fixture readback fixture/project ethan 2
if [[ $RC -ne 0 && -f "$transport_marker" ]] &&
   [[ $(grep -c '^POST rules$' "$transport_marker") == 1 &&
      "$CLI_OUT" == *'rules read-back: no usable HTTP response'* &&
      "$CLI_OUT" == *'A single write was attempted'* && "$CLI_OUT" != *'[OK] Requested'* &&
      "$CLI_OUT" != *"$synthetic_secret"* && "$CLI_OUT" != *'PRIVATE-TOKEN'* ]]; then
  pass 'failed transfer with valid-looking HTTP 200 read-back remains unverified'
else
  fail 'CLI failed read-back did not meet the offline expectations (output suppressed)'
fi

unset -f api_get api_post api_put

print ""
print "════════════════════════════════════"
print "Results: $PASS passed, $FAIL failed"
if [[ $FAIL -gt 0 ]]; then exit 1; fi
print "ALL TESTS PASSED"
