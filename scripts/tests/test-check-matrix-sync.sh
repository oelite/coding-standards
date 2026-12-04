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

build_workspace() {   # $1 = root; every censused repository carries CANON_A
  local root="$1" repo
  for repo in $REPOS; do make_repo "$root" "$repo" "$CANON_A"; done
}

WS="$TMP/ws"
build_workspace "$WS"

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

# 6. A ref that is legitimately absent (listed on the checker's KNOWN_ABSENT_REF
#    allow-list) is counted and named, and does not fail the census. uranus/orion
#    really has no `main`; the earlier fixture gave every repository all three
#    refs, so the ref-resolution branch was never executed at all.
WS2="$TMP/ws-known-absent"
build_workspace "$WS2"
git -C "$WS2/uranus/orion" update-ref -d refs/remotes/origin/main   # orion has no main
run_checker "$WS2" "$CANON_A"
if [ "$RC" -eq 0 ] \
   && print -r -- "$OUT" | grep -q "uranus/orion *origin/main *- *- *known-absent" \
   && print -r -- "$OUT" | grep -q "all 29 compared copies are byte-identical"; then
  pass "an allow-listed missing ref is known-absent: exit 0, 29 compared, named"
else
  fail "an allow-listed missing ref should pass and be named known-absent (rc=$RC)"
  print -r -- "$OUT" | grep -E 'orion|measured|RESULT' | tail -5
fi

# 6a. The exempted pair is traceable from the summary alone: the allow-list is
#     listed, and the entry actually skipped is marked. A count with no visible
#     scope is the untraceable number this change exists to remove.
if print -r -- "$OUT" | grep -q "uranus/orion:main   \[exempted this run\]" \
   && print -r -- "$OUT" | grep -q "helios/core:uat" \
   && ! print -r -- "$OUT" | grep -q "helios/core:uat   \[exempted this run\]"; then
  pass "the summary lists the allow-list and marks exactly the exempted pair"
else
  fail "the summary must list the allow-list and mark only the exempted pair"
  print -r -- "$OUT" | grep -A8 "known-absent allow-list" | tail -8
fi

# 6b. The denominator is stated, not silently smaller: both counters appear on
#     the measured line even when one of them is zero.
if print -r -- "$OUT" | grep -q "1 known-absent-by-policy, 0 unresolved-ref"; then
  pass "the measured line states known-absent and unresolved counts"
else
  fail "the measured line must state known-absent and unresolved counts"
  print -r -- "$OUT" | grep "measured" | tail -2
fi

# 7. A ref that does NOT resolve and is NOT on the allow-list is an unproven
#    measurement: it is named UNRESOLVED and the census exits 2, never 0. This is
#    the silent-denominator-shrink regression: a bare `continue` dropped the ref
#    and still reported "all compared copies match".
WS3="$TMP/ws-unresolved"
build_workspace "$WS3"
git -C "$WS3/jupiter/occ" update-ref -d refs/remotes/origin/uat   # occ's uat is not allow-listed
run_checker "$WS3" "$CANON_A"
if [ "$RC" -eq 2 ] \
   && print -r -- "$OUT" | grep -q "jupiter/occ *origin/uat *- *- *UNRESOLVED" \
   && print -r -- "$OUT" | grep -q "\[FAIL\] jupiter/occ: origin/uat does not resolve" \
   && print -r -- "$OUT" | grep -q "the invariant is unproven" \
   && print -r -- "$OUT" | grep -q "1 unresolved-ref"; then
  pass "a missing ref outside the allow-list exits 2 and is reported UNRESOLVED"
else
  fail "a missing ref outside the allow-list must exit 2 (rc=$RC)"
  print -r -- "$OUT" | grep -E 'occ|measured|RESULT' | tail -5
fi

# 8. A failed read is a failed read, not drift. `git show` fails while the blob
#    exists (cat-file -e still passes). Without pipefail the pipeline hashes empty
#    input, and the e3b0c442… digest of empty input is then labelled DRIFT —
#    sending someone to re-sync a file that never moved.
WS4="$TMP/ws-read-failure"
build_workspace "$WS4"
REAL_GIT="$(command -v git)"
SHIM="$TMP/shim"
mkdir -p "$SHIM"
{
  print -r -- '#!/bin/sh'
  print -r -- 'if [ "$1" = "-C" ] && [ "$3" = "show" ]; then'
  print -r -- '  case "${4:-}" in'
  print -r -- '    *origin/main:*) echo "fatal: simulated read failure" >&2; exit 128 ;;'
  print -r -- '  esac'
  print -r -- 'fi'
  print -r -- "exec \"$REAL_GIT\" \"\$@\""
} > "$SHIM/git"
chmod +x "$SHIM/git"
set +e
OUT="$(PATH="$SHIM:$PATH" "$CHECKER" --workspace "$WS4" --canonical "$CANON_A" 2>&1)"; RC=$?
set -e
if [ "$RC" -eq 2 ] \
   && print -r -- "$OUT" | grep -q "READ FAILED" \
   && print -r -- "$OUT" | grep -q "could not be read" \
   && ! print -r -- "$OUT" | grep -q "DRIFT" \
   && ! print -r -- "$OUT" | grep -q "e3b0c442"; then
  pass "an unreadable blob is READ FAILED (exit 2), never DRIFT on empty input"
else
  fail "an unreadable blob should be READ FAILED and exit 2 (rc=$RC)"
  print -r -- "$OUT" | tail -4
fi

# 11. A copy whose file is ABSENT on one RESOLVING ref (present on the others) must
#     exit 2 and be named absent-on-a-ref, never a silent success: a commit could
#     otherwise delete the file on one ref to evade comparison (the #264 shape one
#     level down; Grace note 161372).
WS5="$TMP/ws5"
build_workspace "$WS5"
repo5="$WS5/helios/core"
git -C "$repo5" checkout -q -b tmp-del
git -C "$repo5" rm -q scripts/ci/deploy-gating-matrix.py
git -C "$repo5" -c user.email=t@phanes.ltd -c user.name=t commit -qm "del copy"
del_head="$(git -C "$repo5" rev-parse HEAD)"
git -C "$repo5" update-ref refs/remotes/origin/uat "$del_head"
run_checker "$WS5" "$CANON_A"
if [ "$RC" -eq 2 ] \
   && print -r -- "$OUT" | grep -q "helios/core.*origin/uat.*absent" \
   && print -r -- "$OUT" | grep -q "absent on a resolving ref"; then
  pass "a copy absent on one resolving ref exits 2 (cannot prove), not a silent success"
else
  fail "a copy absent on one resolving ref should exit 2 and name it absent (rc=$RC)"
  print -r -- "$OUT" | grep -E 'helios/core|measured|RESULT' | tail -4
fi

print ""
print "  $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
