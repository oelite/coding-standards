#!/usr/bin/env zsh
# Regression tests for issue #255 — oe-scope must not depend on BSD-only
# `sed -i ''` and must never report success when the anchor was not updated.
#
# The old implementation ran `sed -i '' "s|^KEY=.*|KEY=value|"`:
#   * GNU sed rejects the empty in-place suffix, so on Linux the edit errored,
#   * the caller ignored the status and still printed `[OK]`,
#   * the compaction anchor therefore stayed stale while the tool claimed
#     success — the "reports success while doing nothing" defect class.
#
# Coverage:
#   * update succeeds and round-trips (task type / issue / description),
#   * values survive shell and sed metacharacters verbatim (#48 regression),
#   * the update works with no working `sed` on PATH (portability proof),
#   * failure paths exit non-zero, name the file and never print `[OK]`
#     (missing file, missing key, read-only file, multi-line value,
#     injected write failure), leaving the previous anchor intact,
#   * the file mode is preserved across the rewrite.
#
# No GitLab API calls are made: the wrapper is sourced through its `help`
# command and the MR-state lookup is never reached.

emulate -L zsh
set -euo pipefail

SCRIPT_DIR="${0:A:h}"
WRAPPER="$SCRIPT_DIR/../oelite-gitlab.sh"

PASS=0
FAIL=0
pass() { print -P "  %F{green}[PASS]%f $1"; PASS=$((PASS + 1)); }
fail() { print -P "  %F{red}[FAIL]%f $1"; FAIL=$((FAIL + 1)); }

TMPROOT="$(mktemp -d "${TMPDIR:-/tmp}/oelite-scope-test.XXXXXX")"
TMPROOT="${TMPROOT:A}"
trap 'rm -rf "$TMPROOT"' EXIT

# ── Fixture: a real git repo with a fake agent worktree ───────────────
# `cmd_oe_scope` resolves worktree paths from the repository root, so the
# fixture must be a git checkout (no network, no remotes).
git -C "$TMPROOT" init -q -b develop
git -C "$TMPROOT" -c user.email=test@phanes.ltd -c user.name=Test \
  commit -q --allow-empty -m "initial"
mkdir -p "$TMPROOT/.worktrees/daniel-35"

scope_file="$TMPROOT/.worktrees/daniel-35/.oe-scope"
write_scope() {
  cat > "$scope_file" <<'EOF'
# fixture anchor
AGENT=daniel
WORKTREE=/tmp/fixture/.worktrees/daniel-35
TASK_TYPE=backend-impl
ISSUE=35
TASK_DESCRIPTION=original
EOF
}
write_scope

# Supply synthetic credentials when the wrapper sources its environment and
# skip PAT validation: this suite must never touch the network.
security() {
  [[ "$1" == find-generic-password ]] || return 1
  print -r -- 'offline-scope-fixture'
}
export OELITE_VALIDATE_PATS=false
export OELITE_IDENTITY_AUDIT="$TMPROOT/identity-audit.log"

# Source the wrapper. `help` only prints usage — it prevents the top-level
# dispatcher from running a real command.
source "$WRAPPER" help >/dev/null

run_scope() { ( cd "$TMPROOT" && cmd_oe_scope daniel-35 "$@" ); }
mode_of() { stat -c '%a' "$1" 2>/dev/null || stat -f '%Lp' "$1" 2>/dev/null; }

# ── 1. Update succeeds and round-trips ────────────────────────────────
print "\nTEST 1 (#255): oe-scope updates task type, issue and description"
RC=0
OUT="$(run_scope --task-type infrastructure --issue 36 --desc 'Portable scope update' 2>&1)" || RC=$?
TT="$(grep '^TASK_TYPE=' "$scope_file")"
IS="$(grep '^ISSUE=' "$scope_file")"
DS="$(grep '^TASK_DESCRIPTION=' "$scope_file")"
if [[ $RC -eq 0 && "$TT" == "TASK_TYPE=infrastructure" && "$IS" == "ISSUE=36" \
      && "$DS" == "TASK_DESCRIPTION=Portable scope update" && "$OUT" == *"[OK] Scope updated"* ]]; then
  pass "all three keys updated, round-trip verified, [OK] printed"
else
  fail "unexpected result (rc=$RC, tt=$TT, is=$IS, ds=$DS)"
fi
if grep -qx '# fixture anchor' "$scope_file" && grep -qx 'AGENT=daniel' "$scope_file"; then
  pass "unrelated anchor lines preserved"
else
  fail "unrelated anchor lines were lost or reordered"
fi

# ── 2. Shell/sed metacharacters survive verbatim (#48 regression) ─────
print "\nTEST 2 (#255/#48): special characters are written verbatim"
SPECIAL_DESC='a/b & c | d "quote" '"'"'sq'"'"' $VAR `cmd` (paren) &more/2 \back'
RC=0
OUT="$(run_scope --desc "$SPECIAL_DESC" 2>&1)" || RC=$?
ACTUAL="$(grep '^TASK_DESCRIPTION=' "$scope_file")"
if [[ $RC -eq 0 && "$ACTUAL" == "TASK_DESCRIPTION=$SPECIAL_DESC" ]]; then
  pass "metacharacters preserved (no sed escaping involved)"
else
  fail "value mangled (rc=$RC)"
  print "    expected: TASK_DESCRIPTION=$SPECIAL_DESC"
  print "    actual:   $ACTUAL"
fi

# ── 3. Regex metacharacters do not break the verification ─────────────
print "\nTEST 3 (#255): regex metacharacters in values still verify"
REGEX_DESC='a.*b[0-9]\c^$+?(){}|'
RC=0
OUT="$(run_scope --desc "$REGEX_DESC" 2>&1)" || RC=$?
ACTUAL="$(grep '^TASK_DESCRIPTION=' "$scope_file")"
if [[ $RC -eq 0 && "$ACTUAL" == "TASK_DESCRIPTION=$REGEX_DESC" ]]; then
  pass "regex metacharacters written verbatim and verified"
else
  fail "regex metacharacters mishandled (rc=$RC, got: $ACTUAL)"
fi

# ── 4. No dependency on sed at all (portability proof) ────────────────
print "\nTEST 4 (#255): update works with a failing sed on PATH"
sed_stub_dir="$TMPROOT/fake-bin"
mkdir -p "$sed_stub_dir"
cat > "$sed_stub_dir/sed" <<'EOF'
#!/bin/sh
echo "sed: stub refuses to run" >&2
exit 127
EOF
chmod +x "$sed_stub_dir/sed"
RC=0
OUT="$(PATH="$sed_stub_dir:$PATH"; cd "$TMPROOT" && cmd_oe_scope daniel-35 --task-type testing 2>&1)" || RC=$?
ACTUAL="$(grep '^TASK_TYPE=' "$scope_file")"
if [[ $RC -eq 0 && "$ACTUAL" == "TASK_TYPE=testing" ]]; then
  pass "no sed invocation; update succeeded with a broken sed"
else
  fail "update depended on sed (rc=$RC, got: $ACTUAL)"
fi

# ── 5. Unknown key fails closed and leaves the anchor intact ──────────
print "\nTEST 5 (#255): unknown key fails non-zero and names the file"
before="$(cat "$scope_file")"
RC=0
OUT="$(scope_kv_set "$scope_file" NOT_A_KEY value 2>&1)" || RC=$?
if [[ $RC -ne 0 && "$OUT" == *"NOT_A_KEY"* && "$OUT" == *"$scope_file"* ]]; then
  pass "missing key refused with file + key named"
else
  fail "missing key not refused (rc=$RC, out=$OUT)"
fi
if [[ "$(cat "$scope_file")" == "$before" ]]; then
  pass "anchor untouched after refused update"
else
  fail "anchor modified by a refused update"
fi

# ── 6. Missing anchor file fails closed ───────────────────────────────
print "\nTEST 6 (#255): missing .oe-scope fails non-zero with no [OK]"
mkdir -p "$TMPROOT/.worktrees/ethan-36"
RC=0
OUT="$( cd "$TMPROOT" && cmd_oe_scope ethan-36 --desc x 2>&1 )" || RC=$?
if [[ $RC -ne 0 && "$OUT" == *".oe-scope not found"* && "$OUT" != *"[OK]"* ]]; then
  pass "missing anchor refused without an [OK] claim"
else
  fail "missing anchor handled incorrectly (rc=$RC, out=$OUT)"
fi

# ── 7. Read-only anchor fails closed (skipped for root) ───────────────
print "\nTEST 7 (#255): read-only anchor fails non-zero and names the file"
if [[ "$(id -u)" -eq 0 ]]; then
  print "  [SKIP] running as root — permission bits do not deny writes"
else
  before="$(cat "$scope_file")"
  chmod 444 "$scope_file"
  RC=0
  OUT="$(run_scope --desc 'should not land' 2>&1)" || RC=$?
  chmod 644 "$scope_file"
  if [[ $RC -ne 0 && "$OUT" == *"not writable"* && "$OUT" == *"$scope_file"* && "$OUT" != *"[OK]"* ]]; then
    pass "read-only anchor refused, file + reason named, no [OK]"
  else
    fail "read-only anchor not refused (rc=$RC, out=$OUT)"
  fi
  if [[ "$(cat "$scope_file")" == "$before" ]]; then
    pass "read-only anchor left unchanged"
  else
    fail "read-only anchor was modified"
  fi
fi

# ── 8. Multi-line value refused before touching the file ──────────────
print "\nTEST 8 (#255): multi-line value refused without corrupting the anchor"
before="$(cat "$scope_file")"
RC=0
OUT="$(run_scope --desc $'line one\nline two' 2>&1)" || RC=$?
if [[ $RC -ne 0 && "$OUT" == *"multi-line"* && "$OUT" != *"[OK]"* ]]; then
  pass "multi-line value refused with a named reason"
else
  fail "multi-line value not refused (rc=$RC, out=$OUT)"
fi
if [[ "$(cat "$scope_file")" == "$before" ]]; then
  pass "anchor intact after refused multi-line value"
else
  fail "anchor corrupted by a refused multi-line value"
fi

# ── 9. Caller is fail-closed when the write itself fails ──────────────
print "\nTEST 9 (#255): cmd_oe_scope propagates a write failure (no [OK])"
RC=0
OUT="$(
  cd "$TMPROOT"
  scope_kv_set() { print -r -- "[ERROR] injected write failure: $1" >&2; return 1 }
  cmd_oe_scope daniel-35 --desc 'nope' 2>&1
)" || RC=$?
if [[ $RC -ne 0 && "$OUT" == *"injected write failure"* && "$OUT" == *"scope update failed"* && "$OUT" != *"[OK]"* ]]; then
  pass "write failure propagated, no [OK] claim"
else
  fail "write failure swallowed (rc=$RC, out=$OUT)"
fi

# ── 10. File mode preserved ───────────────────────────────────────────
print "\nTEST 10 (#255): anchor file mode is preserved"
chmod 640 "$scope_file"
run_scope --task-type infrastructure >/dev/null 2>&1
MODE="$(mode_of "$scope_file")"
if [[ "$MODE" == "640" ]]; then
  pass "mode 640 preserved across the atomic replace"
else
  fail "mode changed to $MODE"
fi
chmod 644 "$scope_file"

print "\n════════════════════════════════════"
print "Passed: $PASS"
print "Failed: $FAIL"
print "════════════════════════════════════"
[[ $FAIL -eq 0 ]]