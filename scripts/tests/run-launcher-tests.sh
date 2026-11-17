#!/usr/bin/env zsh
# Regression tests for issue #117 — self-locating oelite-gitlab launcher.
#
# Verifies that the `scripts/oelite-gitlab` launcher resolves the real
# oelite-gitlab.sh wrapper from ANY caller CWD (workspace root, sub-repo
# checkout, issue worktree, arbitrary directory, and via symlink on PATH),
# and that it fails with a clear supported-invocation error when its sibling
# wrapper is missing.
#
# No GitLab API calls and no credentials are used: the wrapper's `help`
# command prints usage and exits before any network access.

emulate -L zsh
set -euo pipefail

SCRIPT_DIR="${0:A:h}"
LAUNCHER="$SCRIPT_DIR/../oelite-gitlab"
WRAPPER="$SCRIPT_DIR/../oelite-gitlab.sh"

PASS=0
FAIL=0
pass() { print -P "  %F{green}[PASS]%f $1"; PASS=$((PASS + 1)); }
fail() { print -P "  %F{red}[FAIL]%f $1"; FAIL=$((FAIL + 1)); }

TMPROOT="$(mktemp -d "${TMPDIR:-/tmp}/oelite-launcher-test.XXXXXX")"
TMPROOT="${TMPROOT:A}"
trap 'rm -rf "$TMPROOT"' EXIT

# The launcher's `help` output identifies the wrapper unambiguously.
assert_help_from() {
  local label="$1" cwd="$2" launcher="$3"
  local out rc=0
  out="$(cd "$cwd" && "$launcher" help 2>&1)" || rc=$?
  if [[ $rc -eq 0 && "$out" == *"GitLab-integrated parallel agentic development tool"* ]]; then
    pass "$label"
  else
    fail "$label (rc=$rc, out=$out)"
  fi
}

print "Launcher: $LAUNCHER"
print "Wrapper:  $WRAPPER"

# Build a throwaway repo with an issue-style worktree to exercise the exact
# shape that broke the old ../../ path arithmetic.
git -C "$TMPROOT" init -q -b develop
git -C "$TMPROOT" -c user.email=test@phanes.ltd -c user.name=Test \
  commit -q --allow-empty -m initial
mkdir -p "$TMPROOT/.worktrees"
git -C "$TMPROOT" worktree add -q -b feature/task-117 "$TMPROOT/.worktrees/ethan-117"

print "\nTEST 1 (#117): launcher resolves wrapper from the launcher's own directory"
assert_help_from "repo/worktree checkout CWD" "$TMPROOT/.worktrees/ethan-117" "$LAUNCHER"

print "\nTEST 2 (#117): launcher resolves wrapper from workspace root CWD"
assert_help_from "workspace root CWD" "${LAUNCHER:h:h:h:h}" "$LAUNCHER"

print "\nTEST 3 (#117): launcher resolves wrapper from an issue worktree CWD"
assert_help_from "issue worktree CWD" "$TMPROOT/.worktrees/ethan-117" "$LAUNCHER"

print "\nTEST 4 (#117): launcher resolves wrapper from an arbitrary directory"
assert_help_from "arbitrary temp CWD" "$TMPROOT" "$LAUNCHER"

print "\nTEST 5 (#117): launcher works when symlinked onto PATH-style location"
mkdir -p "$TMPROOT/bin"
ln -s "$LAUNCHER" "$TMPROOT/bin/oelite-gitlab"
assert_help_from "symlinked launcher, arbitrary CWD" "$TMPROOT" "$TMPROOT/bin/oelite-gitlab"

print "\nTEST 6 (#117): missing sibling wrapper fails with clear supported forms"
# Copy the launcher alone into an isolated dir with no wrapper beside it and
# no coding-standards/scripts ancestor, so resolution must fail.
ISOLATED="$TMPROOT/isolated"
mkdir -p "$ISOLATED"
cp "$LAUNCHER" "$ISOLATED/oelite-gitlab"
chmod +x "$ISOLATED/oelite-gitlab"
out=""
rc=0
out="$(cd "$ISOLATED" && "$ISOLATED/oelite-gitlab" help 2>&1)" || rc=$?
if [[ $rc -ne 0 && "$out" == *"Cannot locate oelite-gitlab.sh"* && "$out" == *"Supported invocation forms"* ]]; then
  pass "missing wrapper exits nonzero with named supported invocation forms"
else
  fail "missing-wrapper error unclear (rc=$rc, out=$out)"
fi

print "\nTEST 7 (#117): wrapper hint uses the self-locating launcher, not ../../"
if grep -q 'local _launcher="\$SCRIPT_DIR/oelite-gitlab"' "$WRAPPER" \
   && grep -q '\$_launcher oe-scope' "$WRAPPER" \
   && ! grep -q '\.\./\.\./coding-standards/scripts/oelite-gitlab.sh oe-scope' "$WRAPPER"; then
  pass "worktree-create hint points at the self-locating launcher"
else
  fail "worktree-create hint still references the broken ../../ path"
fi

print "\nTEST 8 (#117): hooks no longer hardcode the broken ../../ wrapper path"
if grep -q '_wrapper_hint' "$SCRIPT_DIR/../hooks/pre-commit" \
   && grep -q '_block_wrapper_hint' "$SCRIPT_DIR/../hooks/oelite-guard.sh" \
   && ! grep -q '\.\./\.\./coding-standards/scripts/oelite-gitlab.sh worktree-create' "$SCRIPT_DIR/../hooks/pre-commit" \
   && ! grep -q '\.\./\.\./coding-standards/scripts/oelite-gitlab.sh worktree-create' "$SCRIPT_DIR/../hooks/oelite-guard.sh"; then
  pass "pre-commit and oelite-guard messages use runtime-resolved wrapper paths"
else
  fail "a hook still hardcodes the broken ../../ wrapper path"
fi

print ""
print "════════════════════════════════════"
print "Results: $PASS passed, $FAIL failed"
if [[ $FAIL -gt 0 ]]; then exit 1; fi
print "ALL LAUNCHER TESTS PASSED"
