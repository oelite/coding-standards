#!/usr/bin/env zsh
# Offline suite for issue #287: `worktree-cleanup <id> --delete-branch` must
# never fail silently.
#
# A review checkout sits on a DETACHED HEAD at the reviewed SHA (reviewers
# check out the exact head, not a branch). The `--delete-branch` form has no
# local branch to delete there, so it must refuse -- but with a diagnostic
# naming the checkout and the sanctioned alternative (`worktree-remove`),
# instead of exiting 1 with no output.
#
# Pins:
#   * `--delete-branch --mr <iid> --expect-sha <sha>` on a detached review
#     checkout exits non-zero AND prints `[SKIP]` naming the checkout, the
#     detached-HEAD reason, and the `worktree-remove` remedy.
#   * the checkout is NOT removed and no API call is made (eligibility is
#     decided before any GitLab read).
#   * the advertised remedy actually works: `worktree-remove <id>` removes the
#     same detached checkout.
#
# The fixture is a throwaway git repo; no real worktree, branch or GitLab
# state is touched.
#
# Run from anywhere:
#   coding-standards/scripts/tests/test-worktree-cleanup-skip-reason.sh

set -euo pipefail

SCRIPT_DIR="${0:A:h}"
WRAPPER="$SCRIPT_DIR/../oelite-gitlab.sh"

PASS=0
FAIL=0
pass() { print -P "  %F{green}[PASS]%f $1"; PASS=$((PASS + 1)); }
fail() { print -P "  %F{red}[FAIL]%f $1"; FAIL=$((FAIL + 1)); }

TMPROOT="$(mktemp -d "${TMPDIR:-/tmp}/oelite-cleanup-skip.XXXXXX")"
TMPROOT="${TMPROOT:A}"
trap 'rm -rf "$TMPROOT"' EXIT

# The wrapper binds `origin` against OELITE_GITLAB_HOST (normally exported by
# oelite-gitlab-env.sh). Offline here, so pin the default host explicitly.
export OELITE_GITLAB_HOST="${OELITE_GITLAB_HOST:-https://code.phanes.ltd}"

ROOT="$TMPROOT/repo"
mkdir -p "$ROOT"
git -C "$ROOT" init -q -b develop
git -C "$ROOT" -c user.email=test@phanes.ltd -c user.name=Test commit -q --allow-empty -m initial
git -C "$ROOT" remote add origin "$OELITE_GITLAB_HOST/oelite/test.git"

WT="$ROOT/.worktrees/grace-287"
git -C "$ROOT" worktree add -q -b feature/reviewed "$WT"
SHA="$(git -C "$WT" rev-parse HEAD)"

# Detach the review checkout exactly as a reviewer leaves it.
git -C "$WT" checkout -q --detach "$SHA"

export OELITE_VALIDATE_PATS=false
source "$WRAPPER" help >/dev/null

# Any GitLab read would prove the eligibility check runs too late.
API_CALLS="$TMPROOT/api.calls"
: > "$API_CALLS"
api_get()  { print -r -- "$1" >> "$API_CALLS"; _API_STATUS=200; _API_RESPONSE='{}'; }
api_put()  { print -r -- "PUT $1" >> "$API_CALLS"; _API_STATUS=200; return 0; }
api_post() { print -r -- "POST $1" >> "$API_CALLS"; _API_STATUS=200; return 0; }
get_pat()  { print -r -- "fixture-pat"; }

# ── 1. detached HEAD: refuses with an explicit SKIP reason ──────────────
print "\nTEST 1 (#287): detached-HEAD review checkout refuses with an explicit reason"
RC=0
OUT="$(cd "$ROOT" && cmd_worktree_cleanup grace-287 --delete-branch --mr 15 --expect-sha "$SHA" 2>&1)" || RC=$?

if [[ $RC -ne 0 ]]; then
  pass "exits non-zero"
else
  fail "expected a non-zero exit (rc=$RC)"
fi
if [[ "$OUT" == *"[SKIP]"*grace-287* ]]; then
  pass "prints [SKIP] naming the checkout"
else
  fail "no [SKIP] naming grace-287 (output: ${OUT:-<empty>})"
fi
if [[ "$OUT" == *"detached HEAD"* && "$OUT" == *"no local branch to delete"* ]]; then
  pass "name the detached-HEAD reason"
else
  fail "missing the detached-HEAD reason (output: ${OUT:-<empty>})"
fi
if [[ "$OUT" == *"worktree-remove grace-287"* ]]; then
  pass "name the sanctioned remedy"
else
  fail "missing the worktree-remove remedy (output: ${OUT:-<empty>})"
fi

# ── 2. nothing is removed and no GitLab read happens ────────────────────
print "\nTEST 2 (#287): the refusal touches neither the checkout nor the API"
if [[ -d "$WT" ]]; then
  pass "review checkout preserved"
else
  fail "checkout was removed despite the refusal"
fi
if [[ -s "$API_CALLS" ]]; then
  fail "GitLab API was called before the eligibility refusal ($(wc -l < "$API_CALLS" | tr -d ' ') call(s))"
else
  pass "no GitLab API call"
fi

# ── 3. the advertised remedy works on the same checkout ─────────────────
print "\nTEST 3 (#287): the advertised worktree-remove remedy succeeds"
RC=0
OUT="$(cd "$ROOT" && cmd_worktree_remove grace-287 2>&1)" || RC=$?
if [[ $RC -eq 0 && "$OUT" == *"[OK] Worktree removed for grace-287"* ]]; then
  pass "worktree-remove removes the detached checkout"
else
  fail "worktree-remove failed (rc=$RC, output: $OUT)"
fi
if [[ ! -d "$WT" ]]; then
  pass "checkout actually gone"
else
  fail "checkout still present after worktree-remove"
fi

print "\n════════════════════════════════════"
print "Passed: $PASS"
print "Failed: $FAIL"
print "════════════════════════════════════"
[[ $FAIL -eq 0 ]] || exit 1
