#!/usr/bin/env zsh
# Regression tests for scripts/oelite-gitlab.sh wrapper bugs #48 and #49.
#
# Covers:
#   #49 — worktree-cleanup SIGPIPE (exit 141) when an agent has >1 matching
#         worktree, caused by `$(... | head -1)` under `set -o pipefail`.
#         Also guards: an open-MR worktree must never be removed.
#   #162 — cleanup scope: an agent-only selector matching multiple worktrees
#         is refused (exact worktree ID required; --all is the only bulk
#         mode); targeted invocations that remove nothing fail closed.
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
# #254: keep the durable identity audit inside the throwaway fixture.
export OELITE_IDENTITY_AUDIT="$TMPROOT/identity-audit.log"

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

# #289/#278: offline attribution capture must be deterministic — the invoking
# session id is environment-dependent, so the harness clears the session chain
# once (individual tests set exactly the variable they exercise).
unset OPENCODE_SESSION_ID CLAUDE_CODE_SESSION_ID CLAUDE_SESSION_ID OELITE_SESSION_ID 2>/dev/null || true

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
print "\nTEST 1 (#162/#49): agent-only cleanup with multiple matching worktrees is refused"
# TRAP-1 fixture: a stale orphan path inside a multi-record worktree list.
git -C "$TMPROOT" worktree add -q -b feature/wt-orphan "$TMPROOT/.worktrees/daniel-70"
rm -rf -- "$TMPROOT/.worktrees/daniel-70"
mkdir -p "$TMPROOT/.worktrees/daniel-70"
print -r -- '/.worktrees/' > "$TMPROOT/.gitignore"
STUB_MR_STATE="opened"
RC=0
OUT="$(cd "$TMPROOT" && cmd_worktree_cleanup daniel 2>&1)" || RC=$?
if [[ $RC -ne 0 ]]; then
  pass "ambiguous agent-only cleanup refused with non-zero status (same >1-match shape as the #49 SIGPIPE fixture)"
else
  fail "expected refusal (non-zero), got 0"
fi
print "$OUT" | grep -q "Refusing ambiguous agent-only cleanup: 'daniel' matches" \
  && pass "refusal names the ambiguous selector and match count" \
  || fail "refusal diagnostic missing"
print "$OUT" | grep -q "worktree-cleanup <worktree-id>" \
  && pass "refusal prints the exact accepted per-worktree-ID form" \
  || fail "accepted form not printed"
print "$OUT" | grep -q "daniel-70" \
  && pass "refusal lists the matching worktree IDs" \
  || fail "matching IDs not listed"
assert_dir_exists "$TMPROOT/.worktrees/daniel-35" "worktree daniel-35 not swept on refusal"
assert_dir_exists "$TMPROOT/.worktrees/daniel-43" "worktree daniel-43 not swept on refusal"
assert_dir_exists "$TMPROOT/.worktrees/sophia-37" "other agent's worktree untouched on refusal"

print "\nTEST 1b (#162/#49): exact-ID invocations keep multi-record processing alive"
STUB_MR_STATE="opened"
RC=0
OUT="$(cd "$TMPROOT" && cmd_worktree_cleanup daniel-70 2>&1)" || RC=$?
if [[ $RC -eq 0 ]]; then
  pass "exact-ID invocation over a multi-record inventory exits 0 under pipefail"
else
  fail "expected exit 0 for exact-ID orphan report (got $RC)"
fi
print "$OUT" | grep -q "daniel-70; registered metadata pruned" \
  && pass "orphan record is reported" \
  || fail "orphan record not reported"
RC=0
OUT="$(cd "$TMPROOT" && cmd_worktree_cleanup daniel-35 2>&1)" || RC=$?
print "$OUT" | grep -q "MR=opened; open" \
  && pass "open-MR targeted worktree skipped with visible guard message" \
  || fail "open-MR guard message missing"
if [[ $RC -ne 0 ]]; then
  pass "targeted cleanup that removed nothing fails closed (open MR)"
else
  fail "expected fail-closed non-zero for targeted open-MR skip"
fi
assert_dir_exists "$TMPROOT/.worktrees/daniel-35" "worktree daniel-35 preserved"

print "\nTEST 2 (#49/#162): exact-ID cleanup removes each merged-MR worktree; siblings preserved"
STUB_MR_STATE="merged"
(cd "$TMPROOT" && cmd_worktree_cleanup daniel-35) >/dev/null
(cd "$TMPROOT" && cmd_worktree_cleanup daniel-43) >/dev/null
assert_dir_gone "$TMPROOT/.worktrees/daniel-35" "worktree daniel-35 removed (MR=merged)"
assert_dir_gone "$TMPROOT/.worktrees/daniel-43" "worktree daniel-43 removed (MR=merged)"
assert_dir_exists "$TMPROOT/.worktrees/sophia-37" "other agent's worktree untouched"
assert_dir_exists "$TMPROOT/.worktrees/daniel-70" "orphan-record directory untouched by targeted cleanups"

print "\nTEST 2b (#162): bulk --all remains the only explicit sweep mode"
STUB_MR_STATE="merged"
RC=0
OUT="$(cd "$TMPROOT" && cmd_worktree_cleanup --all 2>&1)" || RC=$?
if [[ $RC -eq 0 ]]; then
  pass "bulk sweep exits 0"
else
  fail "expected exit 0 for --all sweep (got $RC)"
fi
assert_dir_gone "$TMPROOT/.worktrees/sophia-37" "bulk sweep removes eligible clean checkout"

print "\nTEST 3 (#166): closed MR allows checkout-only hygiene, not branch deletion"
git -C "$TMPROOT" worktree add -q -b feature/wt-daniel-50 "$TMPROOT/.worktrees/daniel-50"
STUB_MR_STATE=closed
if (cd "$TMPROOT" && cmd_worktree_cleanup daniel-50 --delete-branch) >/dev/null 2>&1; then
  fail 'unbound deletion unexpectedly accepted'
else
  pass 'unbound deletion refused'
fi
assert_dir_exists "$TMPROOT/.worktrees/daniel-50" 'unbound deletion preserves worktree'
(cd "$TMPROOT" && cmd_worktree_cleanup daniel-50) >/dev/null
assert_dir_gone "$TMPROOT/.worktrees/daniel-50" 'closed MR checkout removed without deletion'
assert_branch_exists feature/wt-daniel-50 'closed MR branch retained'

print "\nTEST 4 (#49): no matching worktrees exits cleanly"
STUB_MR_STATE="not_found"
OUT="$(cd "$TMPROOT" && cmd_worktree_cleanup ethan 2>&1)"
RC=$?
if [[ $RC -eq 0 && "$OUT" == *"No worktree found for ethan"* ]]; then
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
source "$WRAPPER" help >/dev/null
api_get() { _API_STATUS=500; _API_RESPONSE='{}'; }
get_pat() { print testpat; }
if get_mr_state_for_branch oelite/test/project feature/test >/dev/null 2>&1; then
  fail 'state lookup swallowed API failure'
else
  pass 'state lookup refuses API failure'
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
for fn in cmd_worktree_cleanup cmd_worktree_remove cleanup_reviewed_local_branch; do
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
# #259: mr-create refuses a second OPEN MR that references the same issue,
# unless --allow-parallel-mr "<reason>" is given (recorded in the description).
print "\nTEST 15b (#259): mr-create duplicate-issue preflight + --allow-parallel-mr"
MR259_POST_DATA="$TMPROOT/mr259-post-data.txt"; : > "$MR259_POST_DATA"
api_get() {
  _API_HEADERS=""
  case "${1:-}" in
    *merge_requests*state=opened*)
      _API_STATUS=200; _API_RESPONSE="$MR259_OPEN_MRS" ;;
    *)
      _API_STATUS=404; _API_RESPONSE='{}' ;;
  esac
}
api_post() { _API_STATUS=201; _API_RESPONSE='{"iid":999,"web_url":"https://code.phanes.ltd/oelite/x/-/merge_requests/999"}'; print -r -- "$3" > "$MR259_POST_DATA"; }

# A) conflict, no override → refuse, no POST
MR259_OPEN_MRS='[{"iid":7,"title":"existing #259 work","description":"Refs #259"}]'
: > "$MR259_POST_DATA"
RC=0
OUT="$(cmd_mr_create oelite/x ethan feature/a develop "title #259" "desc" 2>&1)" || RC=$?
if [[ ${RC:-0} -ne 0 && "$OUT" == *'OPEN MR already references the same issue'* && "$OUT" == *'!7(#259)'* && ! -s "$MR259_POST_DATA" ]]; then
  pass "conflict without override refuses and never POSTs"
else
  fail "conflict-without-override wrong (rc=$RC): $OUT"
fi

# B) conflict + override → POST, description records the parallel marker
: > "$MR259_POST_DATA"
RC=0
OUT="$(cmd_mr_create oelite/x ethan feature/a develop "title #259" "desc" --allow-parallel-mr "split delivery" 2>&1)" || RC=$?
if [[ ${RC:-0} -eq 0 && -s "$MR259_POST_DATA" && "$(cat "$MR259_POST_DATA")" == *'[parallel-mr #259]'* && "$(cat "$MR259_POST_DATA")" == *'split delivery'* ]]; then
  pass "override permits the MR and records the reason"
else
  fail "override path wrong (rc=$RC): $OUT"
fi

# C) no conflict → created normally
MR259_OPEN_MRS='[{"iid":8,"title":"unrelated","description":"Refs #200"}]'
: > "$MR259_POST_DATA"
RC=0
OUT="$(cmd_mr_create oelite/x ethan feature/a develop "title #259" "desc" 2>&1)" || RC=$?
if [[ ${RC:-0} -eq 0 && -s "$MR259_POST_DATA" && "$OUT" == *'IID:    !999'* ]]; then
  pass "no conflict creates the MR"
else
  fail "no-conflict path wrong (rc=$RC): $OUT"
fi

# D) preflight read failure → fail closed, no POST
api_get() { _API_HEADERS=""; _API_STATUS=500; _API_RESPONSE='{}'; }
: > "$MR259_POST_DATA"
RC=0
OUT="$(cmd_mr_create oelite/x ethan feature/a develop "title #259" "desc" 2>&1)" || RC=$?
if [[ ${RC:-0} -ne 0 && "$OUT" == *'failed to read open MRs'* && ! -s "$MR259_POST_DATA" ]]; then
  pass "preflight read failure fails closed (no POST)"
else
  fail "preflight-failure path wrong (rc=$RC): $OUT"
fi

unset -f api_get api_post 2>/dev/null || true
api_get() { _API_STATUS=500; _API_RESPONSE='{}'; }

# ────────────────────────────────────────────────────────────────────
# #263: tool-chain freshness report (TOOLCHAIN line) — best-effort, non-fatal.
print "\nTEST 16 (#263): tool-chain staleness visibility"
TC_FIX="$TMPROOT/toolchain-fix"
git -c init.defaultBranch=develop init -q "$TC_FIX"
git -C "$TC_FIX" config user.email t@t.test
git -C "$TC_FIX" config user.name t
print a > "$TC_FIX/f"; git -C "$TC_FIX" add f; git -C "$TC_FIX" commit -qm c1
git -C "$TC_FIX" update-ref refs/remotes/origin/develop HEAD

# current: zero behind
OUT="$(cd "$TC_FIX" && toolchain_report 2>&1)"
if [[ "$OUT" == "TOOLCHAIN: "*"(current)" ]]; then
  pass 'TOOLCHAIN reports (current) when HEAD == origin/develop'
else
  fail "current-detection wrong: $OUT"
fi

# behind: origin/develop two commits ahead of local HEAD -> loud advisory, still rc 0
git -C "$TC_FIX" commit -q --allow-empty -m a2
git -C "$TC_FIX" commit -q --allow-empty -m a3
git -C "$TC_FIX" update-ref refs/remotes/origin/develop HEAD
git -C "$TC_FIX" reset -q --hard HEAD~2
RC=0; OUT="$(cd "$TC_FIX" && toolchain_report 2>&1)" || RC=$?
if [[ ${RC:-0} -eq 0 && "$OUT" == *"2 behind origin/develop"* && "$OUT" == *"[WARN] #263"* ]]; then
  pass 'TOOLCHAIN warns loudly when behind and never fails the command'
else
  fail "behind-detection wrong (rc=$RC): $OUT"
fi

# unverifiable: origin/develop ref absent -> "could not verify", rc 0
git -C "$TC_FIX" update-ref -d refs/remotes/origin/develop
RC=0; OUT="$(cd "$TC_FIX" && toolchain_report 2>&1)" || RC=$?
if [[ ${RC:-0} -eq 0 && "$OUT" == *"could not verify"* ]]; then
  pass 'TOOLCHAIN reports could-not-verify (never silent) when the ref is absent'
else
  fail "unverifiable-detection wrong (rc=$RC): $OUT"
fi

# dispatch wiring: a real (non-help) command prints the line; help suppresses it
RC=0; OUT="$("$WRAPPER" __toolchain_probe__ 2>&1)" || RC=$?
if [[ "$OUT" == *"TOOLCHAIN:"* && "$OUT" == *"Unknown command"* ]]; then
  pass 'dispatch prints the TOOLCHAIN line for a real command before dispatch'
else
  fail "dispatch TOOLCHAIN wiring wrong (rc=$RC): $OUT"
fi
OUT="$("$WRAPPER" help 2>&1)"
if [[ "$OUT" != *"TOOLCHAIN:"* ]]; then
  pass 'help suppresses the TOOLCHAIN line'
else
  fail "help should not print TOOLCHAIN: $OUT"
fi

print "\nTEST 17 (#301): sourcing works when FUNCTION_ARGZERO is unset"
# Some CI runner images unset FUNCTION_ARGZERO globally. $0 is then NOT the
# sourced file path, so `SCRIPT_DIR="${0:A:h}"` resolved wrongly, the env
# loader was not found and the sourced wrapper exited 1 before printing help.
# SCRIPT_DIR now derives from ${(%):-%x}, which is option-independent.
RC=0; OUT="$(zsh -c "setopt no_function_argzero; source '$WRAPPER'; help" 2>&1)" || RC=$?
if [[ $RC -eq 0 && "$OUT" == *"ci-variable-set <project-path>"* && "$OUT" != *"Failed to source"* ]]; then
  pass 'help prints in full when the wrapper is sourced with FUNCTION_ARGZERO unset'
else
  fail "sourcing under no_function_argzero produced no help (rc=$RC, bytes=${#OUT})"
fi
RC=0; OUT="$(zsh -c "source '$WRAPPER'; help" 2>&1)" || RC=$?
if [[ $RC -eq 0 && "$OUT" == *"ci-variable-delete <project-path>"* ]]; then
  pass 'help still prints in full when FUNCTION_ARGZERO is set (unchanged behaviour)'
else
  fail "normal sourced help regressed (rc=$RC, bytes=${#OUT})"
fi
RC=0; OUT="$("$WRAPPER" help 2>&1)" || RC=$?
if [[ $RC -eq 0 && "$OUT" == *"USAGE:"* && "$OUT" != *"Failed to source"* ]]; then
  pass 'executed help is unchanged by the SCRIPT_DIR resolution fix'
else
  fail "executed help regressed (rc=$RC)"
fi

# ────────────────────────────────────────────────────────────────────
# #114 method, endpoint, and error assertions run with the #166 fixture below.

print "\nTEST 20 (#131): upstream verification refuses protected tracking"
git -C "$TMPROOT" worktree add -q -b feature/upstream-unsafe "$TMPROOT/.worktrees/unsafe-1809"
git -C "$TMPROOT" config branch.feature/upstream-unsafe.remote origin
git -C "$TMPROOT" config branch.feature/upstream-unsafe.merge refs/heads/develop
RC=0; OUT="$(verify_worktree_upstream "$TMPROOT/.worktrees/unsafe-1809" feature/upstream-unsafe 2>&1)" || RC=$?
if [[ $RC -eq 1 && "$OUT" == *'expected exactly one origin/feature/upstream-unsafe tracking pair'* &&
      "$(git -C "$TMPROOT" config --get branch.feature/upstream-unsafe.merge || true)" == refs/heads/develop ]]; then
  pass "protected upstream is refused and preserved for maintainer reconciliation"
else
  fail "protected upstream not refused/preserved (rc=$RC, out=$OUT, merge=$(git -C "$TMPROOT" config --get branch.feature/upstream-unsafe.merge || true))"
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
safe_wt="$TMPROOT/.worktrees/safe-1809"
install_worktree_hooks "$safe_wt" >/dev/null
RC=0; OUT=$(GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=push.default GIT_CONFIG_VALUE_0=simple cmd_push_check "$safe_wt" 2>&1) || RC=$?
[[ $RC == 1 && "$OUT" == *'effective push.default=nothing'* ]] &&
  pass 'effective non-nothing push mode is refused' || fail "push mode: $OUT"
git -C "$TMPROOT" config push.default nothing
if cmd_push_check "$safe_wt" >/dev/null 2>&1; then
  pass "same-branch origin upstream passes push verification"
else
  fail "same-branch origin upstream was rejected"
fi

unset -f api_put api_post get_pat 2>/dev/null || true
unset OELITE_HUMAN 2>/dev/null || true

# ────────────────────────────────────────────────────────────────────
print '\nTEST 41 (#131): nontracking branches and effective hook installation'
fixture="$TMPROOT/push-safety"
repo="$fixture/checkout"
mkdir -p "$fixture"
git init -q -b develop "$fixture/origin"
git -C "$fixture/origin" -c user.name=Fixture -c user.email=fixture@example.invalid commit -qm base --allow-empty
git clone -q --local "$fixture/origin" "$repo"
git -C "$repo" config branch.autoSetupMerge always
hooks="$repo/.git/hooks"
mkdir -p "$hooks"
printf '#!/bin/sh\nexit 0\n' > "$hooks/post-checkout"
branch_name=feature/131-test
wt="$repo/.worktrees/ethan-131"
create_fixture() { (cd "$repo" && cmd_worktree_create ethan "$1" --issue "$2"); }

printf '#!/bin/sh\nexit 0\n' > "$hooks/pre-push"
RC=0; OUT=$(create_fixture "$branch_name" 131 2>&1) || RC=$?
if [[ $RC == 1 && "$OUT" == *'Refusing to replace or modify existing pre-push'* && ! -e "$wt" &&
      "$(<"$hooks/pre-push")" == $'#!/bin/sh\nexit 0' && ! -e "$hooks/pre-commit" ]]; then
  pass 'conflict preserves the existing hook and prevents creation'
else
  fail "worktree hook conflict: rc=$RC, output=$OUT"
fi
rm -- "$hooks/pre-push"
git -C "$repo" config core.hooksPath "$fixture/custom"
RC=0; OUT=$(create_fixture "$branch_name" 131 2>&1) || RC=$?
[[ $RC == 1 && "$OUT" == *'reconcile core.hooksPath'* && ! -e "$wt" && ! -e "$fixture/custom" ]] &&
  pass 'custom hooksPath is left alone' || fail 'custom hooksPath was not refused'
git -C "$repo" config --unset core.hooksPath
for protected in develop uat main master; do
  RC=0; OUT=$(create_fixture "$protected" 131 2>&1) || RC=$?
  [[ $RC == 1 && "$OUT" == *'non-protected branch name'* && ! -e "$wt" ]] &&
    pass "worktree-create refuses $protected" || fail "worktree-create accepted $protected"
done
git -C "$repo" config remote.origin.push 'HEAD:refs/heads/develop'
RC=0; OUT=$(create_fixture "$branch_name" 131 2>&1) || RC=$?
[[ $RC == 1 && "$OUT" == *'remote push overrides'* && ! -e "$wt" ]] &&
  pass 'unsafe remote push override prevents creation' || fail 'unsafe push override accepted'
git -C "$repo" config --unset remote.origin.push

git -C "$repo" config "url.$fixture/alternate-origin.insteadOf" "$fixture/origin"
RC=0; OUT=$(create_fixture "$branch_name" 131 2>&1) || RC=$?
[[ $RC == 1 && "$OUT" == *'remote push overrides'* && ! -e "$wt" ]] &&
  pass 'insteadOf URL rewrite is refused as a push override' || fail 'insteadOf rewrite accepted'
git -C "$repo" config --unset "url.$fixture/alternate-origin.insteadOf"

# Inject a competing destination at the second publish, after both files have
# been staged and the first hard link has succeeded. Use a real link failure.
create_with_second_hook_collision() (
  python3() {
    if [[ "${4:-}" == "$hooks/pre-push" && -x "$hooks/pre-commit" && -x "$3" ]]; then
      printf '%s\n' 'concurrent pre-push' > "$hooks/pre-push" || return 1
    fi
    command python3 "$@"
  }
  create_fixture "$1" "$2"
)
rollback_wt="$repo/.worktrees/ethan-132"
RC=0; OUT=$(create_with_second_hook_collision feature/132-hook-rollback 132 2>&1) || RC=$?
stage_leftovers=("$hooks"/.oelite-hooks.*(N))
if [[ $RC == 1 && "$OUT" == *'Could not safely install pre-push'* &&
      "$OUT" == *'[INCOMPLETE]'*"$rollback_wt"* && "$OUT" != *'[OK] Worktree created'* &&
      -f "$rollback_wt/.git" && ! -e "$rollback_wt/.oe-scope" && ! -e "$hooks/pre-commit" &&
      "$(<"$hooks/pre-push")" == 'concurrent pre-push' &&
      "$(<"$hooks/post-checkout")" == $'#!/bin/sh\nexit 0' && ${#stage_leftovers} == 0 ]]; then
  pass 'second-hook publish failure rolls back only the first new hook and reports incomplete setup'
else
  fail "second-hook rollback: rc=$RC, output=$OUT"
fi
rm -f -- "$hooks/pre-push"

# #175: a stale but MANAGED pre-push hook (recognized by its canonical header)
# is refreshed in place by the installer instead of blocking creation; existing
# worktrees share this repo-level hook and receive the update immediately.
{
  sed -n '1,2p' "${WRAPPER:h}/hooks/pre-push"
  print '# stale managed copy (issue #175 update fixture)'
  sed -n '3,$p' "${WRAPPER:h}/hooks/pre-push"
} > "$hooks/pre-push"
chmod 755 "$hooks/pre-push"
RC=0; OUT=$(install_worktree_hooks "$repo" 2>&1) || RC=$?
if [[ $RC == 0 && -x "$hooks/pre-push" ]] &&
   cmp -s "${WRAPPER:h}/hooks/pre-push" "$hooks/pre-push"; then
  pass 'stale managed hook is refreshed in place by the installer (#175)'
else
  fail "stale managed hook update: rc=$RC, output=$OUT"
fi
if [[ -f "$hooks/pre-commit" && -x "$hooks/pre-commit" ]] &&
   cmp -s "${WRAPPER:h}/hooks/pre-commit" "$hooks/pre-commit"; then
  pass 'installer refresh did not disturb the missing-hook install path'
else
  fail 'installer refresh broke the companion hook install'
fi
rm -f -- "$hooks/pre-push" "$hooks/pre-commit"

RC=0; OUT=$(create_fixture "$branch_name" 131 2>&1) || RC=$?
if [[ $RC == 0 && -d "$wt" && "$OUT" != *'Refusing protected upstream'* ]] &&
   ! git -C "$wt" config --get "branch.$branch_name.merge" >/dev/null; then
  pass 'new branch does not inherit protected upstream even with autoSetupMerge=always'
else
  fail "nontracking branch creation: rc=$RC, output=$OUT"
fi
linked_git_dir=$(git -C "$wt" rev-parse --absolute-git-dir)
if [[ -f "$wt/.git" && "$linked_git_dir/hooks" != "$hooks" &&
      "$(git -C "$wt" rev-parse --path-format=absolute --git-path hooks/pre-push)" == "$hooks/pre-push" &&
      ! -e "$linked_git_dir/hooks/pre-push" && ! -e "$linked_git_dir/hooks/pre-commit" &&
      -x "${WRAPPER:h}/hooks/pre-push" && -x "$hooks/pre-push" && -x "$hooks/pre-commit" &&
      "$(<"$hooks/post-checkout")" == $'#!/bin/sh\nexit 0' ]] &&
   cmp -s "$hooks/pre-push" "${WRAPPER:h}/hooks/pre-push" &&
   cmp -s "$hooks/pre-commit" "${WRAPPER:h}/hooks/pre-commit"; then
  pass 'both executable hooks are installed at Git’s effective path; unrelated hook preserved'
else
  fail 'effective hook installation failed'
fi

# Use actual objects without making a push, even to the local origin.
base_oid=$(git -C "$wt" rev-parse HEAD)
next_oid=$(git -C "$wt" -c user.name=Fixture -c user.email=fixture@example.invalid \
  commit-tree "${base_oid}^{tree}" -p "$base_oid" -m forward)
zero_oid=$(printf '%0*d' "${#base_oid}" 0)
feature_tuple="HEAD $next_oid refs/heads/feature/131-test"

# Simulate a successful scope write that persisted the wrong issue.
create_with_corrupt_scope() (
  printf() {
    if [[ "$1" == '%s\n' && "${2:-}" == '# OElite Worktree Scope'* ]]; then
      builtin printf '%s\n' "${2/ISSUE=136/ISSUE=999}"
    else
      builtin printf "$@"
    fi
  }
  create_fixture feature/136-meta 136
)
metadata_wt="$repo/.worktrees/ethan-136"
RC=0; OUT=$(create_with_corrupt_scope 2>&1) || RC=$?
if [[ $RC == 1 && "$OUT" == *'[INCOMPLETE]'*'final metadata verification failed'* &&
      "$OUT" != *'[OK] Worktree created'* && -f "$metadata_wt/.git" ]] &&
   grep -Fxq 'ISSUE=999' "$metadata_wt/.oe-scope"; then
  pass 'scope read-back refuses corrupted metadata and preserves the checkout'
else
  fail "scope read-back: rc=$RC, output=$OUT"
fi

# Invoke a second real installer from the linked checkout during publication.
# The fixture callback keeps the first installer paused without a timing race.
lock_repo="$TMPROOT/lockshare"
git init -q -b develop "$lock_repo"
git -C "$lock_repo" -c user.name=Fixture -c user.email=fixture@example.invalid commit -qm base --allow-empty
lock_wt="$lock_repo/.worktrees/ethan-134"
git -C "$lock_repo" worktree add -q --detach "$lock_wt"
lock_hooks="$lock_repo/.git/hooks"
lock_dir="$lock_repo/.git/.oelite-hooks.lock"
with_contender() (
  python3() {
    if [[ "${4:-}" == "$lock_hooks/pre-push" ]]; then
      local contender_rc=0 contender_out
      contender_out=$(install_worktree_hooks "$lock_wt" 2>&1) || contender_rc=$?
      [[ $contender_rc == 1 && "$contender_out" == *'Cannot acquire hook installer lock'* &&
         -d "$lock_dir" && -x "$lock_hooks/pre-commit" && ! -e "$lock_hooks/pre-push" ]] || return 1
      print 'contender refused'
    fi
    command python3 "$@"
  }
  install_worktree_hooks "$lock_repo"
)
RC=0; OUT=$(with_contender 2>&1) || RC=$?
[[ $RC == 0 && "$OUT" == *'contender refused'* && ! -e "$lock_dir" &&
   -x "$lock_hooks/pre-commit" && -x "$lock_hooks/pre-push" ]] &&
  pass 'linked worktree contends during publication; first installer completes' || fail "lock contention: $OUT"

# Isolated config change after the second link: do not claim success, write
# to the new path, or discard the old path's staging and lock evidence.
rm -- "$lock_hooks/pre-commit" "$lock_hooks/pre-push"
with_changed_path() (
  python3() {
    command python3 "$@" || return 1
    if [[ "${4:-}" == "$lock_hooks/pre-push" ]]; then
      git -C "$lock_repo" config core.hooksPath "$lock_repo/custom-hooks"
    fi
  }
  install_worktree_hooks "$lock_repo"
)
RC=0; OUT=$(with_changed_path 2>&1) || RC=$?
path_residue=("$lock_hooks"/.oelite-hooks.*(N/))
[[ $RC == 1 && "$OUT" == *'Effective hooks path changed or is unreadable'* &&
   "$OUT" != *'Hooks: '* && -d "$lock_dir" && ${#path_residue} == 1 &&
   -x "$lock_hooks/pre-commit" && -x "$lock_hooks/pre-push" && ! -e "$lock_repo/custom-hooks" ]] &&
  pass 'effective path change retains lock and staging evidence without success' || fail "effective path change: $OUT"

check_hook() {
  # 4th arg: OELITE_ALLOW_NON_FF value for the invocation (empty = unset).
  local label="$1" expect="$2" input="$3" allow_non_ff="${4:-}" rc=0 out
  out=$(cd "$wt" && printf '%s' "$input" | OELITE_HUMAN=1 OELITE_ALLOW_NON_FF="$allow_non_ff" "$hooks/pre-push" 2>&1) || rc=$?
  if [[ -z "$expect" && $rc == 0 || -n "$expect" && $rc == 1 && "$out" == *"$expect"* ]]; then
    pass "$label"
  else
    fail "$label (rc=$rc, output=$out)"
  fi
}
check_hook 'empty input' '' ''
check_hook 'new feature branch' '' "$feature_tuple $zero_oid"$'\n'
check_hook 'fast-forward feature update' '' "$feature_tuple $base_oid"$'\n'
check_hook 'mixed feature update and protected destination rejects the entire batch' "'refs/heads/develop' is protected" \
  "$feature_tuple $base_oid"$'\n'"HEAD $next_oid refs/heads/develop $base_oid"$'\n'
check_hook 'feature deletion' '' "(delete) $zero_oid refs/heads/feature/131-test $base_oid"$'\n'
for protected in develop uat main master; do
  check_hook "protected destination $protected in a later tuple" 'is protected' \
    "$feature_tuple $base_oid"$'\n'"HEAD $next_oid refs/heads/$protected $zero_oid"$'\n'
  check_hook "protected deletion $protected" 'is protected' \
    "(delete) $zero_oid refs/heads/$protected $base_oid"$'\n'
done
check_hook 'non-fast-forward feature update' 'non-fast-forward' \
  "HEAD $base_oid refs/heads/feature/131-test $next_oid"$'\n'
check_hook 'malformed later tuple' 'malformed' "$feature_tuple $base_oid"$'\ninvalid\n'
check_hook 'unrecognized destination' 'unsupported' "HEAD $next_oid refs/notes/unknown $zero_oid"$'\n'
check_hook 'missing terminator' 'unterminated' "$feature_tuple $base_oid"

# ── #175: rebase-derived non-FF pushes on feature branches ──
# All commits are built with plumbing (no hooks, no worktree churn). The
# fixture models the obelisk FF-only merge sequence: the remote counterpart
# holds the pre-rebase branch head, develop advances, and the branch is
# rebased onto the advanced tip.
fixture_commit() {
  local parent="$1" msg="$2" obj_path="$3" content="$4" idx blob tree
  idx="$TMPROOT/.fixture-index.$$"
  blob=$(printf '%s\n' "$content" | git -C "$wt" hash-object -w --stdin)
  GIT_INDEX_FILE="$idx" git -C "$wt" read-tree "$parent"
  GIT_INDEX_FILE="$idx" git -C "$wt" update-index --add --cacheinfo "100644,$blob,$obj_path"
  tree=$(GIT_INDEX_FILE="$idx" git -C "$wt" write-tree)
  rm -f -- "$idx"
  git -C "$wt" -c user.name=Fixture -c user.email=fixture@example.invalid \
    commit-tree "$tree" -p "$parent" -m "$msg"
}
remote_old=$(fixture_commit "$base_oid" 'remote feature work' feature.txt one)
rebase_dev=$(fixture_commit "$base_oid" 'develop advanced' develop.txt two)
rebased=$(fixture_commit "$rebase_dev" 'rebased feature work' feature.txt one)
amended=$(fixture_commit "$base_oid" 'amended feature work' feature.txt one-amended)
rebased_tuple="HEAD $rebased refs/heads/feature/131-test $remote_old"$'\n'
amended_tuple="HEAD $amended refs/heads/feature/131-test $remote_old"$'\n'

# develop has not advanced yet: the amended head's patch differs from the
# remote counterpart's and is not based on any newer develop tip — a genuine
# rewrite. Refused, with the documented opt-in named in the message.
check_hook 'genuine rewrite is refused without opt-in' 'OELITE_ALLOW_NON_FF' "$amended_tuple"
check_hook 'opt-in allows an intentional rewrite' '' "$amended_tuple" 1
# Patch-id equivalence: the rebased head carries the remote side's changes
# even while develop has not moved (accepted by the strict content check).
check_hook 'rebase-equivalent force-push accepted before develop moves' '' "$rebased_tuple"
# Advance both develop tips past the remote counterpart's base, modeling the
# FF-only merge sequence; the same push is the evidence scenario (#175).
git -C "$repo" update-ref refs/heads/develop "$rebase_dev"
git -C "$repo" update-ref refs/remotes/origin/develop "$rebase_dev"
check_hook 'post-rebase force-push onto advanced develop tip accepted' '' "$rebased_tuple"
# Protected destinations keep the byte-for-byte refusal even when the update
# would qualify as rebase-derived (AC-2).
check_hook 'non-FF on protected develop refused regardless of rebase equivalence' 'is protected' \
  "HEAD $rebased refs/heads/develop $remote_old"$'\n'
git -C "$repo" update-ref refs/heads/develop "$base_oid"
git -C "$repo" update-ref refs/remotes/origin/develop "$base_oid"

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

print "\nTEST 27 (#151/#170): merge-method update requires agent and a valid method"
RC=0; OUT="$(cmd_project_merge_method oelite/x/y 2>&1)"; RC=$?
# (read mode above already returns 0; now the mutation gates)
RC=0; OUT="$(cmd_project_merge_method oelite/x/y ethan 2>&1)" || RC=$?
if [[ ${RC:-0} -eq 1 && "$OUT" == *"Usage: project-merge-method"* ]]; then
  pass "empty method refused" || true
else
  fail "empty method accepted: $OUT"
fi
RC=0; OUT="$(cmd_project_merge_method oelite/x/y ethan rebase 2>&1)" || RC=$?
[[ $RC -eq 1 && "$OUT" == *"must be 'ff'"* ]] && pass "invalid method refused" || fail "invalid method accepted: $OUT"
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

print "\nTEST 28b (#170): merge-method merge update PUTs merge payload and reads back"
_PUT_ENDPOINT=""; _PUT_DATA=""
api_put() { _PUT_ENDPOINT="$1"; _PUT_DATA="$3"; _API_STATUS=200; _API_RESPONSE='{"id":1,"path_with_namespace":"oelite/x/y","merge_method":"merge"}'; }
api_get() { _API_STATUS=200; _API_RESPONSE='{"id":1,"path_with_namespace":"oelite/x/y","merge_method":"merge"}'; }
T28B=$(mktemp)
RC=0
cmd_project_merge_method oelite/x/y emma merge >"$T28B" 2>&1 || RC=$?
OUT="$(<"$T28B")"; rm -f "$T28B"
if [[ ${RC:-0} -eq 0 && "$_PUT_ENDPOINT" == "/projects/oelite%2Fx%2Fy" && "$_PUT_DATA" == '{"merge_method":"merge"}' ]]; then
  pass "merge update PUTs {merge_method:merge} to encoded project endpoint"
else
  fail "merge update PUT wrong (ep=$_PUT_ENDPOINT data=$_PUT_DATA rc=$RC)"
fi
if [[ "$OUT" == *"Merge method: merge"* ]]; then
  pass "authoritative read-back prints merge method"
else
  fail "merge read-back missing: $OUT"
fi

print "\nTEST 29 (#151): merge-method update fails closed on non-2xx"
api_put() { _API_STATUS=403; _API_RESPONSE='{"message":"403 Forbidden"}'; }
RC=0; OUT="$(cmd_project_merge_method oelite/x/y ethan ff 2>&1)" || RC=$?
[[ $RC -eq 1 && "$OUT" == *"HTTP 403"* ]] && pass "403 update fails closed" || fail "403 update not fail-closed: $OUT"

unset -f api_get api_put get_pat 2>/dev/null || true

# ────────────────────────────────────────────────────────────────────
# #113 regression tests — read-only container-registry commands,
# all offline (no API, no PATs; api_get/get_pat stubbed with fixture
# responses). Endpoint captures use temp files because stub mutations
# do not survive $(...) subshells (see the #151 comment above).
# ────────────────────────────────────────────────────────────────────

print "\nTEST 29b (#113): registry-repositories lists id + location on 200"
REG_ENDPOINT_FILE=$(mktemp)
api_get() { print -r -- "$1" > "$REG_ENDPOINT_FILE"; _API_STATUS=200; _API_RESPONSE='[{"id":7,"location":"registry.phanes.ltd/oelite/jupiter/apex","path":"oelite/jupiter/apex"},{"id":9,"location":"registry.phanes.ltd/oelite/jupiter/apex/cache","path":"oelite/jupiter/apex/cache"}]'; }
get_pat() { print "testpat"; }
RC=0; OUT="$(cmd_registry_repositories oelite/jupiter/apex 2>&1)" || RC=$?
REG_ENDPOINT="$(<"$REG_ENDPOINT_FILE")"
if [[ $RC -eq 0 && "$REG_ENDPOINT" == "/projects/oelite%2Fjupiter%2Fapex/registry/repositories?per_page=100" ]]; then
  pass "registry-repositories GETs the encoded project registry endpoint"
else
  fail "registry-repositories endpoint/rc wrong (rc=$RC, ep=$REG_ENDPOINT)"
fi
if [[ "$OUT" == *"registry.phanes.ltd/oelite/jupiter/apex"* && "$OUT" == *"registry.phanes.ltd/oelite/jupiter/apex/cache"* ]]; then
  pass "registry-repositories prints repository locations"
else
  fail "registry-repositories locations missing: $OUT"
fi
if print -r -- "$OUT" | grep -q '^7  *| registry\.phanes\.ltd/oelite/jupiter/apex$' && print -r -- "$OUT" | grep -q '^9  *| registry\.phanes\.ltd/oelite/jupiter/apex/cache$'; then
  pass "registry-repositories prints repository ids"
else
  fail "registry-repositories ids missing: $OUT"
fi

print "\nTEST 29c (#113): registry-repositories empty registry is friendly and exit 0"
api_get() { _API_STATUS=200; _API_RESPONSE='[]'; }
RC=0; OUT="$(cmd_registry_repositories oelite/jupiter/apex 2>&1)" || RC=$?
if [[ $RC -eq 0 && "$OUT" == *"No registry repositories found"* ]]; then
  pass "empty registry prints friendly message with exit 0"
else
  fail "empty registry wrong (rc=$RC, out=$OUT)"
fi

print "\nTEST 29d (#113): registry-repositories validation requires a project path"
_registry_touched=0
api_get() { _registry_touched=1; }
RC=0; OUT="$(cmd_registry_repositories "" 2>&1)" || RC=$?
[[ $RC -eq 1 && "$OUT" == *"Project path required"* ]] && pass "empty project rejected" || fail "empty project accepted: $OUT"
[[ $_registry_touched -eq 0 ]] && pass "no API request during validation" || fail "validation touched the API"

print "\nTEST 29e (#113): registry-repositories fails closed on 4xx/5xx without printing the body"
api_get() { _API_STATUS=403; _API_RESPONSE='{"message":"403 Forbidden — internal evidence payload redacted"}'; }
get_pat() { print "testpat"; }
RC=0; OUT="$(cmd_registry_repositories oelite/jupiter/apex 2>&1)" || RC=$?
if [[ $RC -eq 1 && "$OUT" == *"HTTP 403"* ]]; then
  pass "403 fails closed with HTTP status surfaced"
else
  fail "403 not fail-closed (rc=$RC, out=$OUT)"
fi
if [[ "$OUT" != *"internal evidence payload redacted"* ]]; then
  pass "response body not printed on error (#162 hygiene: status+class only)"
else
  fail "error response body leaked: $OUT"
fi
api_get() { _API_STATUS=500; _API_RESPONSE='{"boom":"server details"}'; }
RC=0; OUT="$(cmd_registry_repositories oelite/jupiter/apex 2>&1)" || RC=$?
if [[ $RC -eq 1 && "$OUT" == *"HTTP 500"* && "$OUT" != *"server details"* ]]; then
  pass "500 fails closed, body suppressed"
else
  fail "500 handling wrong (rc=$RC, out=$OUT)"
fi

print "\nTEST 29f (#113): registry-tag prints name/digest/location/created_at and encodes the tag"
TAG_ENDPOINT_FILE=$(mktemp)
api_get() { print -r -- "$1" > "$TAG_ENDPOINT_FILE"; _API_STATUS=200; _API_RESPONSE='{"name":"v1.2.3","path":"oelite/jupiter/apex:v1.2.3","location":"registry.phanes.ltd/oelite/jupiter/apex:v1.2.3","digest":"sha256:abc123def456","created_at":"2026-11-24T00:00:00.000Z"}'; }
RC=0; OUT="$(cmd_registry_tag oelite/jupiter/apex 42 v1.2.3 2>&1)" || RC=$?
TAG_ENDPOINT="$(<"$TAG_ENDPOINT_FILE")"
if [[ $RC -eq 0 && "$TAG_ENDPOINT" == "/projects/oelite%2Fjupiter%2Fapex/registry/repositories/42/tags/v1.2.3" ]]; then
  pass "registry-tag GETs the encoded tag endpoint"
else
  fail "registry-tag endpoint/rc wrong (rc=$RC, ep=$TAG_ENDPOINT)"
fi
if [[ "$OUT" == *"sha256:abc123def456"* ]]; then
  pass "registry-tag prints the immutable digest"
else
  fail "digest missing: $OUT"
fi
for field in "name       : v1.2.3" "location   : registry.phanes.ltd/oelite/jupiter/apex:v1.2.3" "created_at : 2026-11-24T00:00:00.000Z"; do
  [[ "$OUT" == *"$field"* ]] && pass "registry-tag prints $field" || fail "field missing: $field"
done
RC=0; OUT="$(cmd_registry_tag oelite/jupiter/apex 42 "release/1.0+build" 2>&1)" || RC=$?
TAG_ENDPOINT="$(<"$TAG_ENDPOINT_FILE")"
if [[ $RC -eq 0 && "$TAG_ENDPOINT" == "/projects/oelite%2Fjupiter%2Fapex/registry/repositories/42/tags/release%2F1.0%2Bbuild" ]]; then
  pass "registry-tag URL-encodes special characters in the tag"
else
  fail "special-char tag encoding wrong (rc=$RC, ep=$TAG_ENDPOINT)"
fi

print "\nTEST 29g (#113): registry-tag validation errors before any request"
_tag_touched=0
api_get() { _tag_touched=1; }
RC=0; OUT="$(cmd_registry_tag "" 42 v1 2>&1)" || RC=$?
[[ $RC -eq 1 && "$OUT" == *"Project path required"* ]] && pass "empty project rejected" || fail "empty project accepted: $OUT"
RC=0; OUT="$(cmd_registry_tag oelite/x/y abc v1 2>&1)" || RC=$?
[[ $RC -eq 1 && "$OUT" == *"Numeric repository ID required"* ]] && pass "non-numeric repository id rejected" || fail "non-numeric id accepted: $OUT"
RC=0; OUT="$(cmd_registry_tag oelite/x/y "" v1 2>&1)" || RC=$?
[[ $RC -eq 1 && "$OUT" == *"Numeric repository ID required"* ]] && pass "empty repository id rejected" || fail "empty id accepted: $OUT"
RC=0; OUT="$(cmd_registry_tag oelite/x/y 42 "" 2>&1)" || RC=$?
[[ $RC -eq 1 && "$OUT" == *"Tag name required"* ]] && pass "missing tag rejected" || fail "missing tag accepted: $OUT"
[[ $_tag_touched -eq 0 ]] && pass "no API request during validation" || fail "validation touched the API"

print "\nTEST 29h (#113): registry-tag fails closed on 4xx/5xx without printing the body"
api_get() { _API_STATUS=404; _API_RESPONSE='{"error":"404 tag lookup internal response"}'; }
get_pat() { print "testpat"; }
RC=0; OUT="$(cmd_registry_tag oelite/x/y 42 v1 2>&1)" || RC=$?
if [[ $RC -eq 1 && "$OUT" == *"HTTP 404"* ]]; then
  pass "404 fails closed with HTTP status surfaced"
else
  fail "404 not fail-closed (rc=$RC, out=$OUT)"
fi
if [[ "$OUT" != *"tag lookup internal response"* ]]; then
  pass "response body not printed on error (#162 hygiene: status+class only)"
else
  fail "error response body leaked: $OUT"
fi
api_get() { _API_STATUS=503; _API_RESPONSE='{"oops":"registry outage details"}'; }
RC=0; OUT="$(cmd_registry_tag oelite/x/y 42 v1 2>&1)" || RC=$?
if [[ $RC -eq 1 && "$OUT" == *"HTTP 503"* && "$OUT" != *"registry outage details"* ]]; then
  pass "503 fails closed, body suppressed"
else
  fail "503 handling wrong (rc=$RC, out=$OUT)"
fi

print "\nTEST 29i (#113): registry commands never emit token material"
# Re-run representative error paths with a synthetic PAT; assert neither
# stdout nor stderr ever contains credential material (#162 hygiene).
api_get() { _API_STATUS=401; _API_RESPONSE='{"message":"401 unauthorized stub"}'; }
get_pat() { print "glpat-synthetic""-fake-token""-for-hygiene-test"; }
RC=0
T29I=$(mktemp)
cmd_registry_repositories oelite/x/y >"$T29I" 2>&1 || RC=$?
cmd_registry_tag oelite/x/y 42 v1 >"$T29I" 2>&1 || RC=$?
OUT29I="$(<"$T29I")"; rm -f "$T29I"
if ! print -r -- "$OUT29I" | grep -qE 'glpat-|PRIVATE-TOKEN|synthetic-fake-token'; then
  pass "registry command error output contains no token material"
else
  fail "token leaked in registry command output"
fi
if [[ $RC -eq 1 ]]; then
  pass "registry commands fail closed on 401"
else
  fail "401 path did not fail closed (rc=$RC)"
fi

rm -f "$REG_ENDPOINT_FILE" "$TAG_ENDPOINT_FILE"
unset -f api_get get_pat 2>/dev/null || true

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
    -s|-q|-sS) shift ;;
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

# ────────────────────────────────────────────────────────────────────
# Exercise the production command via in-process transport doubles. The
# fixture can advance the server head after preflight, at the merge PUT.
print "\nTEST 38 (#166): reviewed SHA and preservation contract"
source "$WRAPPER" help >/dev/null
unset OELITE_HUMAN
REVIEWED_SHA="1234567890abcdef""1234567890abcdef""12345678"
MOVED_SHA="abcdef1234567890""abcdef1234567890""abcdef12"
PIPELINE_TS='2026-11-24T08:00:00Z'
APPROVE_TS='2026-11-24T09:00:00Z'
STALE_TS='2026-11-24T07:00:00Z'
MERGE_TREE="$TMPROOT/.worktrees/ethan-166"
git -C "$TMPROOT" worktree add -q -b feature/merge-fixture "$MERGE_TREE"
print -r -- 'keep untracked work' > "$MERGE_TREE/untracked"
MERGE_REFS=$(git -C "$TMPROOT" show-ref)
MERGE_TREES=$(git -C "$TMPROOT" worktree list --porcelain)
MERGE_CALL_LOG="$TMPROOT/merge-calls"
MERGE_PAYLOAD_LOG="$TMPROOT/merge-payload"
MERGE_SERVER_STATE="$TMPROOT/merge-server-state"
MERGE_IDENTITY_LOG="$TMPROOT/merge-identity"
MERGE_SEQUENCE_LOG="$TMPROOT/merge-sequence"
typeset -gA merge_pat_users=()
IDENTITY_USERNAME=emma.phanes
IDENTITY_HTTP_STATUS=200
IDENTITY_TRANSPORT_FAIL=0
IDENTITY_RESPONSE=''
get_pat() { print 'testpat'; }
# Fixture author/approvals: sophia.phanes authors; grace.phanes holds the
# independent approval recorded after the head pipeline (#165 gate evidence).
mr_fixture_json() {
  local pipeline_json=''
  if [[ "$scenario" != pipeline-missing ]]; then
    pipeline_json=",\"head_pipeline\":{\"id\":42,\"status\":\"$pipeline_status\",\"sha\":\"$pipeline_sha\",\"created_at\":\"$PIPELINE_TS\"}"
  fi
  print "{\"sha\":\"$server_sha\",\"author\":{\"username\":\"sophia.phanes\"}$pipeline_json}"
}
approvals_fixture_json() {
  case "$scenario" in
    no-approvals) print '{"approvals_required":0,"approved_by":[]}' ;;
    author-only|pipeline-failed-author-only) print "{\"approvals_required\":0,\"approved_by\":[{\"user\":{\"username\":\"sophia.phanes\"},\"approved_at\":\"$APPROVE_TS\"}]}" ;;
    stale-approval) print "{\"approvals_required\":0,\"approved_by\":[{\"user\":{\"username\":\"grace.phanes\"},\"approved_at\":\"$STALE_TS\"}]}" ;;
    # #190c reviewer coverage: a passing merge needs TWO DISTINCT fresh
    # non-author approvals; grace and felix both approve after the pipeline.
    approvals-mixed) print "{\"approvals_required\":0,\"approved_by\":[{\"user\":{\"username\":\"grace.phanes\"},\"approved_at\":\"$STALE_TS\"},{\"user\":{\"username\":\"maya.phanes\"},\"approved_at\":\"$APPROVE_TS\"},{\"user\":{\"username\":\"felix.phanes\"},\"approved_at\":\"$APPROVE_TS\"}]}" ;;
    approvals-no-ts) print '{"approvals_required":0,"approved_by":[{"user":{"username":"grace.phanes"}}]}' ;;
    approvals-malformed) print '{"approvals_required":0,"approved_by":{"user":{"username":"grace.phanes"}}}' ;;
    *) print "{\"approvals_required\":0,\"approved_by\":[{\"user\":{\"username\":\"grace.phanes\"},\"approved_at\":\"$APPROVE_TS\"},{\"user\":{\"username\":\"felix.phanes\"},\"approved_at\":\"$APPROVE_TS\"}]}" ;;
  esac
}
api_get() {
  print -r -- "GET:$1" >> "$MERGE_SEQUENCE_LOG"
  if [[ "$1" == "/user" ]]; then
    [[ "$2" == testpat ]] || return 99
    # #172: the identity-binding probe. Recorded separately from the MR
    # transport sequence so the pre-existing call-order assertions stay
    # intact. IDENTITY_* drive the probe verdict; a mismatch is simulated by
    # pointing IDENTITY_USERNAME at a different agent.
    print -r -- "GET:/user" >> "$MERGE_IDENTITY_LOG"
    if [[ "$IDENTITY_TRANSPORT_FAIL" == 1 ]]; then
      return 56
    fi
    _API_STATUS="$IDENTITY_HTTP_STATUS"
    if [[ -n "$IDENTITY_RESPONSE" ]]; then
      _API_RESPONSE="$IDENTITY_RESPONSE"
    else
      _API_RESPONSE="{\"username\":\"$IDENTITY_USERNAME\",\"id\":7}"
    fi
    return 0
  fi
  print -r -- "GET:$1" >> "$MERGE_CALL_LOG"
  _API_STATUS=200
  case "$1" in
    */notes*)
      # #173: verdict evaluation is mandatory on the merge path, so every
      # merge attempt reads the notes. #209: verdict ABSENCE fails closed, so
      # the slate must carry a recognised roster clearing verdict at the
      # reviewed head (grace, scoped to REVIEWED_SHA) — the consent the merge
      # scenarios assume. The verdict axis must not be the refusal these cases
      # exercise; all other axes behave as they did before #209's absence
      # check was added.
      _API_RESPONSE="[{\"id\": 42, \"system\": false, \"created_at\": \"2026-11-24T10:00:00Z\", \"author\": {\"username\": \"grace.phanes\"}, \"body\": \"Verdict: PASS at $REVIEWED_SHA\"}]" ;;
    */approvals)
      if [[ "$scenario" == approvals-http ]]; then
        _API_STATUS=403
        _API_RESPONSE='{"message":"403 Forbidden"}'
      else
        _API_RESPONSE="$(approvals_fixture_json)"
      fi ;;
    */changes)
      # #190c reviewer-coverage evidence: non-security diff path by default.
      _API_RESPONSE='{"changes":[{"old_path":"scripts/tooling.sh","new_path":"scripts/tooling.sh"}]}' ;;
    *) _API_RESPONSE="$(mr_fixture_json)" ;;
  esac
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
cleanup_reviewed_local_branch() { print -r -- "cleanup:$2:$3:$4" >> "$MERGE_CALL_LOG"; }
cmd_worktree_cleanup() { print -r -- cleanup >> "$MERGE_CALL_LOG"; return 99; }

merge_case() {
  scenario="$1"
  local expected_rc="$2" expected_diag="$3" expected_calls="$4"
  shift 4
  server_sha="$REVIEWED_SHA"
  pipeline_status=success
  pipeline_sha="$server_sha"
  case "$scenario" in
    moved|moved-expect-sha) server_sha="$MOVED_SHA" ;;
    missing-head) server_sha='' ;;
    malformed-head) server_sha='not-a-sha' ;;
    pipeline-stale) pipeline_sha="$MOVED_SHA" ;;
    pipeline-failed|pipeline-failed-author-only) pipeline_status=failed ;;
    pipeline-failed-stale) pipeline_status=failed; pipeline_sha="$MOVED_SHA" ;;
    pipeline-pending) pipeline_status=running ;;
    pipeline-canceled) pipeline_status=canceled ;;
  esac
  local arg
  for arg in "$@"; do
    if [[ "$arg" == --delete-source-branch ]]; then
      expected_calls=none
      break
    fi
  done
  : > "$MERGE_CALL_LOG"; : > "$MERGE_PAYLOAD_LOG"; : > "$MERGE_SERVER_STATE"; : > "$MERGE_IDENTITY_LOG"
  : > "$MERGE_SEQUENCE_LOG"
  # #172: default the identity-binding probe to a legitimate emma PAT; callers
  # simulate a mismatch or probe failure via CASE_IDENTITY_* overrides.
  IDENTITY_USERNAME="${CASE_IDENTITY_USERNAME:-emma.phanes}"
  IDENTITY_HTTP_STATUS="${CASE_IDENTITY_HTTP_STATUS:-200}"
  IDENTITY_TRANSPORT_FAIL="${CASE_IDENTITY_TRANSPORT_FAIL:-0}"
  IDENTITY_RESPONSE="${CASE_IDENTITY_RESPONSE:-}"
  RC=0
  OUT=$(cd "$TMPROOT" && cmd_mr_merge oelite/test/project 999 "$@" 2>&1) || RC=$?
  calls=("${(@f)$(<"$MERGE_CALL_LOG")}")
  local endpoint=/projects/oelite%2Ftest%2Fproject/merge_requests/999 want_calls
  case "$expected_calls" in
    none) want_calls='' ;;
    read) want_calls="GET:$endpoint" ;;
    approvals) want_calls="GET:$endpoint GET:$endpoint/approvals GET:$endpoint/changes GET:$endpoint/notes?per_page=100&page=1&sort=asc&order_by=created_at" ;;
    approvals-http) want_calls="GET:$endpoint GET:$endpoint/approvals" ;;
    merge) want_calls="GET:$endpoint GET:$endpoint/approvals GET:$endpoint/changes GET:$endpoint/notes?per_page=100&page=1&sort=asc&order_by=created_at PUT:$endpoint/merge" ;;
    conflict) want_calls="GET:$endpoint GET:$endpoint/approvals GET:$endpoint/changes GET:$endpoint/notes?per_page=100&page=1&sort=asc&order_by=created_at PUT:$endpoint/merge GET:$endpoint" ;;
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

print "\nTEST 41 (#165): fail-closed exact-head CI and independent-approval gate"
# AC-4 CI half: head pipeline must be successful on the exact reviewed SHA.
merge_case pipeline-missing 1 'no head pipeline evidence for the reviewed SHA' read emma --sha "$REVIEWED_SHA"
merge_case pipeline-stale 1 'stale or other-SHA evidence cannot authorize a merge' read emma --sha "$REVIEWED_SHA"
merge_case pipeline-failed 1 "head pipeline is 'failed' (not success)" read emma --sha "$REVIEWED_SHA"
merge_case pipeline-pending 1 "head pipeline is 'running' (not success)" read emma --sha "$REVIEWED_SHA"
# Approval axis, fail closed on unavailable evidence.
merge_case approvals-http 1 'approval evidence unavailable' approvals-http emma --sha "$REVIEWED_SHA"
merge_case approvals-malformed 1 'unreadable or malformed' approvals emma --sha "$REVIEWED_SHA"
# AC-1: zero recorded approvals refuse with the exact command to record one;
# approvals_required=0 is never approval evidence.
merge_case no-approvals 1 'zero recorded approvals (approvals_required=0)' approvals emma --sha "$REVIEWED_SHA"
merge_case no-approvals 1 'oelite-gitlab.sh mr-approve <project-path> 999 <agent>' approvals emma --sha "$REVIEWED_SHA"
# AC-2: an approval from the MR author alone is not independent.
merge_case author-only 1 'belong to the MR author sophia.phanes' approvals emma --sha "$REVIEWED_SHA"
# AC-3: an approval predating the head pipeline is not bound to the current head.
merge_case stale-approval 1 'approved_at=2026-11-24T07:00:00+00:00' approvals emma --sha "$REVIEWED_SHA"
merge_case stale-approval 1 'is not bound to the head pipeline' approvals emma --sha "$REVIEWED_SHA"
# An approval without a usable approved_at cannot prove it covers the head.
merge_case approvals-no-ts 1 'approved_at=unknown' approvals emma --sha "$REVIEWED_SHA"
# At least one fresh independent approval proceeds even if another is stale.
merge_case approvals-mixed 0 '[OK] MR !999 merged by emma' merge emma --sha "$REVIEWED_SHA"

print "\nTEST 43 (#172): mr-merge binds the operation to the authenticated PAT identity"
# AC-2 legitimate use: the emma PAT resolves to emma.phanes, so the identity
# binding passes and the merge proceeds with the transport sequence unchanged.
merge_case emma-matches 0 '[OK] MR !999 merged by emma' merge emma --sha "$REVIEWED_SHA"
if [[ "$(head -n 1 "$MERGE_SEQUENCE_LOG")" == 'GET:/user' && "$(<"$MERGE_IDENTITY_LOG")" == 'GET:/user' ]]; then
  pass 'emma+emma: the identity probe (GET /user) runs under the selected PAT'
else
  fail 'emma+emma: identity probe did not run before the merge'
fi
if print -r -- "$OUT" | grep -qE 'glpat-|PRIVATE-TOKEN|testpat'; then
  fail 'emma+emma: identity path disclosed PAT material'
else
  pass 'emma+emma: identity path does not disclose PAT material'
fi
unset CASE_IDENTITY_USERNAME CASE_IDENTITY_HTTP_STATUS CASE_IDENTITY_TRANSPORT_FAIL CASE_IDENTITY_RESPONSE 2>/dev/null || true

# AC-1 incident case (apex !639): the emma flag with a PAT that authenticates
# as grace.phanes is refused before ANY MR request — preflight and merge PUT
# are never sent, and the refusal names both identities.
CASE_IDENTITY_USERNAME=grace.phanes
merge_case emma-declared-grace-pat 1 'Identity binding mismatch' none emma --sha "$REVIEWED_SHA"
unset CASE_IDENTITY_USERNAME
if grep -qx 'GET:/user' "$MERGE_IDENTITY_LOG" && [[ ! -s "$MERGE_CALL_LOG" ]]; then
  pass 'incident case: mismatch refused after the identity probe, before any MR request'
else
  fail 'incident case: refusal happened after an MR request or without a probe'
fi
if [[ "$OUT" == *'grace.phanes'* && "$OUT" == *'emma.phanes'* ]]; then
  pass 'incident case: refusal names both the resolved and declared identities'
else
  fail "incident case: refusal did not name both identities (out=$OUT)"
fi

# AC-1: a valid non-emma identity (grace + grace PAT) is refused by the
# Emma-only rule before the credential is resolved — no probe, no request.
merge_case grace-declared 1 'Emma-only' none grace --sha "$REVIEWED_SHA"
if [[ ! -s "$MERGE_IDENTITY_LOG" && ! -s "$MERGE_CALL_LOG" ]]; then
  pass 'grace identity: refused before credential resolution — no probe, no request'
else
  fail 'grace identity: non-emma merge reached the identity probe or an MR request'
fi

# AC-1: an unknown agent is rejected by the registry before any request.
merge_case unknown-agent-declared 1 'Unknown agent' none nosuchagent --sha "$REVIEWED_SHA"
if [[ ! -s "$MERGE_IDENTITY_LOG" && ! -s "$MERGE_CALL_LOG" ]]; then
  pass 'unknown agent: rejected before any probe or request'
else
  fail 'unknown agent: unknown identity reached the network'
fi

# AC-5 fail closed: an unverifiable identity can never authorize a merge.
CASE_IDENTITY_TRANSPORT_FAIL=1
merge_case probe-transport 1 'identity_unverified' none emma --sha "$REVIEWED_SHA"
unset CASE_IDENTITY_TRANSPORT_FAIL
if [[ ! -s "$MERGE_CALL_LOG" ]]; then
  pass 'probe transport failure: refused before any MR request'
else
  fail 'probe transport failure: an MR request was sent without a verified identity'
fi

CASE_IDENTITY_HTTP_STATUS=401
merge_case probe-non200 1 'identity_unverified' none emma --sha "$REVIEWED_SHA"
unset CASE_IDENTITY_HTTP_STATUS
if [[ ! -s "$MERGE_CALL_LOG" ]]; then
  pass 'probe non-200: refused before any MR request'
else
  fail 'probe non-200: an MR request was sent without a verified identity'
fi

CASE_IDENTITY_RESPONSE='{"id":7}'
merge_case probe-malformed 1 'identity_malformed' none emma --sha "$REVIEWED_SHA"
unset CASE_IDENTITY_RESPONSE
if [[ ! -s "$MERGE_CALL_LOG" ]]; then
  pass 'probe without a username: refused before any MR request'
else
  fail 'probe without a username: an MR request was sent'
fi

# With a cold credential cache, invalid declarations must never reach the loader.
for declaration in grace nosuchagent; do
  rm -f "$loader_marker" "$transport_marker"
  RC=0
  CLI_OUT=$(env -i PATH="$shim_dir:$PATH" HOME="$TMPROOT" ZDOTDIR="$TMPROOT" TMPDIR="$TMPROOT" \
    OELITE_VALIDATE_PATS=true OELITE_PAT_CACHE_TTL=0 TRANSPORT_MARKER="$transport_marker" \
    zsh -f "$WRAPPER" mr-merge oelite/test/project 999 "$declaration" --sha "$REVIEWED_SHA" 2>&1) || RC=$?
  diag='Unknown agent'
  [[ "$declaration" != grace ]] || diag='Emma-only'
  if [[ $RC -eq 1 && "$CLI_OUT" == *"$diag"* && ! -e "$loader_marker" && ! -e "$transport_marker" ]]; then
    pass "CLI $declaration: refused before credential loading or transport"
  else
    fail "CLI $declaration: early refusal not verified (rc=$RC, output=$CLI_OUT)"
  fi
done

# Probe cache: within one command a repeated verification of the same PAT
# reuses the first /user verdict instead of issuing a duplicate probe.
typeset -gA merge_pat_users=()
: > "$MERGE_IDENTITY_LOG"; : > "$MERGE_SEQUENCE_LOG"
IDENTITY_USERNAME=emma.phanes; IDENTITY_HTTP_STATUS=200; IDENTITY_TRANSPORT_FAIL=0; IDENTITY_RESPONSE=''
if assert_pat_identity_binding emma testpat && assert_pat_identity_binding emma testpat &&
   [[ $(grep -c 'GET:/user' "$MERGE_IDENTITY_LOG") == 1 ]]; then
  pass 'credential cache: repeated verification of one PAT probes /user exactly once'
else
  fail "credential cache: repeated verification did not reuse the probe verdict (log=$(<"$MERGE_IDENTITY_LOG"))"
fi
merge_pat_users=()

# AC-3 ordering: the identity check precedes the first state-changing call —
# every identity-refused case above asserted an empty MR call log, so the
# preflight and merge PUT were never reached.

# Override path (#138 gap 2 / documented CLI surface): a definitively FAILED
# head pipeline on the exact reviewed SHA proceeds only with the explicit
# flag; the identity binding runs first and the independent-approval gate
# still applies.
merge_case pipeline-failed 0 '[OK] MR !999 merged by emma' merge emma --sha "$REVIEWED_SHA" --i-understand-failed-pipeline
if [[ "$OUT" == *'explicit --i-understand-failed-pipeline override'* ]]; then
  pass 'failed-pipeline override: merge proceeds with the explicit override warning'
else
  fail "failed-pipeline override: override warning missing (out=$OUT)"
fi

# The override is status-axis only: on a successful pipeline the flag changes
# nothing and must not suppress any other gate.
merge_case pipeline-success-override 0 '[OK] MR !999 merged by emma' merge emma --sha "$REVIEWED_SHA" --i-understand-failed-pipeline
if [[ "$OUT" != *'explicit --i-understand-failed-pipeline override'* ]]; then
  pass 'override on success: no override warning, gates unchanged on a green pipeline'
else
  fail 'override on success: unexpected override warning on a green pipeline'
fi

override=--i-understand-failed-pipeline
merge_case pipeline-failed-author-only 1 'belong to the MR author' approvals emma --sha "$REVIEWED_SHA" "$override"
merge_case pipeline-failed-stale 1 'stale or other-SHA evidence' read emma --sha "$REVIEWED_SHA" "$override"
merge_case pipeline-pending 1 "head pipeline is 'running'" read emma --sha "$REVIEWED_SHA" "$override"
merge_case pipeline-canceled 1 "head pipeline is 'canceled'" read emma --sha "$REVIEWED_SHA" "$override"
merge_case pipeline-missing 1 'no head pipeline evidence' read emma --sha "$REVIEWED_SHA" "$override"

print "\nTEST 41b (#278): merge attribution — session id capture, --automation-id, mr-status surfacing"
ATTR_NOTE_LOG="$TMPROOT/attr-note-payload.log"
api_post() { print -r -- "POST:$1" >> "$MERGE_CALL_LOG"; print -r -- "${3:-}" >> "$ATTR_NOTE_LOG"; _API_STATUS=201; _API_RESPONSE='{"id": 555001}'; return 0; }

attr_run() {
  # Reset the merge-fixture scenario state: the preceding merge_case may have
  # left pipeline-missing/other failing shapes in the shared globals.
  scenario=matching
  server_sha="$REVIEWED_SHA"
  pipeline_status=success
  pipeline_sha="$server_sha"
  : > "$MERGE_CALL_LOG"; : > "$MERGE_PAYLOAD_LOG"; : > "$ATTR_NOTE_LOG"
  : > "$MERGE_SEQUENCE_LOG"; : > "$MERGE_IDENTITY_LOG"
  RC=0
  OUT=$(cd "$TMPROOT" && cmd_mr_merge oelite/test/project 999 "$@" 2>&1) || RC=$?
}

# 1: the invoking session id is captured as the default attribution.
OPENCODE_SESSION_ID=ses_attr_test_278
attr_run emma --sha "$REVIEWED_SHA"
if [[ $RC -eq 0 && "$OUT" == *'[MERGE-RECORD] merged-by interactive-session ses_attr_test_278'* &&
      "$OUT" == *'Attribution:    recorded in merge note 555001 (#278)'* ]] &&
   grep -q 'POST:/projects/oelite%2Ftest%2Fproject/merge_requests/999/notes' "$MERGE_CALL_LOG" &&
   python3 -c 'import json,sys; b=json.load(open(sys.argv[1]))["body"]; assert "merged-by interactive-session ses_attr_test_278" in b and "```" in b' "$ATTR_NOTE_LOG" 2>/dev/null; then
  pass '#278 session capture: merge record line + fenced attribution note (default interactive-session)'
else
  fail "#278 session capture got rc=$RC out=$OUT calls=$(cat "$MERGE_CALL_LOG")"
fi

# 2: CLAUDE_* fallback chain is honoured when OPENCODE_SESSION_ID is absent.
unset OPENCODE_SESSION_ID
CLAUDE_SESSION_ID=ses_claude_fallback_278
attr_run emma --sha "$REVIEWED_SHA"
if [[ $RC -eq 0 && "$OUT" == *'[MERGE-RECORD] merged-by interactive-session ses_claude_fallback_278'* ]]; then
  pass '#278 session capture: CLAUDE_SESSION_ID fallback chain resolves'
else
  fail "#278 CLAUDE fallback got rc=$RC out=$OUT"
fi
unset CLAUDE_SESSION_ID

# 3: --automation-id self-declares and takes precedence over the ambient session.
OPENCODE_SESSION_ID=ses_attr_test_278
attr_run emma --sha "$REVIEWED_SHA" --automation-id aut_22ca016bd001cUczxCp26No6Lg
if [[ $RC -eq 0 && "$OUT" == *'[MERGE-RECORD] merged-by automation aut_22ca016bd001cUczxCp26No6Lg'* &&
      "$OUT" != *'interactive-session'* ]] &&
   grep -q 'POST:/projects/oelite%2Ftest%2Fproject/merge_requests/999/notes' "$MERGE_CALL_LOG" &&
   python3 -c 'import json,sys; b=json.load(open(sys.argv[1]))["body"]; assert "merged-by automation aut_22ca016bd001cUczxCp26No6Lg" in b and "ses_attr_test_278" not in b' "$ATTR_NOTE_LOG" 2>/dev/null; then
  pass '#278 automation id: self-declared attribution wins over the ambient session'
else
  fail "#278 automation id got rc=$RC out=$OUT"
fi
unset OPENCODE_SESSION_ID

# 4: without any attribution source the merge proceeds and records the gap.
attr_run emma --sha "$REVIEWED_SHA"
if [[ $RC -eq 0 && "$OUT" == *'Attribution:    not recorded (no invoking session id captured and no --automation-id given; #278)'* ]] &&
   ! grep -q 'POST:/projects/oelite%2Ftest%2Fproject/merge_requests/999/notes' "$MERGE_CALL_LOG" &&
   [[ ! -s "$ATTR_NOTE_LOG" ]]; then
  pass '#278 no attribution source: merge proceeds, gap is recorded in the output block (flag not mandatory)'
else
  fail "#278 no-attribution got rc=$RC out=$OUT calls=$(cat "$MERGE_CALL_LOG")"
fi

# 5: a malformed --automation-id is refused client-side before any request.
attr_run emma --sha "$REVIEWED_SHA" --automation-id 'bad id with spaces'
if [[ $RC -ne 0 && "$OUT" == *'--automation-id must be a single token'* ]] && [[ ! -s "$MERGE_CALL_LOG" ]]; then
  pass '#278 malformed automation id refused before any request'
else
  fail "#278 malformed automation id got rc=$RC out=$OUT calls=$(cat "$MERGE_CALL_LOG")"
fi
attr_run emma --sha "$REVIEWED_SHA" --automation-id aut_one --automation-id aut_two
if [[ $RC -ne 0 && "$OUT" == *'Supply --automation-id only once'* ]] && [[ ! -s "$MERGE_CALL_LOG" ]]; then
  pass '#278 duplicate --automation-id refused before any request'
else
  fail "#278 duplicate automation id got rc=$RC out=$OUT calls=$(cat "$MERGE_CALL_LOG")"
fi

# 6: mr-status surfaces the attribution from the merge-record note (one line).
status_attr_mr='{"iid":999,"state":"merged","title":"t","sha":"'"$REVIEWED_SHA"'","head_pipeline":{"id":1,"status":"success","sha":"'"$REVIEWED_SHA"'","created_at":"'"$PIPELINE_TS"'"}}'
api_get() {
  case "$1" in
    */repository/files/.gitlab-ci.yml/raw*) _API_STATUS=404; _API_RESPONSE='{"message":"404"}'; return 0 ;;
    */notes*) _API_STATUS=200; _API_RESPONSE='[{"id": 71, "system": false, "created_at": "2026-12-06T10:00:00Z", "author": {"username": "emma.phanes"}, "body": "## Merge record — attribution (#278)\n\n```\n[MERGE-RECORD] merged-by automation aut_278status\n```"}]'; return 0 ;;
    */approvals) _API_STATUS=200; _API_RESPONSE='{"approvals_required":0,"approved_by":[{"user":{"username":"grace.phanes"},"approved_at":"'"$APPROVE_TS"'"},{"user":{"username":"felix.phanes"},"approved_at":"'"$APPROVE_TS"'"}]}'; return 0 ;;
    */changes) _API_STATUS=200; _API_RESPONSE='{"changes":[{"old_path":"scripts/tooling.sh","new_path":"scripts/tooling.sh"}]}'; return 0 ;;
    *) _API_STATUS=200; _API_RESPONSE="$status_attr_mr"; return 0 ;;
  esac
}
RC=0
OUT=$(cd "$TMPROOT" && cmd_mr_status oelite/test/project 999 2>&1) || RC=$?
if [[ $RC -eq 0 && "$OUT" == *'Attribution:    [MERGE-RECORD] merged-by automation aut_278status (note 71 by emma.phanes; #278)'* ]]; then
  pass '#278 mr-status surfaces the attribution line from the merge record'
else
  fail "#278 mr-status attribution got rc=$RC out=$OUT"
fi

# 7: an MR without an attribution record renders the explicit not-recorded line
#    (never a fabricated attribution).
api_get() {
  case "$1" in
    */repository/files/.gitlab-ci.yml/raw*) _API_STATUS=404; _API_RESPONSE='{"message":"404"}'; return 0 ;;
    */notes*) _API_STATUS=200; _API_RESPONSE='[{"id": 72, "system": false, "created_at": "2026-12-06T10:00:00Z", "author": {"username": "grace.phanes"}, "body": "Verdict: PASS at '"$REVIEWED_SHA"'"}]'; return 0 ;;
    */approvals) _API_STATUS=200; _API_RESPONSE='{"approvals_required":0,"approved_by":[{"user":{"username":"grace.phanes"},"approved_at":"'"$APPROVE_TS"'"},{"user":{"username":"felix.phanes"},"approved_at":"'"$APPROVE_TS"'"}]}'; return 0 ;;
    */changes) _API_STATUS=200; _API_RESPONSE='{"changes":[{"old_path":"scripts/tooling.sh","new_path":"scripts/tooling.sh"}]}'; return 0 ;;
    *) _API_STATUS=200; _API_RESPONSE="$status_attr_mr"; return 0 ;;
  esac
}
RC=0
OUT=$(cd "$TMPROOT" && cmd_mr_status oelite/test/project 999 2>&1) || RC=$?
if [[ $RC -eq 0 && "$OUT" == *'Attribution:    not recorded (no [MERGE-RECORD] merged-by note found; #278)'* ]]; then
  pass '#278 mr-status renders not-recorded when no merged-by note exists'
else
  fail "#278 mr-status not-recorded got rc=$RC out=$OUT"
fi
unset -f api_get api_post

print "\nTEST 42 (#165 AC-5): mr-status renders the recorded-approval axis, never 'approved' from approvals_required=0"
# SCRIPT_DIR is redefined to the wrapper's own directory by the sourced
# wrapper; the test's WRAPPER variable keeps the tests-relative path.
READINESS="${WRAPPER:h}/mr_readiness.py"
STMR=$(mktemp); STAP=$(mktemp)
print '{"iid":15,"state":"opened","title":"t","sha":"'"$REVIEWED_SHA"'","head_pipeline":{"id":1,"status":"success","sha":"'"$REVIEWED_SHA"'","created_at":"'"$PIPELINE_TS"'"}}' > "$STMR"
# The 0/0 incident shape: approvals_required=0 AND approved=true with no
# recorded approvals must render 'none (0 recorded)'.
print '{"approvals_required":0,"approved":true,"approved_by":[]}' > "$STAP"
OUT=$(python3 "$READINESS" status "$STMR" "$STAP" 2>&1)
if [[ "$OUT" == *'Approvals:       none (0 recorded)'* ]] && ! print -r -- "$OUT" | grep -qE 'Approvals:[[:space:]]+approved'; then
  pass "0/0 with approved:true renders 'none (0 recorded)', never approval 'approved'"
else
  fail "0/0 not rendered fail-closed (out=$OUT)"
fi
# A recorded approval older than the head pipeline is 'pending (0 exact-head)'.
print '{"approvals_required":0,"approved_by":[{"user":{"username":"grace.phanes"},"approved_at":"'"$STALE_TS"'"}]}' > "$STAP"
OUT=$(python3 "$READINESS" status "$STMR" "$STAP" 2>&1)
if [[ "$OUT" == *'Approvals:       pending (1 recorded, 0 exact-head)'* ]]; then
  pass "approval predating the head pipeline renders 'pending (1 recorded, 0 exact-head)'"
else
  fail "stale recorded approval not rendered pending (out=$OUT)"
fi
# A fresh independent approval renders 'recorded (1 recorded, 1 exact-head)'.
print '{"approvals_required":0,"approved_by":[{"user":{"username":"grace.phanes"},"approved_at":"'"$APPROVE_TS"'"}]}' > "$STAP"
OUT=$(python3 "$READINESS" status "$STMR" "$STAP" 2>&1)
if [[ "$OUT" == *'Approvals:       recorded (1 recorded, 1 exact-head)'* ]]; then
  pass "approval newer than the head pipeline renders 'recorded (1 recorded, 1 exact-head)'"
else
  fail "fresh recorded approval not rendered recorded (out=$OUT)"
fi
# #271: raw and exact-head counts differ (3 recorded, 2 exact-head) and the
# excluded approver is named with the reason — the summary must never claim
# 3 exact-head when the DEFICIT line counts 2.
print '{"approvals_required":0,"approved_by":[{"user":{"username":"grace.phanes"},"approved_at":"'"$APPROVE_TS"'"},{"user":{"username":"felix.phanes"},"approved_at":"'"$APPROVE_TS"'"},{"user":{"username":"olivia.phanes"},"approved_at":"'"$STALE_TS"'"}]}' > "$STAP"
OUT=$(python3 "$READINESS" status "$STMR" "$STAP" 2>&1)
if [[ "$OUT" == *'Approvals:       3 recorded, 2 exact-head'* ]] &&
   [[ "$OUT" == *'Excluded:        1 approval(s) not counted: olivia.phanes (recorded before head pipeline '* ]]; then
  pass "#271: summary separates 3 recorded from 2 exact-head and names olivia.phanes as excluded"
else
  fail "#271 raw/exact-head counts not separated or exclusion not named (out=$OUT)"
fi
# Without head-pipeline evidence the exact-head claim is unverifiable.
print '{"approvals_required":0,"approved_by":[{"user":{"username":"grace.phanes"},"approved_at":"'"$APPROVE_TS"'"}]}' > "$STAP"
print '{"iid":15,"state":"opened","title":"t","sha":"'"$REVIEWED_SHA"'"}' > "$STMR"
OUT=$(python3 "$READINESS" status "$STMR" "$STAP" 2>&1)
if [[ "$OUT" == *'Approvals:       unknown (1 recorded, exact-head unverifiable)'* ]]; then
  pass "missing head pipeline renders approval evidence 'unknown (exact-head unverifiable)'"
else
  fail "missing head pipeline not rendered unknown (out=$OUT)"
fi
rm -f "$STMR" "$STAP"

print "\nTEST 40 (#166/!182): shared api_call discards evidence on transport failure"
FAKE_BIN="$TMPROOT/fakebin"; mkdir -p "$FAKE_BIN"
cat > "$FAKE_BIN/curl" <<'EOF'
#!/bin/zsh
while [[ $# -gt 0 ]]; do
  case "$1" in
    -o) out="$2"; shift 2 ;;
    -D) hdr="$2"; shift 2 ;;
    -w|--header|--request|--data-binary) shift 2 ;;
    *) shift ;;
  esac
done
print 'HTTP/1.1 200 OK' > "$hdr"
print '{"state":"merged","sha":"deadbeef"}' > "$out"
print -n 200
exit 56
EOF
chmod +x "$FAKE_BIN/curl"
source "$WRAPPER" help >/dev/null
RC=0
_SAVED_PATH="$PATH"
PATH="$FAKE_BIN:$PATH"
api_get /projects/x/merge_requests/1 testpat || RC=$?
PATH="$_SAVED_PATH"
if [[ $RC -eq 56 && "$_API_STATUS" == 000 && -z "$_API_RESPONSE" ]]; then
  pass 'transport failure returns non-zero, forces status 000 and clears the body'
else
  fail "shared transport contract: rc=$RC status=$_API_STATUS response=${_API_RESPONSE}"
fi
get_pat() { print 'testpat'; }
RC=0
OUT=$(PATH="$FAKE_BIN:$PATH" cmd_approvals_set oelite/test/project ethan 2 --reset-approvals-on-push on 2>&1) || RC=$?
if [[ $RC -ne 0 && "$OUT" != *'[OK]'* ]] && ! print -r -- "$OUT" | grep -qE 'PRIVATE-TOKEN|testpat'; then
  pass 'adjacent approvals-set caller fails closed on transport failure without success claim'
else
  fail "approvals-set transport failure: rc=$RC out=$OUT"
fi

# ────────────────────────────────────────────────────────────────────
# TEST 42 (#169): a TRACKED .git-worktree-owner must not fail
#                 worktree-create, and must never be overwritten.
print "\nTEST 42 (#169): tracked .git-worktree-owner does not fail worktree-create"
OWNER_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/oelite-wrapper-owner.XXXXXX")"
OWNER_ROOT="${OWNER_ROOT:A}"
OWNER_ORIGIN="${OWNER_ROOT}-origin.git"
trap 'rm -rf "$TMPROOT" "$OWNER_ROOT" "$OWNER_ORIGIN"' EXIT
git init -q --bare "$OWNER_ORIGIN"
git -C "$OWNER_ROOT" init -q -b develop
git -C "$OWNER_ROOT" config user.email test@phanes.ltd
git -C "$OWNER_ROOT" config user.name Test
print -r -- '.oe-scope' > "$OWNER_ROOT/.gitignore"
print -r -- 'olivia' > "$OWNER_ROOT/.git-worktree-owner"
git -C "$OWNER_ROOT" add .gitignore .git-worktree-owner
git -C "$OWNER_ROOT" commit -q -m 'track stale owner metadata'
git -C "$OWNER_ROOT" remote add origin "$OWNER_ORIGIN"
git -C "$OWNER_ROOT" push -q origin develop

OWNER_WT="$OWNER_ROOT/.worktrees/ethan-4242"
RC=0
OWNER_OUT="$(cd "$OWNER_ROOT" && cmd_worktree_create ethan feature/tracked-owner --issue 4242 2>&1)" || RC=$?
if [[ $RC -eq 0 ]]; then
  pass 'worktree-create exits 0 with a tracked .git-worktree-owner'
else
  fail "worktree-create failed on tracked metadata (rc=$RC): $OWNER_OUT"
fi
if print -r -- "$OWNER_OUT" | grep -q '\[OK\] Worktree created'; then
  pass 'command reports success instead of [INCOMPLETE]'
else
  fail "expected '[OK] Worktree created'; got: $OWNER_OUT"
fi
if print -r -- "$OWNER_OUT" | grep -q '\.git-worktree-owner.*is tracked'; then
  pass 'warning names the tracked metadata path'
else
  fail "expected tracked-metadata warning; got: $OWNER_OUT"
fi
if [[ -f "$OWNER_WT/.git-worktree-owner" ]] &&
   [[ "$(cat "$OWNER_WT/.git-worktree-owner")" == 'olivia' ]]; then
  pass 'tracked .git-worktree-owner left unmodified'
else
  fail "tracked metadata missing or rewritten in $OWNER_WT"
fi
if [[ "$(git -C "$OWNER_WT" config --worktree --get user.email)" == 'ethan@phanes.ltd' ]]; then
  pass 'worktree-scoped owner identity recorded as ethan@phanes.ltd'
else
  fail "owner identity not recorded: $(git -C "$OWNER_WT" config --worktree --get user.email)"
fi
if [[ -f "$OWNER_WT/.oe-scope" ]] && grep -qx 'ISSUE=4242' "$OWNER_WT/.oe-scope"; then
  pass 'scope anchor written for the requested issue'
else
  fail "scope anchor missing or wrong at $OWNER_WT/.oe-scope"
fi
if [[ -z "$(git -C "$OWNER_ROOT" status --porcelain --untracked-files=no)" ]]; then
  pass 'worktree-create modified no tracked file'
else
  fail "tracked changes introduced: $(git -C "$OWNER_ROOT" status --porcelain --untracked-files=no)"
fi

# Owner resolution must prefer the authoritative git identity over the stale
# tracked metadata value ('olivia').
RC=0
OWNER_SHOW="$(cd "$OWNER_ROOT" && cmd_worktree_owner ethan-4242 2>&1)" || RC=$?
if [[ $RC -eq 0 ]] && print -r -- "$OWNER_SHOW" | grep -q 'ethan@phanes.ltd'; then
  pass 'worktree-owner reports the git identity, not the stale tracked value'
else
  fail "owner resolution used stale tracked metadata (rc=$RC): $OWNER_SHOW"
fi
RC=0
OWNER_STATUS="$(cd "$OWNER_ROOT" && cmd_status 2>&1)" || RC=$?
if [[ $RC -eq 0 ]] && ! print -r -- "$OWNER_STATUS" | grep -q 'olivia'; then
  pass 'status does not report the stale tracked owner'
else
  fail "status reported the stale owner (rc=$RC): $OWNER_STATUS"
fi

# Control: once the metadata path is untracked, the wrapper writes and
# verifies it exactly as before (no regression in the normal path).
# The first worktree-create installed the worktree guard hook into this fixture
# repo, so this fixture-only commit uses --no-verify (the hook would otherwise
# block a commit made from the fixture's main checkout).
git -C "$OWNER_ROOT" rm -q .git-worktree-owner
git -C "$OWNER_ROOT" commit -q --no-verify -m 'untrack owner metadata'
git -C "$OWNER_ROOT" push -q --no-verify origin develop
OWNER_WT2="$OWNER_ROOT/.worktrees/ethan-4243"
RC=0
OWNER_OUT2="$(cd "$OWNER_ROOT" && cmd_worktree_create ethan feature/untracked-owner --issue 4243 2>&1)" || RC=$?
if [[ $RC -eq 0 ]]; then
  pass 'untracked control: worktree-create exits 0'
else
  fail "untracked control failed (rc=$RC): $OWNER_OUT2"
fi
if print -r -- "$OWNER_OUT2" | grep -q '\.git-worktree-owner.*is tracked'; then
  fail 'untracked control emitted a tracked-metadata warning'
else
  pass 'untracked control: no tracked-metadata warning'
fi
if [[ -f "$OWNER_WT2/.git-worktree-owner" ]] &&
   [[ "$(cat "$OWNER_WT2/.git-worktree-owner")" == 'ethan' ]]; then
  pass 'untracked control: metadata file written with the requested owner'
else
  fail "untracked control: metadata not written at $OWNER_WT2/.git-worktree-owner"
fi

# ────────────────────────────────────────────────────────────────────
# #178: issue-update — amend an issue description (body) under the named
# agent's identity via the sanctioned single-issue PUT endpoint, verified
# by an independent read-back, failing closed on HTTP errors and
# malformed invocations. All offline: api_put/api_get/get_pat stubbed;
# no network, no real PATs, no Keychain reads. Endpoint/PAT captures use
# temp files because stub mutations do not survive $(...) subshells
# (see the #151/#113 comments above).
# ────────────────────────────────────────────────────────────────────
print "\nTEST 50 (#178): issue-update success binds the named agent's identity"
IU_DESC=$'## Goal\nAmended by issue-update with "quotes" and a \\ backslash'
IU_DESC_FILE="$TMPROOT/issue-update-desc.txt"
printf '%s' "$IU_DESC" > "$IU_DESC_FILE"
IU_JSON="$(python3 -c 'import json, sys; print(json.dumps({"iid": 919, "description": open(sys.argv[1]).read()}))' "$IU_DESC_FILE")"
IU_PUT_EP_FILE="$TMPROOT/iu-put-endpoint.txt"
IU_PUT_PAT_FILE="$TMPROOT/iu-put-pat.txt"
IU_PUT_DATA_FILE="$TMPROOT/iu-put-data.txt"
T50=$(mktemp)
api_put() { print -r -- "$1" > "$IU_PUT_EP_FILE"; print -r -- "$2" > "$IU_PUT_PAT_FILE"; print -r -- "$3" > "$IU_PUT_DATA_FILE"; _API_STATUS=200; _API_RESPONSE='{"iid":919}'; }
api_get() { _API_STATUS=200; _API_RESPONSE="$IU_JSON"; }
get_pat() {
  case "$1" in
    ethan) print 'iu-fixture-ethan-token' ;;
    grace) print 'iu-fixture-grace-token' ;;
    *) print 'iu-fixture-other-token' ;;
  esac
}
RC=0
cmd_issue_update oelite/x/y 919 ethan "$IU_DESC" >"$T50" 2>&1 || RC=$?
IU_OUT="$(<"$T50")"
if [[ ${RC:-0} -eq 0 && "$IU_OUT" == *'[OK] Issue #919 description updated by ethan (verified by read-back)'* ]]; then
  pass 'issue-update success path reports OK with read-back verification'
else
  fail "issue-update success path failed (rc=$RC): $IU_OUT"
fi
if [[ "$(cat "$IU_PUT_EP_FILE")" == '/projects/oelite%2Fx%2Fy/issues/919' ]]; then
  pass 'issue-update PUTs the sanctioned single-issue endpoint'
else
  fail "unexpected PUT endpoint: $(cat "$IU_PUT_EP_FILE")"
fi
IU_PUT_DESC="$(python3 -c 'import json, sys; print(json.loads(open(sys.argv[1]).read())["description"], end="")' "$IU_PUT_DATA_FILE")"
if [[ "$IU_PUT_DESC" == "$IU_DESC" ]]; then
  pass 'issue-update payload carries the description verbatim'
else
  fail "payload description mangled: $(cat "$IU_PUT_DATA_FILE")"
fi
IU_PUT_PAT="$(cat "$IU_PUT_PAT_FILE")"
if [[ "$IU_PUT_PAT" == 'iu-fixture-ethan-token' ]]; then
  pass 'issue-update binds the named agent identity (ethan PAT used)'
else
  fail "identity binding failed: PUT used PAT [$IU_PUT_PAT]"
fi
RC=0
cmd_issue_update oelite/x/y 919 grace "$IU_DESC" >"$T50" 2>&1 || RC=$?
IU_OUT="$(<"$T50")"
IU_PUT_PAT="$(cat "$IU_PUT_PAT_FILE")"
if [[ ${RC:-0} -eq 0 && "$IU_PUT_PAT" == 'iu-fixture-grace-token' ]]; then
  pass 'identity binding follows the agent argument (grace PAT used)'
else
  fail "identity binding for grace failed (rc=$RC, pat=$IU_PUT_PAT)"
fi
if [[ "$IU_OUT" != *'iu-fixture-'* && "$IU_OUT" != *'PRIVATE-TOKEN'* ]]; then
  pass 'issue-update output never prints PAT material'
else
  fail "PAT material leaked into output: $IU_OUT"
fi

print "\nTEST 51 (#178): issue-update read-back mismatch fails closed"
IU_MISMATCH_JSON='{"iid":919,"description":"drifted server-side body"}'
api_put() { print -r -- "$1" > "$IU_PUT_EP_FILE"; _API_STATUS=200; _API_RESPONSE='{"iid":919}'; }
api_get() { _API_STATUS=200; _API_RESPONSE="$IU_MISMATCH_JSON"; }
cmd_issue_update oelite/x/y 919 ethan "$IU_DESC" >"$T50" 2>&1 || RC=$?
IU_OUT="$(<"$T50")"
if [[ ${RC:-0} -ne 0 && "$IU_OUT" == *'read-back mismatch'* && "$IU_OUT" != *'[OK]'* ]]; then
  pass 'read-back mismatch refuses to claim success (fail closed)'
else
  fail "read-back mismatch did not fail closed (rc=$RC): $IU_OUT"
fi

print "\nTEST 52 (#178): issue-update read-back GET failure fails closed"
api_put() { _API_STATUS=200; _API_RESPONSE='{"iid":919}'; }
api_get() { _API_STATUS=500; _API_RESPONSE='{"message":"boom"}'; }
cmd_issue_update oelite/x/y 919 ethan "$IU_DESC" >"$T50" 2>&1 || RC=$?
IU_OUT="$(<"$T50")"
if [[ ${RC:-0} -ne 0 && "$IU_OUT" == *'read-back GET failed'* && "$IU_OUT" != *'[OK]'* ]]; then
  pass 'failed read-back GET refuses to claim success (fail closed)'
else
  fail "read-back GET failure did not fail closed (rc=$RC): $IU_OUT"
fi

print "\nTEST 53 (#178): issue-update PUT HTTP failure fails closed without read-back"
IU_GET_TOUCHED=0
api_put() { _API_STATUS=403; _API_RESPONSE='{"message":"403 Forbidden"}'; }
api_get() { IU_GET_TOUCHED=1; _API_STATUS=200; _API_RESPONSE="$IU_JSON"; }
cmd_issue_update oelite/x/y 919 ethan "$IU_DESC" >"$T50" 2>&1 || RC=$?
IU_OUT="$(<"$T50")"
if [[ ${RC:-0} -ne 0 && "$IU_OUT" == *"Failed to update issue #919 description (HTTP 403)"* && $IU_GET_TOUCHED -eq 0 ]]; then
  pass 'HTTP 403 fails closed with a diagnostic and skips the read-back'
else
  fail "HTTP failure path wrong (rc=$RC, get=$IU_GET_TOUCHED): $IU_OUT"
fi

print "\nTEST 53b (#178): issue-update transport failure (HTTP 000) fails closed"
api_put() { _API_STATUS=000; _API_RESPONSE=''; return 1; }
cmd_issue_update oelite/x/y 919 ethan "$IU_DESC" >"$T50" 2>&1 || RC=$?
IU_OUT="$(<"$T50")"
if [[ ${RC:-0} -ne 0 && "$IU_OUT" == *"HTTP 000"* ]]; then
  pass 'transport failure fails closed with an HTTP 000 diagnostic'
else
  fail "transport failure not handled (rc=$RC): $IU_OUT"
fi

print "\nTEST 54 (#178): issue-update malformed invocations mutate nothing"
print -r -- 'CLEAN' > "$IU_PUT_EP_FILE"
api_put() { print -r -- 'MUTATED' > "$IU_PUT_EP_FILE"; _API_STATUS=200; _API_RESPONSE='{}'; }
api_get() { IU_GET_TOUCHED=1; _API_STATUS=200; _API_RESPONSE="$IU_JSON"; }
cmd_issue_update "" 919 ethan "body" >"$T50" 2>&1 || RC=$?
IU_OUT="$(<"$T50")"
if [[ ${RC:-0} -ne 0 && "$IU_OUT" == *'project path required'* ]]; then
  pass 'missing project path rejected with a diagnostic'
else
  fail "missing project path not rejected (rc=$RC): $IU_OUT"
fi
cmd_issue_update oelite/x/y "" ethan "body" >"$T50" 2>&1 || RC=$?
IU_OUT="$(<"$T50")"
if [[ ${RC:-0} -ne 0 && "$IU_OUT" == *'issue IID required'* ]]; then
  pass 'missing issue IID rejected with a diagnostic'
else
  fail "missing issue IID not rejected (rc=$RC): $IU_OUT"
fi
cmd_issue_update oelite/x/y 919 ethan "" >"$T50" 2>&1 || RC=$?
IU_OUT="$(<"$T50")"
if [[ ${RC:-0} -ne 0 && "$IU_OUT" == *'description required'* ]]; then
  pass 'missing description rejected with a diagnostic'
else
  fail "missing description not rejected (rc=$RC): $IU_OUT"
fi
cmd_issue_update oelite/x/y 919 nobody "body" >"$T50" 2>&1 || RC=$?
IU_OUT="$(<"$T50")"
if [[ ${RC:-0} -ne 0 && "$IU_OUT" == *'Unknown agent: nobody'* ]]; then
  pass 'unknown agent rejected by validate_agent'
else
  fail "unknown agent not rejected (rc=$RC): $IU_OUT"
fi
cmd_issue_update oelite/x/y 919 ethan "body" extra >"$T50" 2>&1 || RC=$?
IU_OUT="$(<"$T50")"
if [[ ${RC:-0} -ne 0 && "$IU_OUT" == *"unexpected argument 'extra'"* ]]; then
  pass 'unexpected extra argument rejected with usage diagnostic'
else
  fail "extra argument not rejected (rc=$RC): $IU_OUT"
fi
if [[ "$(cat "$IU_PUT_EP_FILE")" == 'CLEAN' ]]; then
  pass 'no malformed invocation reached the API'
else
  fail 'a malformed invocation mutated the API stub'
fi
rm -f "$T50"

# ────────────────────────────────────────────────────────────────────
# #237: issue-update --title — additive title support on the #178 verb.
# The legacy positional form stays description-only (a title-first positional
# would silently reinterpret every existing call), so title changes travel as
# --title. Pinned here, anchored on the failure mode a reviewer would miss:
# an empty --title must PRESERVE the title (never send an empty/absent title
# key), and a preserved description must be VERIFIED unchanged rather than
# assumed. All offline: api_put/api_get/get_pat stubbed; calls are made
# directly (not inside $(...)) so the stub GET counter survives.
# ────────────────────────────────────────────────────────────────────
print "\nTEST 54b (#237): issue-update --title preserves omitted fields"
IU2_PUT_DATA="$TMPROOT/iu2-put-data.txt"
IU2_PUT_CALLS="$TMPROOT/iu2-put-calls.txt"
IU2_GET_N=0
IU2_OLD_TITLE='Original closure title'
IU2_OLD_BODY=$'## Goal\noriginal body with "quotes"'
iu2_json() { python3 -c 'import json,sys; print(json.dumps({"iid":919,"title":sys.argv[1],"description":sys.argv[2]}))' "$1" "$2"; }
iu2_reset() { : > "$IU2_PUT_CALLS"; : > "$IU2_PUT_DATA"; IU2_GET_N=0; }
iu2_payload_has() { python3 -c 'import json,sys
try:
    d = json.loads(open(sys.argv[1]).read() or "{}")
except ValueError:
    sys.exit(2)
print("yes" if sys.argv[2] in d else "no")' "$IU2_PUT_DATA" "$1"; }
iu2_payload_value() { python3 -c 'import json,sys
d = json.loads(open(sys.argv[1]).read() or "{}")
sys.stdout.write(d.get(sys.argv[2], ""))' "$IU2_PUT_DATA" "$1"; }
get_pat() { print "iu2-fixture-token"; }
api_put() { print -r -- "PUT $1" >> "$IU2_PUT_CALLS"; print -r -- "$3" > "$IU2_PUT_DATA"; _API_STATUS=200; _API_RESPONSE='{"iid":919}'; }

# (a) Empty --title with a description: the title key MUST be absent.
iu2_reset
api_get() { IU2_GET_N=$((IU2_GET_N + 1)); _API_STATUS=200; _API_RESPONSE="$(iu2_json "$IU2_OLD_TITLE" "amended body #237")"; }
T=$(mktemp)
RC=0; cmd_issue_update oelite/x/y 919 ethan "amended body #237" --title "" >"$T" 2>&1 || RC=$?
IU2_OUT="$(<"$T")"
if [[ $RC -eq 0 && "$(iu2_payload_has title)" == "no" && "$(iu2_payload_value description)" == "amended body #237" ]]; then
  pass 'empty --title sends no title key (title preserved, never cleared)'
else
  fail "empty --title changed the payload (rc=$RC): $(cat "$IU2_PUT_DATA")"
fi
if [[ "$IU2_OUT" == *'[OK] Issue #919 description updated by ethan (verified by read-back)'* &&
      "$IU2_OUT" == *"Preserved: title"* && "$IU2_OUT" == *"Title:     $IU2_OLD_TITLE"* ]]; then
  pass 'legacy OK line kept; output names the preserved field and resulting title'
else
  fail "legacy output contract drifted: $IU2_OUT"
fi

# (b) Title only: description key MUST be absent and the read-back must show
#     the preserved description unchanged from the pre-read.
iu2_reset
api_get() {
  IU2_GET_N=$((IU2_GET_N + 1))
  _API_STATUS=200
  if (( IU2_GET_N == 1 )); then
    _API_RESPONSE="$(iu2_json "$IU2_OLD_TITLE" "$IU2_OLD_BODY")"
  else
    _API_RESPONSE="$(iu2_json 'Corrected closure title' "$IU2_OLD_BODY")"
  fi
}
RC=0; cmd_issue_update oelite/x/y 919 ethan --title "Corrected closure title" >"$T" 2>&1 || RC=$?
IU2_OUT="$(<"$T")"
if [[ $RC -eq 0 && "$(iu2_payload_has description)" == "no" && "$(iu2_payload_value title)" == 'Corrected closure title' ]]; then
  pass '--title only sends the title key (description preserved, never cleared)'
else
  fail "title-only payload wrong (rc=$RC): $(cat "$IU2_PUT_DATA")"
fi
if [[ "$IU2_OUT" == *'[OK] Issue #919 title updated by ethan (verified by read-back)'* &&
      "$IU2_OUT" == *'Preserved: description (verified unchanged)'* &&
      "$IU2_OUT" == *'Title:     Corrected closure title'* ]]; then
  pass 'title-only output names the verified-preserved description and resulting title'
else
  fail "title-only output wrong: $IU2_OUT"
fi
if [[ $IU2_GET_N -eq 2 && "$(grep -c '^PUT ' "$IU2_PUT_CALLS" 2>/dev/null || print 0)" == "1" ]]; then
  pass 'title-only performs one pre-read, one PUT, one read-back'
else
  fail "title-only request sequence wrong (gets=$IU2_GET_N, puts=$(wc -l < "$IU2_PUT_CALLS"))"
fi

# (c) Both fields replaced.
iu2_reset
api_get() {
  IU2_GET_N=$((IU2_GET_N + 1))
  _API_STATUS=200
  if (( IU2_GET_N == 1 )); then
    _API_RESPONSE="$(iu2_json "$IU2_OLD_TITLE" "$IU2_OLD_BODY")"
  else
    _API_RESPONSE="$(iu2_json 'Corrected closure title' 'corrected body')"
  fi
}
RC=0; cmd_issue_update oelite/x/y 919 ethan "corrected body" --title "Corrected closure title" >"$T" 2>&1 || RC=$?
IU2_OUT="$(<"$T")"
if [[ $RC -eq 0 && "$(iu2_payload_value title)" == 'Corrected closure title' &&
      "$(iu2_payload_value description)" == 'corrected body' ]]; then
  pass 'title+description sends both fields'
else
  fail "both-fields payload wrong (rc=$RC): $(cat "$IU2_PUT_DATA")"
fi
if [[ "$IU2_OUT" == *'title and description updated by ethan (verified by read-back)'* &&
      "$IU2_OUT" == *'Replaced:  title, description'* ]]; then
  pass 'both-fields output names both replaced fields'
else
  fail "both-fields output wrong: $IU2_OUT"
fi

# (d) Nothing to update: empty --title without a description mutates nothing.
iu2_reset
api_get() { IU2_GET_N=$((IU2_GET_N + 1)); _API_STATUS=200; _API_RESPONSE="$(iu2_json "$IU2_OLD_TITLE" "$IU2_OLD_BODY")"; }
RC=0; cmd_issue_update oelite/x/y 919 ethan --title "" >"$T" 2>&1 || RC=$?
IU2_OUT="$(<"$T")"
if [[ $RC -ne 0 && "$IU2_OUT" == *'nothing to update'* && $IU2_GET_N -eq 0 &&
      ! -s "$IU2_PUT_CALLS" ]]; then
  pass 'empty --title with no description refused before any API call (fail closed)'
else
  fail "empty update not refused (rc=$RC, gets=$IU2_GET_N): $IU2_OUT"
fi
RC=0; cmd_issue_update oelite/x/y 919 ethan --title >"$T" 2>&1 || RC=$?
IU2_OUT="$(<"$T")"
if [[ $RC -ne 0 && "$IU2_OUT" == *'--title requires a value'* && ! -s "$IU2_PUT_CALLS" ]]; then
  pass 'dangling --title refused with a usage diagnostic'
else
  fail "dangling --title not refused (rc=$RC): $IU2_OUT"
fi

# (e) Title read-back mismatch fails closed.
iu2_reset
api_get() {
  IU2_GET_N=$((IU2_GET_N + 1))
  _API_STATUS=200
  if (( IU2_GET_N == 1 )); then
    _API_RESPONSE="$(iu2_json "$IU2_OLD_TITLE" "$IU2_OLD_BODY")"
  else
    _API_RESPONSE="$(iu2_json 'server drifted the title' "$IU2_OLD_BODY")"
  fi
}
RC=0; cmd_issue_update oelite/x/y 919 ethan --title "Corrected closure title" >"$T" 2>&1 || RC=$?
IU2_OUT="$(<"$T")"
if [[ $RC -ne 0 && "$IU2_OUT" == *'read-back mismatch — the persisted title'* && "$IU2_OUT" != *'[OK]'* ]]; then
  pass 'title read-back mismatch refuses to claim success (fail closed)'
else
  fail "title mismatch not fail-closed (rc=$RC): $IU2_OUT"
fi

# (f) Pre-read failure refuses BEFORE the PUT (no blind title overwrite).
iu2_reset
api_get() { IU2_GET_N=$((IU2_GET_N + 1)); _API_STATUS=500; _API_RESPONSE='{"message":"boom"}'; }
RC=0; cmd_issue_update oelite/x/y 919 ethan --title "Corrected closure title" >"$T" 2>&1 || RC=$?
IU2_OUT="$(<"$T")"
if [[ $RC -ne 0 && "$IU2_OUT" == *'could not read the current issue before a title change'* &&
      ! -s "$IU2_PUT_CALLS" ]]; then
  pass 'failed pre-read refuses before any write (fail closed)'
else
  fail "pre-read failure not fail-closed (rc=$RC, puts=$(wc -l < "$IU2_PUT_CALLS" 2>/dev/null || print 0)): $IU2_OUT"
fi

# (g) A preserved field that drifts server-side is a mismatch, not a success.
iu2_reset
api_get() {
  IU2_GET_N=$((IU2_GET_N + 1))
  _API_STATUS=200
  if (( IU2_GET_N == 1 )); then
    _API_RESPONSE="$(iu2_json "$IU2_OLD_TITLE" "$IU2_OLD_BODY")"
  else
    _API_RESPONSE="$(iu2_json 'Corrected closure title' 'body was silently dropped')"
  fi
}
RC=0; cmd_issue_update oelite/x/y 919 ethan --title "Corrected closure title" >"$T" 2>&1 || RC=$?
IU2_OUT="$(<"$T")"
if [[ $RC -ne 0 && "$IU2_OUT" == *'no description was sent but the persisted description changed'* &&
      "$IU2_OUT" != *'[OK]'* ]]; then
  pass 'preserved-description drift fails closed instead of claiming success'
else
  fail "preserved drift not detected (rc=$RC): $IU2_OUT"
fi

# (h) A body that starts with '---' is still a description (front-matter is a
#     real issue-body shape), not an unknown option.
iu2_reset
api_get() { IU2_GET_N=$((IU2_GET_N + 1)); _API_STATUS=200; _API_RESPONSE="$(iu2_json "$IU2_OLD_TITLE" $'---\nkey: value\n---')"; }
RC=0; cmd_issue_update oelite/x/y 919 ethan $'---\nkey: value\n---' >"$T" 2>&1 || RC=$?
if [[ $RC -eq 0 && "$(iu2_payload_value description)" == $'---\nkey: value\n---' ]]; then
  pass 'leading --- body is accepted as a description (no option misparse)'
else
  fail "front-matter body rejected or mangled (rc=$RC): $(cat "$IU2_PUT_DATA")"
fi
rm -f "$T"

print "\nTEST 55 (#224): mr-commits merges pages and fails closed on truncated/malformed evidence"

# Stub API transport: serve canned commit pages keyed by the page query param.
mk_commits_page() {
  python3 -c 'import json,sys
n=int(sys.argv[1]); s=int(sys.argv[2])
print(json.dumps([{"id":"%040x"%(i+1),"short_id":"%010x"%(i+1),"title":"fixture commit %d"%(i+1),"message":"fixture commit %d"%(i+1)} for i in range(s,s+n)]))' "$1" "$2"
}
MR_PAGE_JSON=""
MR_PAGES_SEEN=""
MC_PAGE1="$(mk_commits_page 2 0)"
MC_PAGE2="$(mk_commits_page 1 2)"
# Command substitution runs the wrapper in a subshell, so page traces go to a
# file rather than shell variables (which would not escape the subshell).
MR_TRACE="$TMPROOT/mr-commits-trace.txt"
: > "$MR_TRACE"
api_get() {
  local page
  print -r -- "$1" >> "$MR_TRACE"
  page=$(print -r -- "$1" | sed -n 's/.*[?&]page=\([0-9]*\).*/\1/p')
  _API_STATUS=200
  case "$page" in
    1) _API_RESPONSE="$MC_PAGE1" ;;
    2) _API_RESPONSE="$MC_PAGE2" ;;
    *) _API_RESPONSE='[]' ;;
  esac
}
get_pat() { print -r -- 'offline-fixture'; }

RC=0
MC_OUT="$(cmd_mr_commits oelite/x/y 7 --raw 2>&1)" || RC=$?
MC_PAGES_SEEN="$(sed -n 's/.*[?&]page=\([0-9]*\).*/\1/p' "$MR_TRACE" | tr '\n' ' ')"
MC_LAST_URL="$(tail -1 "$MR_TRACE")"
MC_TOTAL=$(print -r -- "$MC_OUT" | python3 -c 'import json,sys
try: print(len(json.load(sys.stdin)))
except Exception: print(-1)' 2>/dev/null)
if [[ $RC -eq 0 && "$MC_TOTAL" == 3 && "$MC_PAGES_SEEN" == "1 2 3 " ]]; then
  pass 'multi-page commit read merges 3 commits from 2 pages'
else
  fail "multi-page merge wrong (rc=$RC, total=$MC_TOTAL, pages='$MC_PAGES_SEEN'): $MC_OUT"
fi
if [[ "$MC_LAST_URL" == *"per_page=100"* ]]; then
  pass 'commit request uses the bounded page size'
else
  fail "commit request did not ask for the bounded page size: $MC_LAST_URL"
fi

RC=0
MC_TABLE="$(cmd_mr_commits oelite/x/y 7 2>&1)" || RC=$?
if [[ $RC -eq 0 && "$MC_TABLE" == *"total: 3"* && "$MC_TABLE" == *"fixture commit 1"* ]]; then
  pass 'human table reports the merged commit count'
else
  fail "human table wrong (rc=$RC): $MC_TABLE"
fi

RC=0
cmd_mr_commits oelite/x/y 7 --bogus >/dev/null 2>&1 || RC=$?
if [[ $RC -ne 0 ]]; then
  pass 'unknown option rejected'
else
  fail 'unknown option was accepted'
fi

# Overflow: 10 full pages (100 commits each) is truncated evidence and must
# fail closed rather than return a partial list the scanner would call clean.
MC_FULL="$(mk_commits_page 100 0)"
api_get() { _API_STATUS=200; _API_RESPONSE="$MC_FULL"; }
RC=0
MC_OUT="$(cmd_mr_commits oelite/x/y 7 --raw 2>&1)" || RC=$?
if [[ $RC -ne 0 && "$MC_OUT" == *'exceeded the 10-page bound'* ]]; then
  pass 'page-bound overflow fails closed with a diagnostic'
else
  fail "overflow did not fail closed (rc=$RC): $MC_OUT"
fi

# Malformed page: an unparseable response must never be treated as an empty
# page (that would silently drop commits from the scan).
api_get() { _API_STATUS=200; _API_RESPONSE='not-json'; }
RC=0
MC_OUT="$(cmd_mr_commits oelite/x/y 7 --raw 2>&1)" || RC=$?
if [[ $RC -ne 0 && "$MC_OUT" == *'Unparseable commit page'* ]]; then
  pass 'malformed page fails closed'
else
  fail "malformed page not rejected (rc=$RC): $MC_OUT"
fi

api_get() { _API_STATUS=404; _API_RESPONSE='{"message":"404 Not found"}'; }
RC=0
MC_OUT="$(cmd_mr_commits oelite/x/y 7 --raw 2>&1)" || RC=$?
if [[ $RC -ne 0 && "$MC_OUT" == *'HTTP 404'* && "$MC_OUT" == *'failing closed'* ]]; then
  pass 'HTTP failure fails closed with the status named'
else
  fail "HTTP failure path wrong (rc=$RC): $MC_OUT"
fi

# The scanner's own end-to-end suite (git-range / description surfaces).
print "\nTEST 56 (#224): closing-keyword scanner end-to-end suite"
# $0 is this harness; do not rely on SCRIPT_DIR (sourcing the wrapper rebinds it).
SCAN_SUITE="${0:A:h}/test-closing-keyword-scanner.sh"
RC=0
SCAN_SUITE_OUT="$(zsh "$SCAN_SUITE" 2>&1)" || RC=$?
if [[ $RC -eq 0 && "$SCAN_SUITE_OUT" == *"ALL TESTS PASSED"* ]]; then
  pass 'closing-keyword scanner suite passes (positive, negative, description-only)'
else
  fail "scanner suite failed (rc=$RC): $SCAN_SUITE_OUT"
fi

print "\nTEST 57 (#230): issue-audit authoritative linkage, pagination, message precision"

# Open issues: #10 ref-linked, #11 Done-label, #12 close-linked, #13 refs + prose fix.
AUDIT_OPEN_ISSUES='[{"iid":10,"title":"Ten","labels":[]},{"iid":11,"title":"Eleven","labels":["Done"]},{"iid":12,"title":"Twelve","labels":[]},{"iid":13,"title":"Thirteen","labels":[]}]'
# Page 1: exactly 100 filler merged MRs with NO link to an open issue (forces a 2nd page).
AUDIT_MRS_PAGE1="$(python3 -c 'import json
print(json.dumps([{"iid": n, "title": "chore: filler %d" % n, "description": "", "source_branch": "feature/chore-abc"} for n in range(1, 101)]))')"
# Page 2: the only linking MRs. #12 is a real closing keyword (authoritative
# closes_issues); #10 and #13 are explicit Refs. #13 also carries a prose "fix"
# that must NOT be mistaken for a close relation.
AUDIT_MRS_PAGE2='[{"iid":9001,"title":"work on ten","description":"Refs #10","source_branch":"feature/ten-work"},{"iid":9002,"title":"twelve done","description":"Closes #12","source_branch":"feature/twelve"},{"iid":9003,"title":"thirteen notes","description":"Refs #13. The fix is described below.","source_branch":"feature/thirteen"}]'
AUDIT_CLOSES_9002='[{"iid":12}]'
AUDIT_CLOSES_CALLS="$TMPROOT/audit-closes-calls.txt"
: > "$AUDIT_CLOSES_CALLS"

api_get() {
  _API_HEADERS=""
  case "${1:-}" in
    *closes_issues*)
      print -r -- "$1" >> "$AUDIT_CLOSES_CALLS"
      _API_STATUS=200; _API_RESPONSE="$AUDIT_CLOSES_9002" ;;
    *issues*page=1)
      _API_STATUS=200; _API_RESPONSE="$AUDIT_OPEN_ISSUES" ;;
    *merge_requests*state=merged*page=1)
      _API_STATUS=200; _API_RESPONSE="$AUDIT_MRS_PAGE1" ;;
    *merge_requests*state=merged*page=2)
      _API_STATUS=200; _API_RESPONSE="$AUDIT_MRS_PAGE2" ;;
    *merge_requests*state=opened*page=1)
      _API_STATUS=200; _API_RESPONSE='[]' ;;
    *)
      _API_STATUS=404; _API_RESPONSE='{}' ;;
  esac
}

RC=0
AUDIT_OUT="$(cmd_issue_audit oelite/x/y 2>&1)" || RC=$?

if [[ ${RC:-0} -eq 0 ]]; then
  pass 'issue-audit completes successfully against the paginated fixture'
else
  fail "issue-audit failed (rc=$RC): $AUDIT_OUT"
fi
if [[ "$AUDIT_OUT" == *'Merged MRs: 103 (complete; 2 page(s))'* ]]; then
  pass 'merged-MR scan paginates to completion (103 MRs across 2 pages)'
else
  fail "merged-MR pagination/completeness line wrong: $AUDIT_OUT"
fi
if [[ "$AUDIT_OUT" == *'!9001'* && "$AUDIT_OUT" == *'!9003'* && "$AUDIT_OUT" == *'!9002'* ]]; then
  pass 'page-2 MRs are scanned (issue only present beyond the first 100 MRs)'
else
  fail "page-2 linkage was missed (pagination broken): $AUDIT_OUT"
fi
if [[ "$AUDIT_OUT" == *'[ACTION] 1 issue(s) CLOSED BY a merged MR'* && "$AUDIT_OUT" == *'Twelve'* ]]; then
  pass 'authoritative closes_issues flags the close-linked open issue'
else
  fail "authoritative close linkage not reported: $AUDIT_OUT"
fi
if [[ "$AUDIT_OUT" == *'authoritative, 1 MR(s) cross-checked'* ]]; then
  pass 'only closing-keyword MRs are cross-checked via closes_issues'
else
  fail "closes_issues cross-check scope wrong: $AUDIT_OUT"
fi
if [[ "$(wc -l < "$AUDIT_CLOSES_CALLS" | tr -d ' ')" == '1' && "$(cat "$AUDIT_CLOSES_CALLS")" == *'/merge_requests/9002/closes_issues'* ]]; then
  pass 'prose "fix" near a reference is NOT treated as a close (no extra closes_issues call)'
else
  fail "prose fix induced a false closes_issues call: $(cat "$AUDIT_CLOSES_CALLS")"
fi
if [[ "$AUDIT_OUT" == *'[REVIEW] 2 issue(s) REFERENCE-linked'* && "$AUDIT_OUT" == *'Ten'* && "$AUDIT_OUT" == *'Thirteen'* ]]; then
  pass 'Refs/branch-only linkage is reported under REVIEW, not as a close'
else
  fail "reference linkage mislabeled: $AUDIT_OUT"
fi
if [[ "$AUDIT_OUT" == *'with Done label but still OPEN'* && "$AUDIT_OUT" == *'Eleven'* ]]; then
  pass 'Done-label-but-open branch is preserved and keyword-independent'
else
  fail "Done-label branch missing: $AUDIT_OUT"
fi
if [[ "$AUDIT_OUT" != *'all linked MRs have their issues closed'* && "$AUDIT_OUT" == *'no per_page window'* && "$AUDIT_OUT" == *'2 issue(s) should be closed now'* ]]; then
  pass 'message states exactly what was checked; no overstated all-clear'
else
  fail "message precision regression: $AUDIT_OUT"
fi

# ── #230 defect-1 pins: authoritative closes_issues EXTENDS the text scan ──

# Case 1: comma-form "Closes #1, #2" (GitLab's documented multi-close syntax),
# both issues open. Both must be reported under [ACTION], not just the first.
AUDIT_OPEN_ISSUES_DF1='[{"iid":1,"title":"One","labels":[]},{"iid":2,"title":"Two","labels":[]}]'
AUDIT_MRS_DF1='[{"iid":7001,"title":"comma close","description":"Closes #1, #2","source_branch":"feature/comma"}]'
AUDIT_CLOSES_DF1='[{"iid":1},{"iid":2}]'
AUDIT_CLOSES_CALLS_DF1="$TMPROOT/audit-closes-df1.txt"; : > "$AUDIT_CLOSES_CALLS_DF1"
api_get() {
  _API_HEADERS=""
  case "${1:-}" in
    *closes_issues*)
      print -r -- "$1" >> "$AUDIT_CLOSES_CALLS_DF1"
      _API_STATUS=200; _API_RESPONSE="$AUDIT_CLOSES_DF1" ;;
    *issues*page=1)
      _API_STATUS=200; _API_RESPONSE="$AUDIT_OPEN_ISSUES_DF1" ;;
    *merge_requests*state=merged*page=1)
      _API_STATUS=200; _API_RESPONSE="$AUDIT_MRS_DF1" ;;
    *merge_requests*state=opened*page=1)
      _API_STATUS=200; _API_RESPONSE='[]' ;;
    *)
      _API_STATUS=404; _API_RESPONSE='{}' ;;
  esac
}
RC=0
AUDIT_OUT_DF1="$(cmd_issue_audit oelite/x/y 2>&1)" || RC=$?
if [[ ${RC:-0} -eq 0 && "$AUDIT_OUT_DF1" == *'[ACTION] 2 issue(s) CLOSED BY a merged MR'* && "$AUDIT_OUT_DF1" == *'One'* && "$AUDIT_OUT_DF1" == *'Two'* ]]; then
  pass 'comma-form "Closes #1, #2": both open issues reported (authoritative extends text scan)'
else
  fail "comma-form both-open not both reported (rc=$RC): $AUDIT_OUT_DF1"
fi

# Case 2: same comma form, but #1 is already closed (#2 open). The open issue
# must still be reported; the MR is still a candidate because of the closing kw.
AUDIT_OPEN_ISSUES_DF2='[{"iid":2,"title":"Two","labels":[]}]'
AUDIT_MRS_DF2='[{"iid":7002,"title":"comma close","description":"Closes #1, #2","source_branch":"feature/comma"}]'
AUDIT_CLOSES_DF2='[{"iid":1},{"iid":2}]'
AUDIT_CLOSES_CALLS_DF2="$TMPROOT/audit-closes-df2.txt"; : > "$AUDIT_CLOSES_CALLS_DF2"
api_get() {
  _API_HEADERS=""
  case "${1:-}" in
    *closes_issues*)
      print -r -- "$1" >> "$AUDIT_CLOSES_CALLS_DF2"
      _API_STATUS=200; _API_RESPONSE="$AUDIT_CLOSES_DF2" ;;
    *issues*page=1)
      _API_STATUS=200; _API_RESPONSE="$AUDIT_OPEN_ISSUES_DF2" ;;
    *merge_requests*state=merged*page=1)
      _API_STATUS=200; _API_RESPONSE="$AUDIT_MRS_DF2" ;;
    *merge_requests*state=opened*page=1)
      _API_STATUS=200; _API_RESPONSE='[]' ;;
    *)
      _API_STATUS=404; _API_RESPONSE='{}' ;;
  esac
}
RC=0
AUDIT_OUT_DF2="$(cmd_issue_audit oelite/x/y 2>&1)" || RC=$?
if [[ ${RC:-0} -eq 0 && "$AUDIT_OUT_DF2" == *'[ACTION] 1 issue(s) CLOSED BY a merged MR'* && "$AUDIT_OUT_DF2" == *'Two'* && "$AUDIT_OUT_DF2" != *'One'* ]]; then
  pass 'comma-form with one closed: open issue still reported (authoritative extends)'
else
  fail "comma-form one-closed case wrong (rc=$RC): $AUDIT_OUT_DF2"
fi

# ── #230 defect-2 pin: fetch failure propagates an accurate status + non-zero rc ──
api_get() {
  _API_HEADERS=""
  _API_STATUS=404
  _API_RESPONSE='{"message":"404 Not found"}'
}
RC=0
AUDIT_OUT_DF3="$(cmd_issue_audit oelite/x/y 2>&1)" || RC=$?
if [[ ${RC:-0} -ne 0 && "$AUDIT_OUT_DF3" == *'Failed to fetch open issues (HTTP 404)'* && "$AUDIT_OUT_DF3" != *'AUDIT_FETCH_ERROR'* && "$AUDIT_OUT_DF3" != *'(HTTP unknown)'* ]]; then
  pass 'fetch failure: accurate HTTP status in message, non-zero rc, no partial report'
else
  fail "fetch-failure propagation broken (rc=$RC): $AUDIT_OUT_DF3"
fi

# ── #244: partially-delivered bucket + verbatim closing evidence ──
# Issue #20 is linked to one MERGED ref MR (!8001) and one still-OPEN MR (!9005):
# it must appear under [PARTIAL] (merged + open shown), NOT as closeable/review-only.
AUDIT_OPEN_ISSUES_244='[{"iid":20,"title":"Twenty","labels":[]}]'
AUDIT_MRS_244='[{"iid":8001,"title":"part one","description":"Refs #20","source_branch":"feature/twenty-a"}]'
AUDIT_OPEN_MRS_244='[{"iid":9005,"title":"part two","description":"Refs #20","source_branch":"feature/twenty-b"}]'
AUDIT_CLOSES_CALLS_244="$TMPROOT/audit-closes-244.txt"; : > "$AUDIT_CLOSES_CALLS_244"
api_get() {
  _API_HEADERS=""
  case "${1:-}" in
    *closes_issues*)
      print -r -- "$1" >> "$AUDIT_CLOSES_CALLS_244"
      _API_STATUS=200; _API_RESPONSE='[]' ;;
    *issues*page=1)
      _API_STATUS=200; _API_RESPONSE="$AUDIT_OPEN_ISSUES_244" ;;
    *merge_requests*state=merged*page=1)
      _API_STATUS=200; _API_RESPONSE="$AUDIT_MRS_244" ;;
    *merge_requests*state=opened*page=1)
      _API_STATUS=200; _API_RESPONSE="$AUDIT_OPEN_MRS_244" ;;
    *)
      _API_STATUS=200; _API_RESPONSE='[]' ;;
  esac
}
RC=0
AUDIT_OUT_244="$(cmd_issue_audit oelite/x/y 2>&1)" || RC=$?
if [[ ${RC:-0} -eq 0 && "$AUDIT_OUT_244" == *'[PARTIAL] 1 issue(s) PARTIALLY delivered'* && "$AUDIT_OUT_244" == *'Twenty'* && "$AUDIT_OUT_244" == *'!8001'* && "$AUDIT_OUT_244" == *'!9005'* ]]; then
  pass '#244 partially-delivered bucket shows merged and still-open MRs'
else
  fail "#244 partial bucket wrong (rc=$RC): $AUDIT_OUT_244"
fi
if [[ "$AUDIT_OUT_244" != *'[ACTION] 1 issue(s) CLOSED BY a merged MR'* && "$AUDIT_OUT_244" != *'[REVIEW]'* ]]; then
  pass '#244 partial issue is NOT reported as closeable or review-only'
else
  fail "#244 partial issue mis-bucketed: $AUDIT_OUT_244"
fi
if [[ "$AUDIT_OUT_244" == *'Open MRs: 1 (complete; 1 page(s))'* ]]; then
  pass '#244 open-MR scan is paginated and its count reported'
else
  fail "#244 open-MR count line wrong: $AUDIT_OUT_244"
fi

unset -f api_put api_get get_pat 2>/dev/null || true

# ────────────────────────────────────────────────────────────────────
print "\nTEST 58 (#220): feature-branch upstream and push policy fail closed"
# The #220 incident: a feature branch tracking develop plus an ambient
# push.default=tracking routed bare `git push` (and even `git push -u origin
# <branch>` on a local-tracking upstream) to the protected develop branch.
# Pins:
#   1. worktree-create leaves a NEW feature branch with NO upstream at all
#      (never origin/develop), even with branch.autoSetupMerge=always.
#   2. The worktree-scoped push.default=nothing overrides an ambient
#      push.default=tracking; the repository-level config is untouched.
#   3. A bare `git push` in the worktree fails closed; develop is unchanged.
#   4. The documented explicit flow (`git push origin <branch>`) still works.
#   5. A poisoned local-tracking upstream (what `git worktree add -b` records
#      under autoSetupMerge=always) is re-pointed by -u to origin/<branch>,
#      never origin/develop, under the worktree-scoped nothing policy.
#   6. A pre-existing branch that already tracks origin/develop is refused
#      fail-closed at creation; its configuration is preserved untouched.
fixture220="$TMPROOT/upstream220"
mkdir -p "$fixture220"
git init -q -b develop "$fixture220/origin"
git -C "$fixture220/origin" -c user.name=Fixture -c user.email=fixture@example.invalid commit -qm base --allow-empty
git clone -q --local "$fixture220/origin" "$fixture220/checkout"
# Mirror the real-world ambient state that made #220 dangerous.
git -C "$fixture220/checkout" config push.default tracking
git -C "$fixture220/checkout" config branch.autoSetupMerge always
branch220=feature/220-upstream
wt220="$fixture220/checkout/.worktrees/ethan-220"
origin220="$fixture220/origin"
create_fixture220() { (cd "$fixture220/checkout" && cmd_worktree_create ethan "$1" --issue "$2"); }

RC=0; OUT220=$(create_fixture220 "$branch220" 220 2>&1) || RC=$?
if [[ $RC == 0 && -d "$wt220" ]]; then
  pass 'worktree-create succeeds under ambient push.default=tracking'
else
  fail "worktree-create under ambient tracking failed (rc=$RC): $OUT220"
fi

if [[ -z "$(git -C "$wt220" rev-parse --abbrev-ref "$branch220@{upstream}" 2>/dev/null)" &&
      -z "$(git -C "$wt220" config --get "branch.$branch220.merge" 2>/dev/null)" &&
      -z "$(git -C "$wt220" config --get "branch.$branch220.remote" 2>/dev/null)" ]]; then
  pass 'new feature branch has NO upstream (never origin/develop)'
else
  fail "new branch inherited an upstream: merge=$(git -C "$wt220" config --get "branch.$branch220.merge" 2>/dev/null || echo none)"
fi

if [[ "$(git -C "$wt220" config --worktree --get push.default 2>/dev/null)" == nothing &&
      "$(git -C "$wt220" config --get push.default 2>/dev/null)" == nothing &&
      "$(git -C "$fixture220/checkout" config --get push.default 2>/dev/null)" == tracking ]]; then
  pass 'worktree-scoped push.default=nothing overrides ambient tracking; repository config untouched'
else
  fail "push.default policy wrong (worktree=$(git -C "$wt220" config --worktree --get push.default 2>/dev/null || echo none), effective=$(git -C "$wt220" config --get push.default 2>/dev/null || echo none), repo=$(git -C "$fixture220/checkout" config --get push.default 2>/dev/null || echo none))"
fi

dev_sha_before220=$(git -C "$origin220" rev-parse refs/heads/develop)
RC=0; OUT220=$(git -C "$wt220" push 2>&1) || RC=$?
if [[ $RC != 0 && "$OUT220" == *'push.default is "nothing"'* &&
      "$(git -C "$origin220" rev-parse refs/heads/develop)" == "$dev_sha_before220" ]]; then
  pass 'bare push in the worktree fails closed; develop is unchanged'
else
  fail "bare push did not fail closed (rc=$RC, out=$OUT220)"
fi

RC=0; OUT220=$(git -C "$wt220" push origin "$branch220" 2>&1) || RC=$?
if [[ $RC == 0 && "$OUT220" == *"[new branch]"*"$branch220"* ]] &&
   git -C "$origin220" show-ref --verify --quiet "refs/heads/$branch220" &&
   [[ "$(git -C "$origin220" rev-parse refs/heads/develop)" == "$dev_sha_before220" ]]; then
  pass 'explicit git push origin <branch> publishes the feature branch; develop untouched'
else
  fail "explicit feature push broken (rc=$RC): $OUT220"
fi

# Poisoned-upstream defusal: `git worktree add -b` under autoSetupMerge=always
# records a LOCAL-tracking upstream (remote=., merge=refs/heads/develop). With
# an ambient push.default=tracking, `git push -u origin <branch>` re-pointed
# that upstream at origin/develop (#220). Under the worktree-scoped nothing
# policy, -u must resolve to origin/<branch> instead.
git -C "$fixture220/checkout" config extensions.worktreeConfig true 2>/dev/null || true
git -C "$fixture220/checkout" worktree add -q -b feature/220-poisoned "$fixture220/checkout/.worktrees/ethan-220b" 2>/dev/null || true
wt220b="$fixture220/checkout/.worktrees/ethan-220b"
if [[ "$(git -C "$wt220b" rev-parse --abbrev-ref '@{upstream}' 2>/dev/null)" == develop ]]; then
  pass 'poisoning fixture reproduces the local-tracking develop upstream'
else
  fail "poisoned-upstream fixture missing (upstream=$(git -C "$wt220b" rev-parse --abbrev-ref '@{upstream}' 2>/dev/null || echo none))"
fi
git -C "$wt220b" config --worktree push.default nothing 2>/dev/null || true
RC=0; OUT220=$(git -C "$wt220b" push -u origin feature/220-poisoned 2>&1) || RC=$?
if [[ "$(git -C "$fixture220/checkout" config --get branch.feature/220-poisoned.remote 2>/dev/null)" == origin &&
      "$(git -C "$fixture220/checkout" config --get branch.feature/220-poisoned.merge 2>/dev/null)" == refs/heads/feature/220-poisoned ]]; then
  pass '-u re-points a poisoned local-tracking upstream to origin/<branch>, never origin/develop'
else
  fail "poisoned -u misresolved (remote=$(git -C "$fixture220/checkout" config --get branch.feature/220-poisoned.remote 2>/dev/null || echo none), merge=$(git -C "$fixture220/checkout" config --get branch.feature/220-poisoned.merge 2>/dev/null || echo none), rc=$RC): $OUT220"
fi

# A pre-existing branch already tracking origin/develop (the legacy #220 shape)
# must be refused at creation, with its configuration preserved untouched.
git -C "$fixture220/checkout" branch --track feature/220-legacy origin/develop 2>/dev/null || true
wt220l="$fixture220/checkout/.worktrees/ethan-222"
RC=0; OUT220=$(create_fixture220 feature/220-legacy 222 2>&1) || RC=$?
if [[ $RC == 1 && "$OUT220" == *'expected exactly one origin/feature/220-legacy tracking pair'* &&
      "$OUT220" == *'[INCOMPLETE]'*"$wt220l"* &&
      "$(git -C "$fixture220/checkout" config --get branch.feature/220-legacy.merge 2>/dev/null)" == refs/heads/develop ]]; then
  pass 'legacy develop-tracking branch is refused fail-closed and preserved for reconciliation'
else
  fail "legacy develop-tracking branch not refused (rc=$RC): $OUT220"
fi

print ""
print "════════════════════════════════════"
print "Results: $PASS passed, $FAIL failed"
if [[ $FAIL -gt 0 ]]; then exit 1; fi
print "ALL TESTS PASSED"
