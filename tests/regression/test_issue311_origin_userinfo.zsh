#!/bin/zsh
# Offline #311 regression: origin userinfo strip is AUTHORITY-only.
#
# Contract under test (_strip_origin_userinfo):
#   * userinfo in the authority is stripped (the #310 requirement);
#   * an @ later in the PATH is NOT treated as userinfo — the URL is returned
#     unchanged so host binding still fails closed (the #311 finding: the old
#     ${origin##*@} strip normalized a path-@ URL onto the configured host);
#   * clean and non-HTTPS URLs are unchanged.
#
# Fully offline: sources the wrapper with stubbed env; no Keychain or network.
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
check() {
  local label="$1" input="$2" expected="$3" got
  got=$(_strip_origin_userinfo "$input")
  if [[ "$got" == "$expected" ]]; then
    print "PASS: $label"; PASS=$((PASS + 1))
  else
    print "FAIL: $label"; print "  input:    $input"; print "  expected: $expected"; print "  got:      $got"
    FAIL=$((FAIL + 1))
  fi
}

# AC-1: userinfo in the authority strips to the clean host form
check "authority userinfo stripped" \
  "https://user:tok@gitlab.invalid/group/project.git" \
  "https://gitlab.invalid/group/project.git"

# AC-2: @ in the PATH must NOT normalize onto a foreign host (fail-closed unchanged)
check "path @ on foreign host unchanged" \
  "https://evil.example/x@gitlab.invalid/oelite/helios/nexus.git" \
  "https://evil.example/x@gitlab.invalid/oelite/helios/nexus.git"

# AC-2b: @ in the path of a CLEAN-host URL stays unchanged
check "path @ on clean host unchanged" \
  "https://gitlab.invalid/x@y/group/project.git" \
  "https://gitlab.invalid/x@y/group/project.git"

# clean URL unchanged
check "clean URL unchanged" \
  "https://gitlab.invalid/group/project.git" \
  "https://gitlab.invalid/group/project.git"

# SSH remote unchanged
check "ssh remote unchanged" \
  "git@gitlab.invalid:oelite/helios/nexus.git" \
  "git@gitlab.invalid:oelite/helios/nexus.git"

# userinfo-free @ in authority tail stays literal
check "authority without userinfo with path @" \
  "https://gitlab.invalid/a@b/c.git" \
  "https://gitlab.invalid/a@b/c.git"

print ""
print "Passed: $PASS  Failed: $FAIL"
(( FAIL == 0 )) || exit 1
exit 0
