#!/usr/bin/env bash
# =============================================================================
# verify-uat-deployed.sh — Artifact Continuity Check (Ethan / DevOps)
#
# Enforces GIT-WORKFLOW-STANDARDS.md §2.1.2 Rule 4 & Audit Item B6.
# Fails closed (exit 1) if the candidate image/commit SHA was never deployed
# to the UAT environment. READ-ONLY — never writes to a cluster or the API.
#
# Supported backends (via UAT_CHECK_BACKEND):
#   - kubectl (default): queries running deployments in oelite-uat for
#                        the annotation 'oelite.io/sha'
#   - gitlab: queries the GitLab Deployments API for the 'uat' environment
#             (paginated — per_page=100 with an X-Next-Page walk under a
#             finite UAT_DEPLOYMENTS_MAX_PAGES bound, so an older valid
#             deployment beyond page 1 is never missed; kortex !499,
#             Maya review 128912)
#
# Fail-closed invariants (issue #195, backport of kortex !499 hardening):
#   - The SHA argument is shape-validated (^[0-9a-fA-F]{7,64}$) BEFORE it is
#     used in any query pattern (no regex metacharacter can enter the check).
#   - The gitlab backend matches EXACTLY on the JSON "sha" field — never a
#     loose substring (a short SHA could otherwise match an unrelated value).
#   - The pagination walk fails closed on: exhausting the page bound, a
#     non-numeric X-Next-Page header, a non-monotonic (cyclic) next page,
#     or an empty/failed page response.
#   - The token is used ONLY inside the curl header array; neither the token
#     nor any response body is echoed on any path.
#
# Self-test mode:
#   verify-uat-deployed.sh --test
#
# Consuming repos (vendored copies / CI): the verify:uat-deployed CI job
# should pin its image to alpine:3.22.2 (never :latest) with a bash+curl
# presence check — see infrastructure/oelite-stack/README.md.
# =============================================================================
set -euo pipefail

run_self_test() {
  local test_count=0
  local pass_count=0

  assert_eq() {
    local expected="$1"
    local actual="$2"
    local msg="$3"
    test_count=$((test_count + 1))
    if [[ "$expected" == "$actual" ]]; then
      pass_count=$((pass_count + 1))
      echo "  [PASS] $msg"
    else
      echo "  [FAIL] $msg (expected: $expected, got: $actual)" >&2
      return 1
    fi
  }

  echo "Running verify-uat-deployed.sh self-tests..."

  # Test 1: Empty SHA should exit with usage error (exit 1)
  local rc=0
  ("$0" "" >/dev/null 2>&1) || rc=$?
  assert_eq "1" "$rc" "Empty SHA fails with exit code 1"

  # Test 2: Mock kubectl backend — SHA present in annotations -> exit 0
  local mock_dir
  mock_dir="$(mktemp -d "${TMPDIR:-/tmp}/verify-uat-test.XXXXXX")"
  cat <<'MOCK' > "$mock_dir/kubectl"
#!/usr/bin/env bash
if [[ "$*" == *"get deploy"* ]]; then
  echo "abc1234def5678 7890abcdef1234"
  exit 0
fi
exit 0
MOCK
  chmod +x "$mock_dir/kubectl"

  rc=0
  (
    export PATH="$mock_dir:$PATH"
    export UAT_CHECK_BACKEND=kubectl
    export PHANES_K8S="/fake/kubeconfig"
    "$0" "abc1234def5678" >/dev/null 2>&1
  ) || rc=$?
  assert_eq "0" "$rc" "kubectl backend: SHA present succeeds (exit 0)"

  # Test 3: Mock kubectl backend — SHA absent -> exit 1
  rc=0
  (
    export PATH="$mock_dir:$PATH"
    export UAT_CHECK_BACKEND=kubectl
    export PHANES_K8S="/fake/kubeconfig"
    "$0" "deadbeef9999" >/dev/null 2>&1
  ) || rc=$?
  assert_eq "1" "$rc" "kubectl backend: SHA absent fails (exit 1)"

  # Test 4: Mock gitlab backend — SHA present on page 1 -> exit 0
  cat <<'MOCK_CURL' > "$mock_dir/curl"
#!/usr/bin/env bash
# Mock GitLab API response (single page, no X-Next-Page header)
cat <<'JSON'
[
  {"id": 1, "sha": "abc1234def5678", "status": "success", "environment": {"name": "uat"}},
  {"id": 2, "sha": "11112222333344", "status": "success", "environment": {"name": "uat"}}
]
JSON
exit 0
MOCK_CURL
  chmod +x "$mock_dir/curl"

  rc=0
  (
    export PATH="$mock_dir:$PATH"
    export UAT_CHECK_BACKEND=gitlab
    export CI_API_V4_URL="https://code.phanes.ltd/api/v4"
    export CI_PROJECT_ID="123"
    export GITLAB_TOKEN="mock-token"
    "$0" "abc1234def5678" >/dev/null 2>&1
  ) || rc=$?
  assert_eq "0" "$rc" "gitlab backend: SHA present succeeds (exit 0)"

  # Test 5: Mock gitlab backend — SHA absent -> exit 1
  rc=0
  (
    export PATH="$mock_dir:$PATH"
    export UAT_CHECK_BACKEND=gitlab
    export CI_API_V4_URL="https://code.phanes.ltd/api/v4"
    export CI_PROJECT_ID="123"
    export GITLAB_TOKEN="mock-token"
    "$0" "deadbeef9999" >/dev/null 2>&1
  ) || rc=$?
  assert_eq "1" "$rc" "gitlab backend: SHA absent fails (exit 1)"

  # Test 6: Mock gitlab backend — target SHA only on page 2 -> exit 0
  # (pagination walk must find an older valid UAT deployment beyond page 1;
  # kortex !499, Maya review 128912)
  cat <<'MOCK_CURL_PAGED' > "$mock_dir/curl"
#!/usr/bin/env bash
headers_file=""
page="1"
prev=""
for arg in "$@"; do
  [[ "$prev" == "-D" ]] && headers_file="$arg"
  [[ "$arg" == page=* ]] && page="${arg#page=}"
  prev="$arg"
done
if [[ -n "$headers_file" ]]; then
  if [[ "$page" == "1" ]]; then
    printf 'x-next-page: 2\r\n' > "$headers_file"
  else
    printf '\r\n' > "$headers_file"
  fi
fi
if [[ "$page" == "1" ]]; then
  cat <<'JSON'
[
  {"id": 9, "sha": "99998888777766", "status": "success", "environment": {"name": "uat"}}
]
JSON
else
  cat <<'JSON'
[
  {"id": 1, "sha": "abc1234def5678", "status": "success", "environment": {"name": "uat"}}
]
JSON
fi
exit 0
MOCK_CURL_PAGED
  chmod +x "$mock_dir/curl"

  rc=0
  (
    export PATH="$mock_dir:$PATH"
    export UAT_CHECK_BACKEND=gitlab
    export CI_API_V4_URL="https://code.phanes.ltd/api/v4"
    export CI_PROJECT_ID="123"
    export GITLAB_TOKEN="mock-token"
    "$0" "abc1234def5678" >/dev/null 2>&1
  ) || rc=$?
  assert_eq "0" "$rc" "gitlab backend: SHA on page 2 succeeds (pagination)"

  # Test 7: Mock gitlab backend — SHA on no page -> exit 1 (still fail-closed)
  rc=0
  (
    export PATH="$mock_dir:$PATH"
    export UAT_CHECK_BACKEND=gitlab
    export CI_API_V4_URL="https://code.phanes.ltd/api/v4"
    export CI_PROJECT_ID="123"
    export GITLAB_TOKEN="mock-token"
    "$0" "deadbeef9999" >/dev/null 2>&1
  ) || rc=$?
  assert_eq "1" "$rc" "gitlab backend: SHA absent across pages fails (exit 1)"

  # Test 8: Non-hexadecimal SHA is rejected before any API call (fail closed;
  # keeps the value safe to interpolate into the exact-match pattern)
  rc=0
  (
    export PATH="$mock_dir:$PATH"
    export UAT_CHECK_BACKEND=gitlab
    export CI_API_V4_URL="https://code.phanes.ltd/api/v4"
    export CI_PROJECT_ID="123"
    export GITLAB_TOKEN="mock-token"
    "$0" 'abc.*def' >/dev/null 2>&1
  ) || rc=$?
  assert_eq "1" "$rc" "Invalid SHA shape fails with exit code 1"

  # Test 9: Mock gitlab backend — non-numeric X-Next-Page header -> exit 1
  # (fail closed rather than trusting a malformed pagination header)
  cat <<'MOCK_CURL_BADHEADER' > "$mock_dir/curl"
#!/usr/bin/env bash
headers_file=""
prev=""
for arg in "$@"; do
  [[ "$prev" == "-D" ]] && headers_file="$arg"
  prev="$arg"
done
if [[ -n "$headers_file" ]]; then
  printf 'x-next-page: not-a-number\r\n' > "$headers_file"
fi
cat <<'JSON'
[
  {"id": 9, "sha": "99998888777766", "status": "success", "environment": {"name": "uat"}}
]
JSON
exit 0
MOCK_CURL_BADHEADER
  chmod +x "$mock_dir/curl"

  rc=0
  (
    export PATH="$mock_dir:$PATH"
    export UAT_CHECK_BACKEND=gitlab
    export CI_API_V4_URL="https://code.phanes.ltd/api/v4"
    export CI_PROJECT_ID="123"
    export GITLAB_TOKEN="mock-token"
    "$0" "deadbeef9999" >/dev/null 2>&1
  ) || rc=$?
  assert_eq "1" "$rc" "gitlab backend: non-numeric X-Next-Page fails (exit 1)"

  # Test 10: Mock gitlab backend — empty/failed page response -> exit 1
  # (fail closed on a transport failure or empty body, never pass open)
  cat <<'MOCK_CURL_EMPTY' > "$mock_dir/curl"
#!/usr/bin/env bash
exit 0
MOCK_CURL_EMPTY
  chmod +x "$mock_dir/curl"

  rc=0
  (
    export PATH="$mock_dir:$PATH"
    export UAT_CHECK_BACKEND=gitlab
    export CI_API_V4_URL="https://code.phanes.ltd/api/v4"
    export CI_PROJECT_ID="123"
    export GITLAB_TOKEN="mock-token"
    "$0" "deadbeef9999" >/dev/null 2>&1
  ) || rc=$?
  assert_eq "1" "$rc" "gitlab backend: empty response fails (exit 1)"

  rm -rf "$mock_dir"

  echo "Self-tests completed: $pass_count/$test_count passed."
  if [[ "$test_count" -ne "$pass_count" ]]; then
    return 1
  fi
  return 0
}

if [[ "${1:-}" == "--test" ]]; then
  run_self_test
  exit 0
fi

SHA="${1:-}"
if [[ -z "$SHA" ]]; then
  echo "Usage: verify-uat-deployed.sh <sha>" >&2
  echo "       verify-uat-deployed.sh --test" >&2
  exit 1
fi

# Commit SHAs are hexadecimal. Shape-validate BEFORE the value is used in any
# match pattern or interpolated into any query: no regex metacharacter can
# enter the check and obvious operator errors fail closed early.
if [[ ! "$SHA" =~ ^[0-9a-fA-F]{7,64}$ ]]; then
  echo "ERROR: Invalid commit SHA '$SHA' (expected 7-64 hexadecimal characters)." >&2
  exit 1
fi

BACKEND="${UAT_CHECK_BACKEND:-kubectl}"

case "$BACKEND" in
  kubectl)
    # Check running deployments in the oelite-uat namespace for the oelite.io/sha annotation.
    # Accepts $PHANES_K8S env var as kubeconfig if defined.
    KUBECTL_CMD=(kubectl)
    if [[ -n "${PHANES_K8S:-}" && -f "${PHANES_K8S}" ]]; then
      KUBECTL_CMD+=(--kubeconfig "$PHANES_K8S")
    fi

    NAMESPACE="${UAT_NAMESPACE:-oelite-uat}"

    DEPLOYED_SHAS="$("${KUBECTL_CMD[@]}" -n "$NAMESPACE" \
      get deploy -o jsonpath='{.items[*].metadata.annotations.oelite\.io/sha}' 2>/dev/null || true)"

    if [[ -z "$DEPLOYED_SHAS" ]] || ! echo "$DEPLOYED_SHAS" | grep -q "$SHA"; then
      echo "ERROR: Image/Commit SHA '$SHA' was never deployed to UAT ($NAMESPACE)." >&2
      echo "       Artifact continuity check failed (GIT-WORKFLOW-STANDARDS.md §2.1.2 rule 4)." >&2
      exit 1
    fi
    ;;

  gitlab)
    # Check GitLab Environments / Deployments API for project's UAT environment.
    # READ-ONLY — no cluster writes. This is the production-deploy fail-closed gate.
    API_URL="${CI_API_V4_URL:-https://code.phanes.ltd/api/v4}"
    PROJECT_ID="${CI_PROJECT_ID:-}"
    TOKEN="${GITLAB_TOKEN:-${CI_JOB_TOKEN:-}}"

    if [[ -z "$PROJECT_ID" ]]; then
      echo "ERROR: CI_PROJECT_ID is required when UAT_CHECK_BACKEND=gitlab" >&2
      exit 1
    fi

    # The token lives ONLY inside the curl header array below — never echoed,
    # never written to a file, never part of the URL.
    CURL_AUTH=()
    if [[ -n "$TOKEN" ]]; then
      if [[ -n "${CI_JOB_TOKEN:-}" && "$TOKEN" == "$CI_JOB_TOKEN" ]]; then
        CURL_AUTH=(-H "JOB-TOKEN: $TOKEN")
      else
        CURL_AUTH=(-H "PRIVATE-TOKEN: $TOKEN")
      fi
    fi

    # Pagination (kortex !499 hardening, Maya review 128912): walk the results
    # pages with per_page + X-Next-Page so an older valid UAT deployment beyond
    # page 1 is never missed. The walk is bounded (UAT_DEPLOYMENTS_MAX_PAGES)
    # and fails closed on: bound exhaustion, a non-numeric next-page header,
    # a non-monotonic (cyclic) next page, or an empty/failed page response.
    PER_PAGE="${UAT_DEPLOYMENTS_PER_PAGE:-100}"
    MAX_PAGES="${UAT_DEPLOYMENTS_MAX_PAGES:-20}"
    if [[ ! "$PER_PAGE" =~ ^[0-9]+$ ]] || [[ ! "$MAX_PAGES" =~ ^[0-9]+$ ]] \
      || [[ "$PER_PAGE" -lt 1 ]] || [[ "$MAX_PAGES" -lt 1 ]]; then
      echo "ERROR: UAT_DEPLOYMENTS_PER_PAGE and UAT_DEPLOYMENTS_MAX_PAGES must be positive integers." >&2
      exit 1
    fi

    HEADERS_FILE="$(mktemp "${TMPDIR:-/tmp}/verify-uat-headers.XXXXXX")"
    trap 'rm -f "$HEADERS_FILE"' EXIT

    SHA_DEPLOYED=0
    PAGE=1
    while :; do
      RESPONSE="$(curl -s -f -D "$HEADERS_FILE" "${CURL_AUTH[@]}" \
        -G --data-urlencode "environment=uat" --data-urlencode "status=success" \
        --data-urlencode "order_by=id" --data-urlencode "sort=desc" \
        --data-urlencode "per_page=${PER_PAGE}" --data-urlencode "page=${PAGE}" \
        "${API_URL}/projects/${PROJECT_ID}/deployments" 2>/dev/null || true)"

      if [[ -z "$RESPONSE" ]]; then
        echo "ERROR: GitLab Deployments API query failed for environment 'uat' (page ${PAGE})." >&2
        exit 1
      fi

      # Exact match on the JSON "sha" field — never a loose substring (a short
      # SHA could otherwise match an unrelated value elsewhere in the page).
      # The SHA is hex-validated above, so the interpolated pattern cannot
      # contain regex metacharacters.
      if printf '%s' "$RESPONSE" | grep -Eq "\"sha\"[[:space:]]*:[[:space:]]*\"${SHA}\""; then
        SHA_DEPLOYED=1
        break
      fi

      NEXT_PAGE="$(awk -F': *' 'tolower($1) == "x-next-page" { gsub(/\r/, "", $2); print $2 }' \
        "$HEADERS_FILE" | tail -n 1)"
      if [[ -z "$NEXT_PAGE" ]]; then
        break
      fi
      if [[ ! "$NEXT_PAGE" =~ ^[0-9]+$ ]]; then
        echo "ERROR: Unexpected pagination header from GitLab Deployments API." >&2
        exit 1
      fi
      if [[ "$NEXT_PAGE" -le "$PAGE" ]]; then
        echo "ERROR: Non-monotonic pagination header from GitLab Deployments API (page ${PAGE} -> ${NEXT_PAGE})." >&2
        exit 1
      fi
      if [[ "$NEXT_PAGE" -gt "$MAX_PAGES" ]]; then
        echo "ERROR: Exhausted ${MAX_PAGES} deployment pages without finding SHA '$SHA'." >&2
        echo "       Artifact continuity check failed (GIT-WORKFLOW-STANDARDS.md §2.1.2 rule 4)." >&2
        exit 1
      fi
      PAGE="$NEXT_PAGE"
    done

    if [[ "$SHA_DEPLOYED" -ne 1 ]]; then
      echo "ERROR: Image/Commit SHA '$SHA' was never deployed to UAT (GitLab environment: uat)." >&2
      echo "       Artifact continuity check failed (GIT-WORKFLOW-STANDARDS.md §2.1.2 rule 4)." >&2
      exit 1
    fi
    ;;

  *)
    echo "ERROR: Unsupported UAT_CHECK_BACKEND '$BACKEND'. Supported values: kubectl, gitlab" >&2
    exit 1
    ;;
esac

echo "OK: Image/Commit SHA '$SHA' verified as deployed to UAT ($BACKEND backend)."
exit 0
