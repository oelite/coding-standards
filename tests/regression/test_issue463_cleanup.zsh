#!/bin/zsh
# Offline #463/#166 regression: exact-MR local cleanup and startup boundary.
set -euo pipefail
wrapper="${0:A:h:h:h}/scripts/oelite-gitlab.sh"
repo=$(mktemp -d)
repo=${repo:A}
trap 'rm -rf -- "$repo"' EXIT
export OELITE_VALIDATE_PATS=false
source "$wrapper" help >/dev/null
mkdir "$repo/cli"
cp "$wrapper" "$repo/cli/oelite-gitlab.sh"
cat > "$repo/cli/oelite-gitlab-env.sh" <<'EOF'
print reached > "$LOADER_MARKER"
curl() { print reached > "$API_MARKER"; return 99; }
EOF
export LOADER_MARKER="$repo/loader" API_MARKER="$repo/api"
rc=0
out=$(zsh "$repo/cli/oelite-gitlab.sh" mr-merge oelite/test 15 --delete-source-branch 2>&1) || rc=$?
[[ $rc == 1 && "$out" == *preservation-only* && -s "$LOADER_MARKER" && ! -e "$API_MARKER" ]]
print 'PASS: CLI rejects deletion after startup without sending an MR request'

git -C "$repo" init -qb develop
git -C "$repo" -c user.name=Fixture -c user.email=fixture@example.invalid commit -q --allow-empty -m initial
printf '/.oe-scope\n/.git-worktree-owner\n/*.ignored\n' >> "$repo/.git/info/exclude"
git -C "$repo" remote add origin "$OELITE_GITLAB_HOST/oelite/test.git"
wt="$repo/.worktrees/daniel-459"
branch=feature/reviewed
ref="refs/heads/$branch"
git -C "$repo" worktree add -qb "$branch" "$wt"
sha=$(git -C "$wt" rev-parse HEAD)
print fixture > "$wt/.oe-scope"
print fixture > "$wt/.git-worktree-owner"
get_pat() { print fixture; }
api_get() {
  print -r -- "$1" >> "$repo/requests"
  _API_STATUS=200 _API_HEADERS='' _API_RESPONSE='[]'
  local mr_state=merged mr_sha="$sha" src_project=5 mr_id=15
  if [[ "$1" == /projects/oelite%2Ftest/merge_requests/15 ]]; then
    case "$scenario" in
      closed) mr_state=closed ;;
      not-found) _API_STATUS=404 ;;
      wrong-sha) mr_sha=0000000000000000000000000000000000000000 ;;
      cross-project) src_project=6 ;;
      wrong-iid) mr_id=16 ;;
    esac
    _API_RESPONSE="{\"iid\":$mr_id,\"state\":\"$mr_state\",\"sha\":\"$mr_sha\",\"project_id\":5,\"source_project_id\":$src_project,\"target_project_id\":5,\"source_branch\":\"$branch\"}"
    return 0
  fi
  [[ "$1" == '/projects/oelite%2Ftest/merge_requests?state=opened&scope=all&order_by=created_at&sort=asc&per_page=100&page='[12] ]] || return 99
  local pg=${1##*=} total=0 pages=1 next='' dst=develop src=other
  case "$scenario" in
    wrong-sha|closed|not-found|cross-project|wrong-iid) return 99 ;;
    transport) return 56 ;;
    http-error) _API_STATUS=503 ;;
    malformed) _API_RESPONSE='{' ;;
    non-list) _API_RESPONSE='{}' ;;
    malformed-item) total=1; _API_RESPONSE='[{}]' ;;
    missing-rows) total=1 ;;
    missing-headers) return 0 ;;
    targeting-page-two|clear-two-pages)
      total=101 pages=2
      if [[ "$pg" == 1 ]]; then
        next=2
        _API_RESPONSE=$(python3 -c 'import json; print(json.dumps([dict(iid=i, state="opened", source_project_id=5, target_project_id=5, source_branch="other", target_branch="develop") for i in range(20,120)]))')
      else
        [[ "$scenario" != targeting-page-two ]] || dst="$branch"
        _API_RESPONSE="[{\"iid\":120,\"state\":\"opened\",\"source_project_id\":6,\"target_project_id\":5,\"source_branch\":\"other\",\"target_branch\":\"$dst\"}]"
      fi ;;
    source-dependency)
      total=1
      _API_RESPONSE="[{\"iid\":77,\"state\":\"opened\",\"source_project_id\":5,\"target_project_id\":5,\"source_branch\":\"$branch\",\"target_branch\":\"$dst\"}]" ;;
  esac
  _API_HEADERS=$(printf 'x-page: %s\nx-per-page: 100\nx-total: %s\nx-total-pages: %s\nx-next-page: %s\n' "$pg" "$total" "$pages" "$next")
}
api_put() { return 99; }
api_post() { return 99; }
cleanup_fixture() { (cd "$repo" && cmd_worktree_cleanup daniel-459 --delete-branch --mr 15 --expect-sha "$sha"); }
refused() {
  : > "$repo/requests"
  if cleanup_fixture > "$repo/output" 2>&1 || [[ ! -d "$wt" ]] || ! git -C "$repo" show-ref --verify --quiet "$ref"; then
    print -u2 -- "FAIL: $scenario did not preserve the worktree and branch"
    return 1
  fi
  print -- "PASS: $scenario preserved worktree and branch"
}
for scenario in closed not-found wrong-sha wrong-iid cross-project transport http-error malformed non-list malformed-item missing-rows missing-headers source-dependency targeting-page-two; do
  refused
  if [[ "$scenario" == targeting-page-two ]]; then
    grep -q '&page=2$' "$repo/requests"
    grep -q 'Open MR !120' "$repo/output"
  fi
done
scenario=dirty
print untracked > "$wt/local"
refused
rm -- "$wt/local"
scenario=ignored
print ignored > "$wt/local.ignored"
refused
rm -- "$wt/local.ignored"
scenario=clear-two-pages
cleanup_fixture
[[ ! -d "$wt" ]]
! git -C "$repo" show-ref --verify --quiet "$ref" || exit 1
print 'PASS: fresh exact merge and complete two-page inventory permit local-only cleanup'
print 'Results: 18 passed, 0 failed'
