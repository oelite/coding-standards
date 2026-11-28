#!/usr/bin/env zsh
# Offline suite for the worktree identity-drift guard (issue #241).
#
# Pins both sides of the guard added to scripts/hooks/pre-commit:
#   * PASS  — a sanctioned worktree whose user.email matches its owner DNA
#             (.git-worktree-owner, else .worktrees/<agent>[-<iid>]) commits.
#   * FAIL  — a drifted identity (e.g. grace@phanes.ltd in daniel's worktree)
#             is refused with a diagnostic naming BOTH expected and actual.
# Plus: --owner override is honoured, hand-created worktrees are refused or
# clearly warned, OELITE_HUMAN=1 bypasses, and `worktree-owner --audit`
# lists every worktree and flags mismatches with a non-zero exit.
#
# The hook is bash; it is run as a subprocess against a throwaway git repo so
# no real worktree or GitLab state is touched.
#
# Run from anywhere:
#   coding-standards/scripts/tests/test-worktree-identity-guard.sh

set -euo pipefail

SCRIPT_DIR="${0:A:h}"
HOOK="$SCRIPT_DIR/../hooks/pre-commit"
WRAPPER="$SCRIPT_DIR/../oelite-gitlab.sh"

PASS=0
FAIL=0
pass() { print -P "  %F{green}[PASS]%f $1"; PASS=$((PASS + 1)); }
fail() { print -P "  %F{red}[FAIL]%f $1"; FAIL=$((FAIL + 1)); }

TMPROOT="$(mktemp -d "${TMPDIR:-/tmp}/oelite-identity-guard.XXXXXX")"
trap 'rm -rf "$TMPROOT"' EXIT
ROOT="${TMPROOT:A}"

# ── Fixture repo ──
git -C "$ROOT" init -q -b develop
git -C "$ROOT" -c user.email=test@phanes.ltd -c user.name=Test commit -q --allow-empty -m initial
git -C "$ROOT" config extensions.worktreeConfig true

# make_wt <dir-name> <branch> <email> <owner|"">
make_wt() {
  local name="$1" branch="$2" email="$3" owner="$4" wt="$ROOT/.worktrees/$1"
  git -C "$ROOT" worktree add -q -b "$branch" "$wt"
  git -C "$wt" config --worktree user.name "Owner $name"
  git -C "$wt" config --worktree user.email "$email"
  if [[ -n "$owner" ]]; then
    print -r -- "$owner" > "$wt/.git-worktree-owner"
  fi
  print -r -- "$wt"
}

# run_hook <worktree> [env assignments...] -> sets RC, OUT
run_hook() {
  local wt="$1"; shift
  OUT="$(cd "$wt" && env "$@" bash "$HOOK" 2>&1)" && RC=0 || RC=$?
}

DAN="$(make_wt daniel-42 feature/42-daniel daniel@phanes.ltd daniel)"
SOP="$(make_wt sophia-1 feature/1-sophia emma@phanes.ltd emma)"
MYST="$(make_wt mystery feature/9-mystery nobody@example.com '')"
SCRATCH="$(make_wt scratch feature/8-scratch ethan@phanes.ltd '')"

# ---------------------------------------------------------------------------
# T1 — PASS: matching identity commits (exit 0)
# ---------------------------------------------------------------------------
run_hook "$DAN"
if [[ $RC -eq 0 ]]; then
  pass "matching identity (daniel@phanes.ltd) is allowed"
else
  fail "matching identity was blocked (rc=$RC): $OUT"
fi

# ---------------------------------------------------------------------------
# T2 — FAIL: drifted identity is refused, naming expected AND actual
# ---------------------------------------------------------------------------
git -C "$DAN" config --worktree user.email grace@phanes.ltd
run_hook "$DAN"
if [[ $RC -ne 0 && "$OUT" == *"Identity Guard"* &&
      "$OUT" == *"daniel@phanes.ltd"* && "$OUT" == *"grace@phanes.ltd"* ]]; then
  pass "drifted identity is refused with expected+actual diagnostic"
else
  fail "drift not refused correctly (rc=$RC): $OUT"
fi

# ---------------------------------------------------------------------------
# T3 — human bypass: OELITE_HUMAN=1 allows the drifted commit
# ---------------------------------------------------------------------------
run_hook "$DAN" OELITE_HUMAN=1
if [[ $RC -eq 0 ]]; then
  pass "OELITE_HUMAN=1 bypasses the identity guard"
else
  fail "human bypass did not work (rc=$RC): $OUT"
fi

# ---------------------------------------------------------------------------
# T4 — --owner override honoured: owner file emma beats dir-derived sophia
# ---------------------------------------------------------------------------
git -C "$SOP" config --worktree user.email emma@phanes.ltd
run_hook "$SOP"
if [[ $RC -eq 0 ]]; then
  pass "--owner override (sophia dir, emma owner) is allowed"
else
  fail "--owner override was blocked (rc=$RC): $OUT"
fi

# ---------------------------------------------------------------------------
# T5 — --owner override still fails when identity drifts from the OWNER
# ---------------------------------------------------------------------------
git -C "$SOP" config --worktree user.email sophia@phanes.ltd
run_hook "$SOP"
if [[ $RC -ne 0 && "$OUT" == *"emma@phanes.ltd"* && "$OUT" == *"sophia@phanes.ltd"* ]]; then
  pass "dir-derived identity does not satisfy a different declared owner"
else
  fail "owner-file authority not enforced (rc=$RC): $OUT"
fi
git -C "$SOP" config --worktree user.email emma@phanes.ltd

# ---------------------------------------------------------------------------
# T6 — hand-created worktree + unknown identity is refused
# ---------------------------------------------------------------------------
run_hook "$MYST"
if [[ $RC -ne 0 && "$OUT" == *"recognised agent identity"* ]]; then
  pass "hand-created worktree with unknown identity is refused"
else
  fail "unknown hand-created identity not refused (rc=$RC): $OUT"
fi

# ---------------------------------------------------------------------------
# T7 — hand-created worktree + known identity is a clear warning (allowed)
# ---------------------------------------------------------------------------
run_hook "$SCRATCH"
if [[ $RC -eq 0 && "$OUT" == *"owner cannot be cross-checked"* ]]; then
  pass "hand-created worktree with known identity warns (allowed)"
else
  fail "hand-created known-identity case wrong (rc=$RC): $OUT"
fi

# ---------------------------------------------------------------------------
# T8 — worktree-owner --audit lists worktrees and flags the mismatch
# ---------------------------------------------------------------------------
security() {
  [[ "$1" == find-generic-password ]] || return 1
  print -r -- 'offline-identity-fixture'
}
export OELITE_VALIDATE_PATS=false
source "$WRAPPER" help >/dev/null 2>&1

# Drift DAN again so the audit must flag it.
git -C "$DAN" config --worktree user.email grace@phanes.ltd
ARC=0
AOUT="$(cd "$ROOT" && cmd_worktree_owner_audit 2>&1)" || ARC=$?
if [[ $ARC -ne 0 && "$AOUT" == *"daniel-42"* && "$AOUT" == *"MISMATCH"* &&
      "$AOUT" == *"grace@phanes.ltd"* && "$AOUT" == *"daniel@phanes.ltd"* &&
      "$AOUT" == *"sophia-1"* && "$AOUT" == *"OK"* ]]; then
  pass "audit lists worktrees, flags the mismatch, exits non-zero"
else
  fail "audit output wrong (rc=$ARC): $AOUT"
fi

print ""
print "════════════════════════════════════"
print "Results: $PASS passed, $FAIL failed"
if [[ $FAIL -gt 0 ]]; then exit 1; fi
print "ALL TESTS PASSED"
