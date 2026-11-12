#!/bin/zsh
# ISSUE #463 (oelite/helios/kortex): mr-merge local worktree cleanup must honor
# --keep-source-branch and --preserve-worktree, and must skip when another OPEN
# MR uses the same source branch (stacked-MR lane).
#
# Incidents covered:
#   - daniel-459 (during !433): --keep-source-branch preserved the REMOTE
#     branch but cleanup_local_worktree_for_branch still removed the local
#     worktree + branch, breaking continued Wave-2 MR-2 work.
#   - ethan-465 (during !442): worktree auto-removed post-merge despite
#     shepherd intent to preserve (no --keep-source-branch signal available).
#
# Pattern: tests/regression/test_bug045_sync.zsh — real disposable git repos,
# no API calls, no persistence doubles.
emulate -L zsh
set -euo pipefail
export GIT_MASTER=1 OELITE_VALIDATE_PATS=false
export GIT_AUTHOR_NAME=Regression GIT_AUTHOR_EMAIL=regression@example.invalid
export GIT_COMMITTER_NAME=Regression GIT_COMMITTER_EMAIL=regression@example.invalid
script="${0:A:h:h:h}/scripts/oelite-gitlab.sh"
OELITE_SOURCABLE=1 source "$script"

sandbox=$(mktemp -d "${0:A:h}/.issue463.XXXXXX")
trap 'rm -rf -- "$sandbox"' EXIT
integer passed=0 failed=0
check() {
  if eval "$2"; then
    print "PASS: $1"
    passed=$((passed + 1))
  else
    print "FAIL: $1"
    failed=$((failed + 1))
  fi
}

# Build a disposable repo with a worktree on feature/rules-phase1, mirroring
# the daniel-459 incident shape.
git init --bare --initial-branch=develop "$sandbox/origin" >/dev/null
git clone "$sandbox/origin" "$sandbox/checkout" 2>/dev/null
repo="$sandbox/checkout"
print initial > "$repo/tracked"
git -C "$repo" add tracked
git -C "$repo" commit -m initial >/dev/null
git -C "$repo" push origin develop 2>/dev/null
git -C "$repo" worktree add -b feature/rules-phase1 "$sandbox/daniel-459" >/dev/null

wt="$sandbox/daniel-459"
branch=feature/rules-phase1

worktree_present() { [[ -d "$wt" ]] }
worktree_gone()    { [[ ! -d "$wt" ]] }
branch_present()   { git -C "$repo" show-ref --verify --quiet "refs/heads/$branch" }
branch_gone()      { ! git -C "$repo" show-ref --verify --quiet "refs/heads/$branch" }

# CASE 1 (daniel-459 / !433): delete_source_branch=false ⇒ Layer 1 skip.
out=$(cleanup_local_worktree_for_branch "$repo" "$branch" false)
check 'AC-1 keep-source-branch preserves worktree' 'worktree_present'
check 'AC-1 keep-source-branch preserves local branch' 'branch_present'
check 'AC-1 SKIP reason logged' '[[ "$out" == *"[SKIP]"* ]]'

# CASE 2 (ethan-465 / !442): --preserve-worktree ⇒ Layer 2 skip.
out=$(OELITE_PRESERVE_WORKTREE=true cleanup_local_worktree_for_branch "$repo" "$branch" true)
check 'AC-2 preserve-worktree preserves worktree' 'worktree_present'
check 'AC-2 preserve-worktree preserves local branch' 'branch_present'
check 'AC-2 SKIP reason logged' '[[ "$out" == *"[SKIP]"* ]]'

# CASE 3: stacked-MR gate — Layer 3 skip when find_open_mr_for_branch returns an IID.
# Stub find_open_mr_for_branch to simulate an open MR !999 on the same branch.
find_open_mr_for_branch() { print "999"; return 0 }
out=$(OELITE_CLEANUP_PROJECT_PATH=oelite/helios/kortex cleanup_local_worktree_for_branch "$repo" "$branch" true)
check 'AC-3 stacked-MR open-MR gate preserves worktree' 'worktree_present'
check 'AC-3 stacked-MR gate preserves local branch' 'branch_present'
check 'AC-3 stacked-MR SKIP reason logged' '[[ "$out" == *"[SKIP]"* ]]'

# CASE 4 (plain, no flags, no other MRs): worktree + branch removed.
unset OELITE_PRESERVE_WORKTREE OELITE_CLEANUP_PROJECT_PATH
find_open_mr_for_branch() { print ""; return 0 }
out=$(cleanup_local_worktree_for_branch "$repo" "$branch" true)
check 'AC-4 plain cleanup removes worktree' 'worktree_gone'
check 'AC-4 plain cleanup deletes local branch' 'branch_gone'

print ""
print "Passed: $passed  Failed: $failed"
[[ $failed -eq 0 ]]
