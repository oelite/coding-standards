#!/bin/zsh
# Offline !285 regression: running-job guard must enumerate ALL pages.
#
# Contract under test (cmd_pipeline_cancel_superseded on a RUNNING, SUPERSEDED
# pipeline):
#   * X-Total-Pages is read from the PAGE-1 headers, and every page is fetched;
#   * a non-interruptible job on ANY page refuses the cancel (SKIP) and names
#     the job — the page-1-only call this replaced would have cancelled a
#     pipeline whose protected job sat on page 2 (maya review D1, the same
#     fail-open class as the tag pagination bug fixed at bd5a2b8);
#   * unreadable / zero / over-cap page counts, a non-200 page, or an
#     unparseable page body all fail CLOSED with no cancel request;
#   * a fully interruptible multi-page pipeline is still cancellable;
#   * the classification row is printed AFTER the guard runs, so a refusal is
#     visible as SKIP in the table rather than a misleading SUPERSEDED row.
#
# Fully offline: HTTP is intercepted by a curl stub; no Keychain or network use.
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

PID=4242
MR_IID=7
PIPELINE_JSON='[{"id":'$PID',"ref":"refs/merge-requests/'$MR_IID'/head","sha":"aaaa1111","status":"running"}]'
MR_JSON='{"iid":'$MR_IID',"state":"closed","sha":"aaaa1111"}'

# ── Per-page job fixtures (JSON body + X-Total-Pages value). ──
PAGE1_BODY='[{"name":"docker-build-api","interruptible":true}]'
PAGE2_BODY='[{"name":"deploy:apex:uat","interruptible":false}]'
TOTAL_PAGES_HEADER='2'
PAGE2_STATUS=200

CURL_LOG="$repo/curl.log"
PAT_STUB="fixture-agent-token"
get_pat() { print -r -- "$PAT_STUB" }

curl() {
  local -a a=("$@")
  local i method='' headerfile='' tmpfile=''
  for (( i = 1; i <= $#a; i++ )); do
    case "${a[i]}" in
      -D) headerfile="${a[i+1]}" ;;
      -o) tmpfile="${a[i+1]}" ;;
      --request) method="${a[i+1]}" ;;
    esac
  done
  local endpoint=''
  for (( i = 1; i <= $#a; i++ )); do
    case "${a[i]}" in
      http://*|https://*) endpoint="${a[i]}"; break ;;
    esac
  done
  : > "$headerfile"
  if [[ "$method" == POST ]]; then
    : > "$tmpfile"
    print -r -- "POST $endpoint" >> "$CURL_LOG"
    print -n -- 201
    return 0
  fi
  print -r -- "GET $endpoint" >> "$CURL_LOG"

  local st=200 body='' total="$TOTAL_PAGES_HEADER"
  case "$endpoint" in
    */merge_requests/"$MR_IID")   body="$MR_JSON" ;;
    */repository/tags*)           body='[]' ;;
    */pipelines/"$PID"/jobs*)
      local pg=""
      if [[ "$endpoint" =~ 'page=([0-9]+)$' ]]; then
        pg="${match[1]}"
      fi
      case "$pg" in
        1) body="$PAGE1_BODY" ;;
        2) body="$PAGE2_BODY"; st="$PAGE2_STATUS" ;;
        *) st=404; body='' ;;
      esac
      ;;
    */pipelines*)                 body="$PIPELINE_JSON" ;;
    *)                            st=404; body='' ;;
  esac
  if [[ -n "$total" && "$total" != "NONE" ]]; then
    printf 'HTTP/1.1 %s\r\n\r\nx-total-pages: %s\r\n' "$st" "$total" > "$headerfile"
  else
    printf 'HTTP/1.1 %s\r\n\r\n' "$st" > "$headerfile"
  fi
  print -r -- "$body" > "$tmpfile"
  print -n -- "$st"
  return 0
}

run_cancel() {
  RC=0
  : > "$CURL_LOG"
  OUT="$(cmd_pipeline_cancel_superseded oelite/fixture/apex "$@" 2>&1)" || RC=$?
}
cancel_posts() { grep -c '^POST ' "$CURL_LOG" || true }
job_gets() { grep -c '/jobs' "$CURL_LOG" || true }

expect_skip() {
  local label="$1" needle="$2"
  if [[ "$OUT" == *"SKIP"* && "$OUT" == *"$needle"* ]]; then
    pass "$label refuses with: $needle"
  else
    fail "$label (expected SKIP containing [$needle]; got: $OUT)"
  fi
  if [[ "$(cancel_posts)" == "0" ]]; then
    pass "$label issued no cancel request"
  else
    fail "$label issued a cancel request"
  fi
}

# ── A. Protected job on page 2 must refuse, even with --apply. ──
TOTAL_PAGES_HEADER='2' PAGE2_STATUS=200
run_cancel --apply
expect_skip "page-2 non-interruptible job" "not provably interruptible: deploy:apex:uat"
if [[ "$(job_gets)" == "2" ]]; then
  pass "page-2 case fetched both job pages"
else
  fail "page-2 case fetched $(job_gets) job page(s), expected 2"
fi
if [[ "$OUT" == *"SUPERSEDED |"* ]]; then
  fail "refused pipeline still printed as SUPERSEDED in the table"
else
  pass "refused pipeline is not printed as SUPERSEDED"
fi

# ── B. All pages interruptible: still cancellable. ──
PAGE2_BODY='[{"name":"trivy-image-api","interruptible":true}]'
TOTAL_PAGES_HEADER='2' PAGE2_STATUS=200
run_cancel --apply
if [[ "$OUT" == *"Pipeline canceled (superseded): $PID"* && "$(cancel_posts)" == "1" ]]; then
  pass "interruptible multi-page pipeline cancelled (1 cancel POST)"
else
  fail "interruptible multi-page pipeline not cancelled (output: $OUT)"
fi

# ── C. Missing X-Total-Pages fails closed. ──
TOTAL_PAGES_HEADER='NONE'
run_cancel --apply
expect_skip "missing X-Total-Pages" "page count unreadable"

# ── D. Zero pages fails closed. ──
TOTAL_PAGES_HEADER='0'
run_cancel --apply
expect_skip "zero page count" "page count unreadable"

# ── E. Over-cap page count fails closed. ──
TOTAL_PAGES_HEADER='99'
run_cancel --apply
expect_skip "over-cap page count" "over cap"

# ── F. Non-200 on page 2 fails closed. ──
TOTAL_PAGES_HEADER='2' PAGE2_STATUS=500
run_cancel --apply
expect_skip "page-2 HTTP 500" "page 2 unavailable"

# ── G. Unparseable page 2 fails closed. ──
TOTAL_PAGES_HEADER='2' PAGE2_STATUS=200 PAGE2_BODY='{"not":"an array"}'
run_cancel --apply
expect_skip "unparseable page-2 body" "unparseable running-job page 2"

# ── H. Single page, fully interruptible: unchanged baseline behaviour. ──
TOTAL_PAGES_HEADER='1'
run_cancel --apply
if [[ "$OUT" == *"Pipeline canceled (superseded): $PID"* && "$(cancel_posts)" == "1" ]]; then
  pass "single-page interruptible pipeline still cancelled"
else
  fail "single-page interruptible pipeline not cancelled (output: $OUT)"
fi

print ""
print "=== $PASS passed, $FAIL failed ==="
(( FAIL == 0 ))