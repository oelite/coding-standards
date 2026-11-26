#!/usr/bin/env zsh
# End-to-end tests for the closing-keyword scanner (#224).
#
# Covers the three scan surfaces the AC requires, against throwaway git repos
# and fixture files (no network, no GitLab state):
#   positive — a commit message carrying a closing reference fails the scan and
#              names the offending commit;
#   negative — a clean branch passes;
#   description-only — a clean commit set with a keyword in the MR description
#              fails via --description-file.
#
# Fixture convention: every closing reference below uses the fake issue number
# 999999. These strings live in test FILES and in throwaway-repo commit
# messages; the CI gate scans the MR's own commit messages only, so fixtures
# here can never trip the gate on the change that introduces them.

set -euo pipefail

SCRIPT_DIR="${0:A:h}"
SCANNER="$SCRIPT_DIR/../scan-mr-closing-keywords.py"

PASS=0
FAIL=0

pass() { print -P "  %F{green}[PASS]%f $1"; PASS=$((PASS + 1)); }
fail() { print -P "  %F{red}[FAIL]%f $1"; FAIL=$((FAIL + 1)); }

TMPROOT="$(mktemp -d "${TMPDIR:-/tmp}/closing-keyword-test.XXXXXX")"
TMPROOT="${TMPROOT:A}"
trap 'rm -rf "$TMPROOT"' EXIT

REPO="$TMPROOT/repo"
git -C "$TMPROOT" init -q -b main "$REPO"
git -C "$REPO" config user.email fixture@phanes.ltd
git -C "$REPO" config user.name Fixture

commit() { git -C "$REPO" commit -q --allow-empty -m "$1"; }

print "Temp repo: $REPO"

commit "clean: initial commit"
BASE="$(git -C "$REPO" rev-parse HEAD)"

# ────────────────────────────────────────────────────────────────────
print "\nTEST 1: positive — a closing reference in a commit message fails and names the commit"
commit "work: Closes #999999"
BAD="$(git -C "$REPO" rev-parse HEAD)"
OUT="$(python3 "$SCANNER" --git-range "$BASE..$BAD" --repo "$REPO" 2>&1)" && RC=0 || RC=$?
if [[ $RC -eq 1 && "$OUT" == *"[CLOSING-KEYWORD] commit ${BAD:0:10}"* ]]; then
  pass "scan fails (rc=1) and names the offending commit"
else
  fail "expected rc=1 naming commit ${BAD:0:10}; rc=$RC: $OUT"
fi
if [[ "$OUT" == *"[FAIL]"*"closing-keyword reference(s)"* ]]; then
  pass "failure summary carries the explicit closure-path instruction"
else
  fail "failure summary missing: $OUT"
fi

# ────────────────────────────────────────────────────────────────────
print "\nTEST 2: negative — a clean commit range passes"
commit "docs: see #999999 and refs #999999 only"
CLEAN="$(git -C "$REPO" rev-parse HEAD)"
OUT="$(python3 "$SCANNER" --git-range "$BAD..$CLEAN" --repo "$REPO" 2>&1)" && RC=0 || RC=$?
if [[ $RC -eq 0 && "$OUT" == *"[PASS]"* ]]; then
  pass "clean range passes (rc=0)"
else
  fail "expected rc=0; rc=$RC: $OUT"
fi

# ────────────────────────────────────────────────────────────────────
print "\nTEST 3: description-only detection fails via --description-file"
DESC="$TMPROOT/description.md"
print "## Summary\nwork complete\nCloses #999999\n" > "$DESC"
OUT="$(python3 "$SCANNER" --description-file "$DESC" 2>&1)" && RC=0 || RC=$?
if [[ $RC -eq 1 && "$OUT" == *"[CLOSING-KEYWORD] description"*"line 3"* ]]; then
  pass "description-only finding reported with the correct line number"
else
  fail "expected rc=1 with description line 3; rc=$RC: $OUT"
fi

print "\nTEST 4: description-only negative — mention-only description passes"
DESC_CLEAN="$TMPROOT/description-clean.md"
print "## Summary\nRefs #999999; no closing keywords.\n" > "$DESC_CLEAN"
OUT="$(python3 "$SCANNER" --description-file "$DESC_CLEAN" 2>&1)" && RC=0 || RC=$?
if [[ $RC -eq 0 && "$OUT" == *"[PASS]"* ]]; then
  pass "mention-only description passes (rc=0)"
else
  fail "expected rc=0; rc=$RC: $OUT"
fi

# ────────────────────────────────────────────────────────────────────
print "\nTEST 5: localized equivalents are detected"
commit "fix: behebt #999999 (fixture)"
LOC="$(git -C "$REPO" rev-parse HEAD)"
OUT="$(python3 "$SCANNER" --git-range "$CLEAN..$LOC" --repo "$REPO" 2>&1)" && RC=0 || RC=$?
if [[ $RC -eq 1 && "$OUT" == *"[CLOSING-KEYWORD]"* ]]; then
  pass "localized closing keyword detected"
else
  fail "expected rc=1; rc=$RC: $OUT"
fi

# ────────────────────────────────────────────────────────────────────
print "\nTEST 6: GitLab parity forms (colon, -ing, boundary) are detected"
commit "work: Closes: #999999"
commit "work: Fixing #999999"
commit "work: auto-fix #999999"
F1="$(git -C "$REPO" rev-parse HEAD)"
OUT="$(python3 "$SCANNER" --git-range "$LOC..$F1" --repo "$REPO" 2>&1)" && RC=0 || RC=$?
N=$(print -r -- "$OUT" | grep -c '^\[CLOSING-KEYWORD\]' || true)
if [[ $RC -eq 1 && "$N" -eq 3 ]]; then
  pass "colon / -ing / dash-boundary forms each detected"
else
  fail "expected rc=1 with 3 findings; rc=$RC, findings=$N: $OUT"
fi

# ────────────────────────────────────────────────────────────────────
print "\nTEST 7 (F2): fenced closing reference in a description FAILS"
DESC_FENCE="$TMPROOT/description-fenced.md"
{ print "## Notes"; print '```'; print "Closes #999999"; print '```'; } > "$DESC_FENCE"
OUT="$(python3 "$SCANNER" --description-file "$DESC_FENCE" 2>&1)" && RC=0 || RC=$?
if [[ $RC -eq 1 && "$OUT" == *"line 3"* ]]; then
  pass "fenced reference reported — raw-scan parity with GitLab"
else
  fail "fenced reference must FAIL (rc=1, line 3); rc=$RC: $OUT"
fi

# ────────────────────────────────────────────────────────────────────
print "\nTEST 8 (F4): branch-pipeline shape scans the merge commit itself"
git -C "$REPO" checkout -q -b sidesh
commit "side: clean work"
git -C "$REPO" checkout -q main
git -C "$REPO" merge -q --no-ff -m "Merge sidesh: Closes #999999" sidesh
HEAD_SHA="$(git -C "$REPO" rev-parse HEAD)"
OUT="$(python3 "$SCANNER" --git-range "$F1..$HEAD_SHA" --repo "$REPO" 2>&1)" && RC=0 || RC=$?
if [[ $RC -eq 0 ]]; then
  pass "default (MR-pipeline) shape excludes the merge commit"
else
  fail "MR shape must not scan the generated merge message; rc=$RC: $OUT"
fi
OUT="$(python3 "$SCANNER" --git-range "$F1..$HEAD_SHA" --include-merges --repo "$REPO" 2>&1)" && RC=0 || RC=$?
if [[ $RC -eq 1 && "$OUT" == *"[CLOSING-KEYWORD] commit ${HEAD_SHA:0:10}"* ]]; then
  pass "--include-merges (branch-pipeline shape) catches the merge commit"
else
  fail "branch shape must FAIL naming the merge commit; rc=$RC: $OUT"
fi

print ""
print "════════════════════════════════════"
print "Results: $PASS passed, $FAIL failed"
if [[ $FAIL -gt 0 ]]; then exit 1; fi
print "ALL TESTS PASSED"