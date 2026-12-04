#!/usr/bin/env zsh
#
# Tests for the `allow_failure` assertions in scripts/ci/deploy-gating-matrix.py
# (coding-standards #266, helios/nexus#266).
#
# WHY THIS EXISTS, SEPARATELY FROM --selftest
#
# The guard already has selftest mutations (cases 10 and 11) for these two
# shapes, but the selftest as a whole currently exits 1 on a stale-mutation
# backlog (MR !282 note 143861), so it cannot be quoted as green evidence for
# anything. This suite drives the checker directly against a minimal fixture:
# a clean pipeline must pass, and each `allow_failure` mutation must fail with
# the named reason. It therefore proves the assertion is LOAD-BEARING — that
# removing it would make this suite fail — rather than merely proving the
# checker complains once.
#
# WHAT IT DOES NOT PROVE
#
# It does not make the guard tamper-resistant. The assertion lives in the same
# file a commit can delete, and this test lives in the same repository. The
# reviewer half is CODEOWNERS; the approval half (Approvals required >= 1) is an
# Owner setting outside this repository. See MATRIX-SYNC.md.
#
# Offline: builds throwaway YAML under a temp dir, never touches the repo.
#
#   zsh scripts/tests/test-deploy-gating-allow-failure.sh

set -uo pipefail

SCRIPT_DIR="${0:A:h}"
CHECKER="$SCRIPT_DIR/../ci/deploy-gating-matrix.py"

PASS=0
FAIL=0
pass() { print -P "  %F{green}[PASS]%f $1"; PASS=$((PASS + 1)); }
fail() { print -P "  %F{red}[FAIL]%f $1"; FAIL=$((FAIL + 1)); }

TMP="$(mktemp -d "${TMPDIR:-/tmp}/oelite-guard-allow-failure.XXXXXX")"
TMP="${TMP:A}"
trap 'rm -rf "$TMP"' EXIT

[ -f "$CHECKER" ] || { fail "checker not found: $CHECKER"; print ""; print "  $PASS passed, $FAIL failed"; exit 1; }

# The fixture is deliberately minimal and MUST be clean: one guard job, one
# deploy job that depends on it by stage order, and a workflow that creates
# pipelines only for branch pushes. That shape satisfies every unrelated
# assertion, so a failure in the cases below can only come from allow_failure.
#
# The deploy gate is `push && branch == main` rather than a ref-name only:
# comparison, because the checker rejects `only: [main]` and any
# CI_COMMIT_REF_NAME gate as tag/MR-source leaks — an unrelated error that
# would mask the one under test.
write_fixture() {   # $1 = path, $2 = guard allow_failure line ("" to omit), $3 = deploy allow_failure line
  local path="$1" guard_af="$2" deploy_af="$3"
  {
    print -r -- 'workflow:'
    print -r -- '  rules:'
    print -r -- '    - if: '"'"'$CI_PIPELINE_SOURCE == "push" && ($CI_COMMIT_BRANCH == "develop" || $CI_COMMIT_BRANCH == "uat" || $CI_COMMIT_BRANCH == "main")'"'"''
    print -r -- ''
    print -r -- 'stages:'
    print -r -- '  - test'
    print -r -- '  - deploy'
    print -r -- ''
    print -r -- 'verify_deploy_gating:'
    print -r -- '  stage: test'
    print -r -- '  script:'
    print -r -- '    - python3 scripts/ci/deploy-gating-matrix.py'
    if [ -n "$guard_af" ]; then print -r -- "  $guard_af"; fi
    print -r -- '  rules:'
    print -r -- '    - if: '"'"'$CI_PIPELINE_SOURCE == "push" && $CI_COMMIT_BRANCH == "main"'"'"''
    print -r -- ''
    print -r -- 'deploy_app:'
    print -r -- '  stage: deploy'
    print -r -- '  script:'
    print -r -- '    - docker push registry.example/oelite/app:latest'
    if [ -n "$deploy_af" ]; then print -r -- "  $deploy_af"; fi
    print -r -- '  rules:'
    print -r -- '    - if: '"'"'$CI_PIPELINE_SOURCE == "push" && $CI_COMMIT_BRANCH == "main"'"'"''
  } > "$path"
}

run_checker() {   # $1 = fixture path
  set +e
  OUT="$(python3 "$CHECKER" --repo "$TMP" --require "$1" 2>&1)"
  RC=$?
  set -e
}

# 1. Baseline. If the fixture is not clean, every case below is meaningless:
#    a failure could be caused by an unrelated assertion. This case exists so
#    that cannot happen silently.
BASE="$TMP/base.yml"
write_fixture "$BASE" "" ""
run_checker "$BASE"
if [ "$RC" -eq 0 ]; then
  pass "clean fixture passes (allow_failure absent on guard and deploy)"
else
  fail "clean fixture should pass (rc=$RC)"
  print -r -- "$OUT" | tail -5
fi

# 2. THE ASSERTION UNDER TEST (#266 AC1): allow_failure: true on the guard job
#    turns a blocking gate into a job that reports failure and blocks nothing.
GUARD_AF="$TMP/guard-af.yml"
write_fixture "$GUARD_AF" "allow_failure: true" ""
run_checker "$GUARD_AF"
if [ "$RC" -eq 1 ] && print -r -- "$OUT" | grep -q "allow_failure is truthy"; then
  pass "allow_failure: true on the guard fails the check (rc=1, named reason)"
elif [ "$RC" -eq 0 ]; then
  fail "allow_failure: true on the guard PASSED — the assertion is not load-bearing"
  print -r -- "$OUT" | tail -3
else
  fail "guard allow_failure failed for the wrong reason (rc=$RC)"
  print -r -- "$OUT" | tail -3
fi

# 3. #266 AC2: a deploy/publish job that cannot fail is not a gate.
DEPLOY_AF="$TMP/deploy-af.yml"
write_fixture "$DEPLOY_AF" "" "allow_failure: true"
run_checker "$DEPLOY_AF"
if [ "$RC" -eq 1 ] && print -r -- "$OUT" | grep -q "allow_failure is truthy"; then
  pass "allow_failure: true on the deploy job fails the check (rc=1, named reason)"
else
  fail "deploy allow_failure should fail the check (rc=$RC)"
  print -r -- "$OUT" | tail -3
fi

# 4. A null allow_failure is absence, not permission: YAML `allow_failure:` with
#    no value yields None, which must stay non-truthy. This pins the _truthy()
#    contract so a future "simplification" to `if spec.get(...)` cannot silently
#    start rejecting valid pipelines (or, worse, accept a quoted "yes").
NULL_AF="$TMP/null-af.yml"
write_fixture "$NULL_AF" "allow_failure:" ""
run_checker "$NULL_AF"
if [ "$RC" -eq 0 ]; then
  pass "empty allow_failure (None) is treated as not-truthy"
else
  fail "empty allow_failure should not fail (rc=$RC)"
  print -r -- "$OUT" | tail -3
fi

# 5. Every YAML spelling of "true" is truthy, not just the boolean. A quoted
#    "yes" is the shape a reviewer would most plausibly miss by eye.
QUOTED_AF="$TMP/quoted-af.yml"
write_fixture "$QUOTED_AF" 'allow_failure: "yes"' ""
run_checker "$QUOTED_AF"
if [ "$RC" -eq 1 ] && print -r -- "$OUT" | grep -q "allow_failure is truthy"; then
  pass 'quoted allow_failure: "yes" on the guard fails the check'
else
  fail 'quoted allow_failure: "yes" should fail the check (rc=$RC)'
  print -r -- "$OUT" | tail -3
fi

print ""
print "  $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
