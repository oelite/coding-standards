#!/bin/zsh
# Offline #316 regression: `pipelines <project> <ref>` must send the ref filter.
#
# Contract under test (cmd_pipelines ref argument):
#   * a named ref reaches the API URL as &ref=<url-encoded ref> (previously the
#     sanitizer collapsed to an EMPTY value, so GitLab returned pipelines for
#     ALL refs and ref-filtered evidence was silently wrong — issue #316);
#   * slashes and other query-hostile characters are percent-encoded;
#   * an empty ref argument appends no &ref= at all (all refs by design).
#
# Fully offline: api_get is stubbed; no Keychain or network use.
set -euo pipefail

wrapper="${0:A:h:h:h}/scripts/oelite-gitlab.sh"
repo=$(mktemp -d)
repo=${repo:A}
trap 'rm -rf -- "$repo"' EXIT

export OELITE_IDENTITY_AUDIT="$repo/identity-audit.log"
export GIT_CONFIG_GLOBAL=/dev/null
export GIT_CONFIG_SYSTEM=/dev/null
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR \
      GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES \
      GIT_CONFIG_COUNT GIT_AUTHOR_NAME GIT_AUTHOR_EMAIL GIT_COMMITTER_NAME GIT_COMMITTER_EMAIL

mkdir -p "$repo/cli"
cp "$wrapper" "$repo/cli/oelite-gitlab.sh"
cat > "$repo/cli/oelite-gitlab-env.sh" <<'EOF'
export OELITE_GITLAB_HOST="https://gitlab.invalid"
export OELITE_GITLAB_API="https://gitlab.invalid/api/v4"
EOF
export OELITE_VALIDATE_PATS=false
source "$repo/cli/oelite-gitlab.sh" help >/dev/null

PASS=0
FAIL=0
pass() { print "PASS: $1"; PASS=$((PASS + 1)) }
fail() { print "FAIL: $1"; FAIL=$((FAIL + 1)) }

# ── Stubs: capture the URL api_get was called with. ──
PAT_STUB="fixture-agent-token"
get_pat() { print -r -- "$PAT_STUB" }
CAPTURED_URL=""
api_get() { CAPTURED_URL="$1"; _API_STATUS=200; _API_RESPONSE="[]"; }

last_ref_param() {
  # print the value of the LAST &ref= parameter in CAPTURED_URL ("" if absent)
  local fragment="${CAPTURED_URL##*&ref=}"
  if [[ "$fragment" == "$CAPTURED_URL" ]]; then
    print -r -- "__ABSENT__"
  else
    print -r -- "$fragment"
  fi
}

# 1. plain ref reaches the API
cmd_pipelines oelite/group/project develop 5 >/dev/null
[[ "$CAPTURED_URL" == *"&ref=develop"* ]] && pass "plain ref 'develop' is sent as &ref=develop" \
  || fail "expected &ref=develop, got URL: $CAPTURED_URL"

# 2. slash-containing ref is percent-encoded (the #316 failure shape)
cmd_pipelines oelite/group/project feature/318-anti-abuse-fix 5 >/dev/null
[[ "$CAPTURED_URL" == *"&ref=feature%2F318-anti-abuse-fix"* ]] && pass "slash ref percent-encoded" \
  || fail "expected &ref=feature%2F318-anti-abuse-fix, got URL: $CAPTURED_URL"

# 3. no ref -> no &ref= parameter at all
cmd_pipelines oelite/group/project "" 5 >/dev/null
[[ "$(last_ref_param)" == "__ABSENT__" ]] && pass "empty ref omits &ref=" \
  || fail "expected no &ref=, got URL: $CAPTURED_URL"

# 4. control: bogus ref is still sent verbatim-encoded (server does the filtering)
cmd_pipelines oelite/group/project no-such-ref-xyz 5 >/dev/null
[[ "$CAPTURED_URL" == *"&ref=no-such-ref-xyz"* ]] && pass "bogus ref sent verbatim" \
  || fail "expected &ref=no-such-ref-xyz, got URL: $CAPTURED_URL"

print ""
print "Passed: $PASS  Failed: $FAIL"
(( FAIL == 0 )) || exit 1
exit 0
