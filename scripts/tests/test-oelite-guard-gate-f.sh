#!/usr/bin/env bash
# Offline Gate F regressions (issue #30): the workspace-root git guard must
# evaluate every git command at the CWD in effect at the git command's OWN
# position, mirroring Gate E's per-segment handling.
#
# Regression: a single final-directory resolver let `git add -A; cd <dir>`
# slip past the guard because the effective repo was taken from the post-cd
# directory instead of the git command's own CWD.
#
# KNOWN LIMITATION (documented, not fixed in this pass): the guard word-splits
# command tokens, so quoted arguments containing spaces (e.g. -C "my dir") are
# not resolved as a single path.
#
# Disposable mktemp git fixture only; no remote git operations are performed.
set -uo pipefail

GUARD="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/hooks/oelite-guard.sh}"
TMPROOT="$(mktemp -d "${TMPDIR:-/tmp}/oelite-gate-f.XXXXXX")"
trap 'rm -rf "$TMPROOT"' EXIT

PASS=0
FAIL=0
pass() { printf '[PASS] %s\n' "$1"; PASS=$((PASS + 1)); }
fail() { printf '[FAIL] %s\n' "$1"; FAIL=$((FAIL + 1)); }

# Gate F applies when the workspace root itself is a git repo.
git -C "$TMPROOT" init -q -b feature/gate-f-fixture
mkdir -p "$TMPROOT/.worktrees/fixture"

run_guard() {
  local cmd="$1" cwd="$2" human="${3:-0}" rc=0
  (cd "$cwd" && printf '%s\n' "$(jq -nc --arg c "$cmd" '{tool_name:"Bash",tool_input:{command:$c}}')" \
    | OELITE_HUMAN="$human" CLAUDE_PROJECT_DIR="$TMPROOT" bash "$GUARD" 2>&1 >/dev/null) || rc=$?
  return "$rc"
}

assert_blocks() {
  local cmd="$1" desc="$2" output rc=0
  output="$(run_guard "$cmd" "$TMPROOT")" || rc=$?
  if (( rc == 2 )) && [[ "$output" == *'blocked (workspace-root-git)'* ]]; then
    pass "$desc"
  else
    fail "$desc (rc=$rc; $output)"
  fi
}
assert_allows() {
  local cmd="$1" desc="$2" rc=0
  run_guard "$cmd" "$TMPROOT" >/dev/null || rc=$?
  if (( rc == 0 )); then pass "$desc"; else fail "$desc (rc=$rc)"; fi
}

# 1. The regression itself: the git command runs BEFORE the cd, so it must be
#    judged at the pre-cd CWD (the workspace root) and blocked.
assert_blocks 'git add -A; cd .worktrees/fixture' 'git command before a trailing cd is judged at its own CWD'
assert_blocks 'git add -A && cd .worktrees/fixture' 'git command before a chained cd is judged at its own CWD'
assert_blocks $'git add -A\ncd .worktrees/fixture' 'git command before a newline-separated cd is judged at its own CWD'
# A cd that escapes the root entirely cannot hide an earlier root mutation.
assert_blocks 'git add -A; cd /tmp' 'git command before an absolute cd out of root is still blocked'
assert_blocks 'git add -A && git commit -m x; cd .worktrees/fixture' 'later git mutation in the same list is still blocked'

# 2. A git command AFTER a cd is judged at the cd target, mirroring Gate E.
assert_allows 'cd .worktrees/fixture && git add -A' 'git command after cd is judged at the cd target'

# 3. -C targets: relative resolves against the git segment's own CWD.
assert_allows 'git -C .worktrees/fixture add -A' 'relative -C into a fixture dir is allowed'
assert_allows 'cd .worktrees/fixture && git -C . add -A' 'relative -C after cd resolves at the git segment CWD'
# From .worktrees/fixture, ../.. climbs back to the workspace root.
assert_blocks 'cd .worktrees/fixture && git -C ../.. add -A' 'relative -C climbing back to root is blocked'
# The guard judges -C targets literally (unchanged from the base guard): a
# target one level below root is not the root repo path itself.
assert_allows 'cd .worktrees/fixture && git -C ../ add -A' 'relative -C to a non-root ancestor dir is allowed'
assert_allows 'git -C /tmp add -A' 'absolute -C outside root is allowed'

# 4. Non-mutation git verbs at the root remain allowed (clone/init/bootstrap).
assert_allows 'git status; cd .worktrees/fixture' 'non-mutation git verbs are not gated'
assert_allows 'git clone ssh://example.com/oelite/x.git; git init' 'clone and init remain allowed (bootstrap flow)'

# 5. The sanctioned human-maintenance override must remain effective.
rc=0
run_guard 'git add -A; cd .worktrees/fixture' "$TMPROOT" 1 >/dev/null || rc=$?
if (( rc == 0 )); then pass 'OELITE_HUMAN=1 still bypasses Gate F'; else fail "human override failed (rc=$rc)"; fi

printf 'Results: %d passed, %d failed\n' "$PASS" "$FAIL"
(( FAIL == 0 ))
