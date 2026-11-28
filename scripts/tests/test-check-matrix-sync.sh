#!/usr/bin/env zsh
#
# Tests for scripts/ci/check-matrix-sync.sh (coding-standards #264).
#
# The property under test is that the census REFUSES TO REPORT SUCCESS when it
# has not measured anything. The first version of the script derived the
# workspace as "$HERE/../../..", which inside a worktree is
# "<repo>/.worktrees" — it found no repository, compared zero copies, and still
# printed "all 0 checked copies are byte-identical". Every case below exists to
# keep that shape out.
#
# Offline: builds throwaway git repositories under a temp dir. Never touches a
# real workspace, never writes to a repository it did not create.
#
#   zsh scripts/tests/test-check-matrix-sync.sh

set -uo pipefail

SCRIPT_DIR="${0:A:h}"
CHECKER="$SCRIPT_DIR/../ci/check-matrix-sync.sh"

PASS=0
FAIL=0
pass() { print -P "  %F{green}[PASS]%f $1"; PASS=$((PASS + 1)); }
fail() { print -P "  %F{red}[FAIL]%f $1"; FAIL=$((FAIL + 1)); }

TMP="$(mktemp -d "${TMPDIR:-/tmp}/oelite-matrix-sync-test.XXXXXX")"
TMP="${TMP:A}"
trap 'rm -rf "$TMP"' EXIT

[ -x "$CHECKER" ] || fail "checker is not executable: $CHECKER"

CANON_A="$TMP/canonical-a.py"
CANON_B="$TMP/canonical-b.py"
print -r -- "# matrix generation A" > "$CANON_A"
print -r -- "# matrix generation B — one assertion more than A" > "$CANON_B"

# Every censused repository, so a workspace built from this list can reach the
# exit-0 path (the checker refuses to call a partial census "true").
REPOS=(uranus/origin-auth uranus/orion mercury/runners jupiter/occ helios/core
       helios/kortex helios/oesterling venus/stela uranus/stella uranus/restme)

make_repo() {
  local root="$1" repo="$2" body="$3"
  local dir="$root/$repo"
  mkdir -p "$dir/scripts/ci"
  git -C "$dir" init -q -b develop 2>/dev/null
  cp "$body" "$dir/scripts/ci/deploy-gating-matrix.py"
  git -C "$dir" add -A
  git -C "$dir" -c user.email=t@phanes.ltd -c user.name=t commit -qm init
  local ref
  for ref in main uat develop; do
    git -C "$dir" update-ref "refs/remotes/origin/$ref" HEAD
  done
}

WS="$TMP/ws"
for repo in $REPOS; do make_repo "$WS" "$repo" "$CANON_A"; done

run_checker() {   # $1 = root, $2 = canonical
  set +e
  OUT="$("$CHECKER" --workspace "$1" --canonical "$2" 2>&1)"
  RC=$?
  set -e
}

# 1. All copies identical to the canonical -> exit 0, with a real count (10 repos
#    x 3 refs = 30 compared copies).
run_checker "$WS" "$CANON_A"
if [ "$RC" -eq 0 ] && print -r -- "$OUT" | grep -q "all 30 compared copies are byte-identical"; then
  pass "all-match workspace exits 0 and reports 30 compared copies"
else
  fail "all-match workspace should exit 0 with 30 compared copies (rc=$RC)"
  print -r -- "$OUT" | tail -3
fi

# 2. One copy differs -> exit 1, naming drift rather than absent or uncloned.
make_repo "$WS" mercury/runners "$CANON_B"   # re-init overwrites the copy
run_checker "$WS" "$CANON_A"
if [ "$RC" -eq 1 ] && print -r -- "$OUT" | grep -q "mercury/runners.*DRIFT"; then
  pass "a differing copy exits 1 and is reported as DRIFT"
else
  fail "a differing copy should exit 1 and name DRIFT (rc=$RC)"
  print -r -- "$OUT" | grep -E 'runners|RESULT' | tail -3
fi

# 3. A workspace that is not the workspace -> exit 2 before measuring anything.
set +e
OUT="$("$CHECKER" --workspace "$TMP" --canonical "$CANON_A" 2>&1)"; RC=$?
set -e
if [ "$RC" -eq 2 ] && print -r -- "$OUT" | grep -q "does not look like the"; then
  pass "a workspace that fails the fingerprint exits 2 without a census"
else
  fail "a bad workspace should exit 2 and refuse (rc=$RC)"
fi

# 4. Nothing to measure -> exit 2, never "all 0 copies are byte-identical".
EMPTY="$TMP/empty"
mkdir -p "$EMPTY/uranus/origin-auth" "$EMPTY/uranus/orion" "$EMPTY/helios/core"
set +e
OUT="$("$CHECKER" --workspace "$EMPTY" --canonical "$CANON_A" 2>&1)"; RC=$?
set -e
if [ "$RC" -eq 2 ] && print -r -- "$OUT" | grep -q "no copy was read"; then
  pass "zero compared copies exits 2 with 'no copy was read'"
else
  fail "zero compared copies must exit 2, not success (rc=$RC)"
  print -r -- "$OUT" | tail -3
fi

# 5. The regression this test exists for: run the checker from inside a worktree.
#    "<repo>/.worktrees/<id>" must resolve UP to the enclosing workspace, not
#    stop at ".worktrees".
DEEP="$TMP/deep"
mkdir -p "$DEEP/uranus/origin-auth" "$DEEP/uranus/orion" "$DEEP/helios/core"
WT="$DEEP/uranus/origin-auth/.worktrees/ethan-1/scripts/ci"
mkdir -p "$WT"
cp "$CHECKER" "$WT/check-matrix-sync.sh"
cp "$CANON_A" "$WT/deploy-gating-matrix.py"
chmod +x "$WT/check-matrix-sync.sh"
# The sibling repositories the fingerprint needs must exist at the workspace
# level, exactly as they do in the real monorepo.
for repo in uranus/origin-auth uranus/orion helios/core; do
  [ -d "$DEEP/$repo/scripts/ci" ] && continue
  mkdir -p "$DEEP/$repo/scripts/ci"
  cp "$CANON_A" "$DEEP/$repo/scripts/ci/deploy-gating-matrix.py"
done
set +e
OUT="$("$WT/check-matrix-sync.sh" 2>&1)"; RC=$?
set -e
if print -r -- "$OUT" | grep -q "^workspace: $DEEP$"; then
  pass "workspace resolution walks up past .worktrees to the enclosing workspace"
else
  fail "workspace resolution did not find the enclosing workspace (rc=$RC)"
  print -r -- "$OUT" | head -2
fi

print ""
print "  $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
