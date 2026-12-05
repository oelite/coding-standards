#!/usr/bin/env zsh
#
# Tests for the custom-YAML-tag refusal in scripts/ci/deploy-gating-matrix.py
# (coding-standards #294).
#
# WHY THIS EXISTS, SEPARATELY FROM --selftest
#
# The `--selftest` case 14 proves the refusal in-memory (load_pipeline +
# check). This suite drives the CLI end-to-end: it must exit non-zero with a
# NAMED diagnostic (tag + file) on every custom tag, and it demonstrates the
# defect is real by synthesizing a pre-fix copy of the checker (string-replacing
# the raising constructor with `return None`) and showing the same evasive
# fixture returns exit 0 against that copy. It therefore proves the refusal is
# LOAD-BEARING — that removing it would turn a red run green — not just that
# the checker complains once.
#
# WHAT IT DOES NOT PROVE
#
# It does not implement a `!reference` resolver (out of scope per #294). A
# future `!reference` capability is a separate resolver issue.
#
# Offline: builds throwaway YAML under $TMPDIR, never touches the repo.
#
#   zsh scripts/tests/test-deploy-gating-custom-tags.sh

set -uo pipefail

SCRIPT_DIR="${0:A:h}"
CHECKER="$SCRIPT_DIR/../ci/deploy-gating-matrix.py"

PASS=0
FAIL=0
pass() { print -P "  %F{green}[PASS]%f $1"; PASS=$((PASS + 1)); }
fail() { print -P "  %F{red}[FAIL]%f $1"; FAIL=$((FAIL + 1)); }

TMP="$(mktemp -d "${TMPDIR:-/tmp}/oelite-guard-custom-tag.XXXXXX")"
TMP="${TMP:A}"
trap 'rm -rf "$TMP"' EXIT

[ -f "$CHECKER" ] || { fail "checker not found: $CHECKER"; print ""; print "  $PASS passed, $FAIL failed"; exit 1; }

# ---------------------------------------------------------------------------
# Synthesize a "pre-fix" copy of the checker: the exact None-substitution the
# old multi-constructor performed. This is the negative control that makes
# case (d) load-bearing: the evasive fixture MUST be green against this copy
# and red against the fixed one.
# ---------------------------------------------------------------------------
PREFIX_CHECKER="$TMP/prefix-checker.py"
python3 - "$CHECKER" "$PREFIX_CHECKER" <<'PY' || { fail "pre-fix simulation could not be synthesized"; exit 1; }
import sys
src = open(sys.argv[1]).read()
fixed_line = 'raise CustomTagRefused("!" + suffix, getattr(node, "start_mark", None))'
prefix = src.replace(fixed_line, 'return None')
if prefix == src:
    print("pre-fix simulation failed: the constructor line to replace was not found", file=sys.stderr)
    sys.exit(1)
open(sys.argv[2], "w").write(prefix)
PY

run_checker() {   # $1 = fixture path, $2 = checker script (fixed|prefix)
  set +e
  OUT="$(python3 "$2" --repo "$TMP" --require "$1" 2>&1)"
  RC=$?
  set -e
}

# The evasive fixture: a deploy job whose gate-relevant keys come from
# `!reference`, exactly the shape GitLab resolves and the pre-#294 loader
# dropped to None. `needs:` is omitted so a None `allow_failure` is the only
# thing standing between this job and a green run — the narrowest
# demonstration of the defect (#294).
write_evasive() {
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
    print -r -- '  rules:'
    print -r -- '    - if: '"'"'$CI_PIPELINE_SOURCE == "push" && $CI_COMMIT_BRANCH == "main"'"'"''
    print -r -- ''
    print -r -- 'deploy_app:'
    print -r -- '  stage: deploy'
    print -r -- '  script:'
    print -r -- '    - docker push registry.example/oelite/app:latest'
    print -r -- '  allow_failure: !reference [.deploy_defaults, allow_failure]'
    print -r -- '  rules:'
    print -r -- '    - if: '"'"'$CI_PIPELINE_SOURCE == "push" && $CI_COMMIT_BRANCH == "main"'"'"''
  } > "$1"
}

# ---------------------------------------------------------------------------
# 1. THE LOAD-BEARING CASE (#294): a deploy job that would only pass because a
#    tag was dropped to None is now refused, not green.
# ---------------------------------------------------------------------------
EVASIVE="$TMP/evasive.yml"
write_evasive "$EVASIVE"

run_checker "$EVASIVE" "$PREFIX_CHECKER"
PREFIX_RC=$RC; PREFIX_OUT=$OUT
run_checker "$EVASIVE" "$CHECKER"
if [ "$RC" -eq 1 ] && print -r -- "$OUT" | grep -q "custom YAML tag '!reference'" \
   && print -r -- "$OUT" | grep -q "evasive.yml"; then
  pass "evasive !reference fixture is refused by the fixed checker (rc=1, named tag + file)"
else
  fail "evasive !reference fixture should be refused by the fixed checker (rc=$RC)"
  print -r -- "$OUT" | tail -3
fi
if [ "$PREFIX_RC" -eq 0 ]; then
  pass "the evasive fixture was green under the pre-#294 None-substituting loader (defect reproduced)"
else
  fail "pre-fix loader did NOT go green on the evasive fixture (rc=$PREFIX_RC) — the load-bearing control is invalid"
  print -r -- "$PREFIX_OUT" | tail -3
fi

# ---------------------------------------------------------------------------
# 2. !reference inside a deploy job's needs: and rules: — refused with a named
#    diagnostic that names the tag AND the file.
# ---------------------------------------------------------------------------
NEEDS_REF="$TMP/needs-ref.yml"
{
  print -r -- 'stages:'
  print -r -- '  - test'
  print -r -- '  - deploy'
  print -r -- ''
  print -r -- 'verify_deploy_gating:'
  print -r -- '  stage: test'
  print -r -- '  script:'
  print -r -- '    - python3 scripts/ci/deploy-gating-matrix.py'
  print -r -- '  needs: !reference [.base, needs]'
  print -r -- 'deploy_app:'
  print -r -- '  stage: deploy'
  print -r -- '  script:'
  print -r -- '    - docker push registry.example/oelite/app:latest'
  print -r -- '  rules:'
  print -r -- '    - if: '"'"'$CI_PIPELINE_SOURCE == "push" && $CI_COMMIT_BRANCH == "main"'"'"''
  print -r -- '    - !reference [.base, extra]'
} > "$NEEDS_REF"
run_checker "$NEEDS_REF" "$CHECKER"
if [ "$RC" -eq 1 ] && print -r -- "$OUT" | grep -q "custom YAML tag '!reference'" \
   && print -r -- "$OUT" | grep -q "needs-ref.yml"; then
  pass "!reference inside a deploy job's needs:/rules: is refused, diagnostic names tag and file"
else
  fail "!reference in needs:/rules: should be refused (rc=$RC)"
  print -r -- "$OUT" | tail -3
fi

# ---------------------------------------------------------------------------
# 3. An unknown !tag is refused with the same named diagnostic.
# ---------------------------------------------------------------------------
UNKNOWN_REF="$TMP/unknown-tag.yml"
{
  print -r -- 'stages:'
  print -r -- '  - test'
  print -r -- '  - deploy'
  print -r -- ''
  print -r -- 'verify_deploy_gating:'
  print -r -- '  stage: test'
  print -r -- '  script:'
  print -r -- '    - python3 scripts/ci/deploy-gating-matrix.py'
  print -r -- 'deploy_app:'
  print -r -- '  stage: deploy'
  print -r -- '  script:'
  print -r -- '    - docker push registry.example/oelite/app:latest'
  print -r -- '  allow_failure: !some_custom_marker'
  print -r -- '  rules:'
  print -r -- '    - if: '"'"'$CI_PIPELINE_SOURCE == "push" && $CI_COMMIT_BRANCH == "main"'"'"''
} > "$UNKNOWN_REF"
run_checker "$UNKNOWN_REF" "$CHECKER"
if [ "$RC" -eq 1 ] && print -r -- "$OUT" | grep -q "custom YAML tag '!some_custom_marker'" \
   && print -r -- "$OUT" | grep -q "unknown-tag.yml"; then
  pass "unknown !tag is refused, diagnostic names the tag and file"
else
  fail "unknown !tag should be refused (rc=$RC)"
  print -r -- "$OUT" | tail -3
fi

# ---------------------------------------------------------------------------
# 4. Tag-free benign pipeline still passes identically to today.
# ---------------------------------------------------------------------------
CLEAN="$TMP/clean.yml"
{
  print -r -- 'workflow:'
  print -r -- '  rules:'
  print -r -- '    - if: '"'"'$CI_PIPELINE_SOURCE == "push"'"'"''
  print -r -- ''
  print -r -- 'stages:'
  print -r -- '  - test'
  print -r -- '  - deploy'
  print -r -- ''
  print -r -- 'verify_deploy_gating:'
  print -r -- '  stage: test'
  print -r -- '  script:'
  print -r -- '    - python3 scripts/ci/deploy-gating-matrix.py'
  print -r -- '  rules:'
  print -r -- '    - if: '"'"'$CI_PIPELINE_SOURCE == "push" && $CI_COMMIT_BRANCH == "main"'"'"''
  print -r -- ''
  print -r -- 'deploy_app:'
  print -r -- '  stage: deploy'
  print -r -- '  script:'
  print -r -- '    - docker push registry.example/oelite/app:latest'
  print -r -- '  rules:'
  print -r -- '    - if: '"'"'$CI_PIPELINE_SOURCE == "push" && $CI_COMMIT_BRANCH == "main"'"'"''
} > "$CLEAN"
run_checker "$CLEAN" "$CHECKER"
if [ "$RC" -eq 0 ]; then
  pass "tag-free benign pipeline still passes (all existing behaviour preserved)"
else
  fail "tag-free benign pipeline should still pass (rc=$RC)"
  print -r -- "$OUT" | tail -3
fi

print ""
print "  $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
