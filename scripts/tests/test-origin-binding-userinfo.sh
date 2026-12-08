#!/usr/bin/env zsh
# Offline regression suite for #310 — reviewed-branch deletion must bind a
# credential-bearing `origin` to the same project as a clean remote.
#
# Bug: cleanup_reviewed_local_branch() matched the RAW origin URL against the
# configured GitLab host prefixes, so an authenticated HTTPS remote
# (https://user:token@host/group/project.git) hit the `*)` arm and failed with
# `[BLOCKED] Cannot bind origin to the configured GitLab host.`
#
# Pins four behaviours against the REAL shipped cleanup path:
#   T1 credential HTTPS origin -> binds, worktree + local branch deleted
#   T2 clean HTTPS origin      -> binds (regression)
#   T3 scp-style SSH origin    -> binds (regression)
#   T4 foreign host            -> fails closed, worktree + branch preserved
# T5 asserts the credential never appears in command output.
#
# The GitLab API is stubbed (api_get / get_pat /
# assert_no_open_mr_references_branch); no network or real credential is used.
# The dummy userinfo `x:y@` is intentionally fake.
#
# Run from anywhere:
#   coding-standards/scripts/tests/test-origin-binding-userinfo.sh

set -euo pipefail

SCRIPT_DIR="${0:A:h}"
WRAPPER="$SCRIPT_DIR/../oelite-gitlab.sh"

PASS=0
FAIL=0
pass() { print -P "  %F{green}[PASS]%f $1"; PASS=$((PASS + 1)); }
fail() { print -P "  %F{red}[FAIL]%f $1"; FAIL=$((FAIL + 1)); }

TMPROOT="$(mktemp -d "${TMPDIR:-/tmp}/oelite-origin-binding.XXXXXX")"
TMPROOT="${TMPROOT:A}"
trap 'rm -rf "$TMPROOT"' EXIT
ROOT="$TMPROOT/repo"

print "Temp repo: $ROOT"

# ── Fixture repo ──
git -C "$TMPROOT" init -q -b develop "$ROOT"
git -C "$ROOT" -c user.email=test@phanes.ltd -c user.name=Test \
  commit -q --allow-empty -m "initial"
SHA="$(git -C "$ROOT" rev-parse HEAD)"

# Supply only synthetic credentials when the wrapper sources its environment.
security() {
  [[ "$1" == find-generic-password ]] || return 1
  print -r -- 'offline-wrapper-fixture'
}
export OELITE_VALIDATE_PATS=false

# ── Source the wrapper (imports the production set -euo pipefail) ──
source "$WRAPPER" help >/dev/null

# ── GitLab API stubs: no network, no real merge state ──
get_pat() { print -r -- 'offline-pat'; }
assert_no_open_mr_references_branch() { return 0; }
api_get() { _API_STATUS=200; _API_RESPONSE="$STUB_MR_JSON"; return 0; }

stub_merged_mr() {
  local iid="$1" branch="$2" sha="$3"
  STUB_MR_JSON="$(printf '{"iid":%s,"state":"merged","sha":"%s","project_id":77,"source_branch":"%s","source_project_id":77,"target_project_id":77}' \
    "$iid" "$sha" "$branch")"
}

set_origin() {
  git -C "$ROOT" remote remove origin 2>/dev/null || true
  git -C "$ROOT" remote add origin "$1"
}

make_wt() {
  local wt_id="$1" branch="$2"
  git -C "$ROOT" worktree add -q -b "$branch" "$ROOT/.worktrees/$wt_id"
}

assert_dir_exists() {
  if [[ -d "$1" ]]; then pass "$2"; else fail "$2 (missing dir: $1)"; fi
}
assert_dir_gone() {
  if [[ ! -d "$1" ]]; then pass "$2"; else fail "$2 (dir still present: $1)"; fi
}
assert_branch_gone() {
  if ! git -C "$ROOT" show-ref --verify --quiet "refs/heads/$1"; then
    pass "$2"
  else
    fail "$2 (branch still exists: $1)"
  fi
}
assert_branch_exists() {
  if git -C "$ROOT" show-ref --verify --quiet "refs/heads/$1"; then
    pass "$2"
  else
    fail "$2 (branch missing: $1)"
  fi
}

ALL_OUTPUT=""

# ── T1: credential-bearing HTTPS origin binds and deletion completes ──
print "\nT1 (#310): https://x:y@host/... binds like a clean remote"
make_wt marcus-310 feature/310-userinfo
set_origin 'https://x:y@code.phanes.ltd/oelite/helios/nexus.git'
stub_merged_mr 310 feature/310-userinfo "$SHA"
RC=0
OUT="$(cd "$ROOT" && cleanup_reviewed_local_branch "$ROOT" marcus-310 310 "$SHA" 2>&1)" || RC=$?
ALL_OUTPUT+="$OUT"
if [[ $RC -eq 0 && "$OUT" == *"Removed marcus-310"* ]]; then
  pass "credential origin binds; reviewed branch deleted"
else
  fail "credential origin did not complete deletion (rc=$RC): $OUT"
fi
if [[ "$OUT" != *"Cannot bind origin"* ]]; then
  pass "BLOCKED origin-binding path not taken"
else
  fail "BLOCKED origin-binding path still taken: $OUT"
fi
assert_dir_gone "$ROOT/.worktrees/marcus-310" "worktree removed"
assert_branch_gone feature/310-userinfo "local branch deleted"

# ── T2: clean HTTPS origin unchanged (regression) ──
print "\nT2 (#310): clean https origin unchanged"
make_wt marcus-311 feature/311-clean
set_origin 'https://code.phanes.ltd/oelite/helios/nexus.git'
stub_merged_mr 311 feature/311-clean "$SHA"
RC=0
OUT="$(cd "$ROOT" && cleanup_reviewed_local_branch "$ROOT" marcus-311 311 "$SHA" 2>&1)" || RC=$?
ALL_OUTPUT+="$OUT"
if [[ $RC -eq 0 && "$OUT" == *"Removed marcus-311"* ]]; then
  pass "clean HTTPS origin still binds"
else
  fail "clean HTTPS regression (rc=$RC): $OUT"
fi
assert_branch_gone feature/311-clean "clean HTTPS branch deleted"

# ── T3: scp-style SSH origin unchanged (regression) ──
print "\nT3 (#310): git@host:group/project.git unchanged"
make_wt marcus-312 feature/312-ssh
set_origin 'git@code.phanes.ltd:oelite/helios/nexus.git'
stub_merged_mr 312 feature/312-ssh "$SHA"
RC=0
OUT="$(cd "$ROOT" && cleanup_reviewed_local_branch "$ROOT" marcus-312 312 "$SHA" 2>&1)" || RC=$?
ALL_OUTPUT+="$OUT"
if [[ $RC -eq 0 && "$OUT" == *"Removed marcus-312"* ]]; then
  pass "scp-style SSH origin still binds"
else
  fail "scp-style SSH regression (rc=$RC): $OUT"
fi
assert_branch_gone feature/312-ssh "SSH branch deleted"

# ── T4: foreign host stays fail-closed ──
print "\nT4 (#310): foreign host fails closed"
make_wt marcus-313 feature/313-foreign
set_origin 'https://evil.example/oelite/x.git'
stub_merged_mr 313 feature/313-foreign "$SHA"
RC=0
OUT="$(cd "$ROOT" && cleanup_reviewed_local_branch "$ROOT" marcus-313 313 "$SHA" 2>&1)" || RC=$?
ALL_OUTPUT+="$OUT"
if [[ $RC -ne 0 && "$OUT" == *"Cannot bind origin to the configured GitLab host."* ]]; then
  pass "foreign host refused with the BLOCKED diagnostic"
else
  fail "foreign host not refused (rc=$RC): $OUT"
fi
assert_dir_exists "$ROOT/.worktrees/marcus-313" "foreign-host worktree preserved"
assert_branch_exists feature/313-foreign "foreign-host branch preserved"

# ── T5: the credential is never echoed ──
print "\nT5 (#310): credential-bearing userinfo never appears in output"
if [[ "$ALL_OUTPUT" != *"x:y@"* ]]; then
  pass "no credential userinfo in command output"
else
  fail "credential userinfo leaked into command output"
fi

print ""
print "════════════════════════════════════"
print "Results: $PASS passed, $FAIL failed"
if [[ $FAIL -gt 0 ]]; then exit 1; fi
print "ALL TESTS PASSED"
