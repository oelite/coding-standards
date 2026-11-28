#!/usr/bin/env zsh
# Offline regression suite for #254 — durable identity audit + author-identity
# refusal for the shared GitLab wrapper.
#
# Contract under test:
#   * every identity-bearing command appends an `attempt` audit line BEFORE its
#     API call and an `outcome` line after it (a failed call still records the
#     attempt, marked failed);
#   * the log directory is created 0700 and the log file 0600;
#   * the read-only `identity-audit` command prints a value-free table, needs no
#     credential (it dispatches before the env loader) and never leaks a token;
#   * mr-approve refuses client-side when the claimed identity is the MR author,
#     before any approve request — and mr-comment is NOT restricted that way, so
#     an author can still post a disclosure;
#   * an unwritable audit log refuses the action before any request.
#
# Fully offline: the wrapper runs from a temp-dir copy with a stub environment,
# HTTP is intercepted by a curl stub, and the PAT comes from a stub get_pat.
# No Keychain, no network, no real audit-log write.

set -euo pipefail

SCRIPT_DIR="${0:A:h}"
WRAPPER="$SCRIPT_DIR/../oelite-gitlab.sh"
repo=$(mktemp -d)
repo=${repo:A}
trap 'rm -rf -- "$repo"' EXIT

export GIT_CONFIG_GLOBAL=/dev/null
export GIT_CONFIG_SYSTEM=/dev/null
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR \
      GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES \
      GIT_CONFIG_COUNT GIT_AUTHOR_NAME GIT_AUTHOR_EMAIL GIT_COMMITTER_NAME GIT_COMMITTER_EMAIL

mkdir -p "$repo/cli"
cp "$WRAPPER" "$repo/cli/oelite-gitlab.sh"
cat > "$repo/cli/oelite-gitlab-env.sh" <<'EOF'
print reached > "$LOADER_MARKER"
export OELITE_GITLAB_HOST="https://gitlab.invalid"
export OELITE_GITLAB_API="https://gitlab.invalid/api/v4"
EOF
export LOADER_MARKER="$repo/loader"
export OELITE_VALIDATE_PATS=false
export OPENCODE_SESSION_ID="ses_offline_fixture_254"
export OELITE_IDENTITY_AUDIT="$repo/state/identity-audit.log"
export OELITE_PAT_ETHAN="synthetic-pat-never-logged-254"

PASS=0
FAIL=0
pass() { print "PASS: $1"; PASS=$((PASS + 1)); }
fail() { print "FAIL: $1"; FAIL=$((FAIL + 1)); }
check() { # <condition-exit> <label>
  if eval "$1"; then pass "$2"; else fail "$2"; fi
}

source "$repo/cli/oelite-gitlab.sh" help >/dev/null
[[ -s "$LOADER_MARKER" ]]
print 'PASS: fixture startup loads only the stubbed environment'

# ── curl stub ────────────────────────────────────────────────────────────────
CURL_LOG="$repo/curl.log"
PAT_STUB="synthetic-pat-never-logged-254"
get_pat() { print -r -- "$PAT_STUB"; }

MR_AUTHOR="daniel.phanes"
MR_GET_STATUS=200
POST_STATUS=201
APPROVALS_BODY='{"approvals_required":0,"approved_by":[{"user":{"username":"ethan.phanes"}}]}'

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
  [[ -n "$headerfile" ]] && : > "$headerfile"
  if [[ "$method" == POST ]]; then
    local body; body="$(cat)"
    : > "$tmpfile"
    print -r -- "POST $endpoint body=$body" >> "$CURL_LOG"
    print -n -- "$POST_STATUS"
    return 0
  fi
  print -r -- "$method $endpoint" >> "$CURL_LOG"
  local st body
  case "$endpoint" in
    */merge_requests/*/approvals) st=200; body="$APPROVALS_BODY" ;;
    */merge_requests/*)           st="$MR_GET_STATUS"; body='{"iid":7,"sha":"'$HEAD_SHA'","author":{"username":"'"$MR_AUTHOR"'"}}' ;;
    */issues/*)                   st=200; body='{"iid":254}' ;;
    *)                            st=404; body='' ;;
  esac
  print -r -- "$body" > "$tmpfile"
  print -n -- "$st"
  return 0
}
HEAD_SHA='1111111111111111111111111111111111111111'

audit_reset() {
  : > "$CURL_LOG"
  rm -rf "$repo/state"
  MR_AUTHOR="daniel.phanes"
  MR_GET_STATUS=200
  POST_STATUS=201
}

log_has() { grep -Fq -- "$1" "$OELITE_IDENTITY_AUDIT"; }
log_lacks() { ! grep -Fq -- "$1" "$OELITE_IDENTITY_AUDIT"; }
post_count() { grep -c '^POST ' "$CURL_LOG" || true; }

file_mode() { # <path> — portable 0600/0700 mode probe (BSD then GNU stat)
  if stat -f '%Lp' "$1" >/dev/null 2>&1; then
    stat -f '%Lp' "$1"
  else
    stat -c '%a' "$1"
  fi
}

# ────────────────────────────────────────────────────────────────────────────
print '\n== #254: an identity-bearing action writes attempt + outcome lines =='
audit_reset
RC=0
OUT="$(cmd_issue_comment oelite/test/repo 254 ethan 'disclosure note' 2>&1)" || RC=$?
if [[ $RC -eq 0 ]]; then pass 'issue-comment succeeds against the stub'; else fail "issue-comment failed: $OUT"; fi
if [[ -f "$OELITE_IDENTITY_AUDIT" ]]; then pass 'audit log file created'; else fail 'audit log file missing'; fi
check 'log_has "event=attempt"' 'an attempt line is written'
check 'log_has "event=outcome"' 'an outcome line is written'
check 'log_has "cmd=issue-comment"' 'the subcommand is recorded'
check 'log_has "identity=ethan"' 'the claimed identity is recorded'
check 'log_has "target=oelite/test/repo #254"' 'the target is recorded'
check 'log_has "session=ses_offline_fixture_254"' 'the invoking session id is recorded'
check 'log_has "outcome=ok"' 'the outcome is recorded as ok'
check '[[ "$(grep -c "^POST " "$CURL_LOG")" == "1" ]]' 'exactly one API POST was sent'

print '\n== #254: audit directory 0700 and log file 0600 =='
check '[[ "$(file_mode "$repo/state")" == "700" ]]' 'audit directory mode is 0700'
check '[[ "$(file_mode "$OELITE_IDENTITY_AUDIT")" == "600" ]]' 'audit file mode is 0600'

print '\n== #254: no token material reaches the log or the read-back output =='
check 'log_lacks "$PAT_STUB"' 'synthetic PAT value absent from the audit log'
check 'log_lacks "PRIVATE-TOKEN"' 'no request header material in the audit log'
AUDIT_OUT="$(zsh "$repo/cli/oelite-gitlab.sh" identity-audit --last 5 2>&1)"
check '[[ "$AUDIT_OUT" != *"$PAT_STUB"* ]]' 'read-back output carries no PAT value'
check '[[ "$AUDIT_OUT" == *"issue-comment"* && "$AUDIT_OUT" == *"ethan"* && "$AUDIT_OUT" == *"ok"* ]]' 'read-back table names subcommand, identity and outcome'
check '[[ "$AUDIT_OUT" == *"TIMESTAMP"* && "$AUDIT_OUT" == *"OUTCOME"* ]]' 'read-back prints a labelled table'
check '[[ "$AUDIT_OUT" == *"oelite/test/repo #254"* ]]' 'read-back prints the target'
rm -f "$repo/loader-audit"
LOADER_MARKER="$repo/loader-audit" zsh "$repo/cli/oelite-gitlab.sh" identity-audit >/dev/null 2>&1 || true
check '[[ ! -e "$repo/loader-audit" ]]' 'read-back needs no credential loader (no PAT validation, no network)'

print '\n== #254: read-back filters by identity and target =='
cmd_issue_comment oelite/test/repo 254 maya 'second note' >/dev/null 2>&1 || true
FILTERED="$(zsh "$repo/cli/oelite-gitlab.sh" identity-audit --identity maya 2>&1)"
check '[[ "$FILTERED" == *"maya"* ]]' 'identity filter returns the matching row'
check '[[ "$FILTERED" != *"disclosure note"* ]]' 'identity filter never echoes note bodies'
TARGETED="$(zsh "$repo/cli/oelite-gitlab.sh" identity-audit --target '#254' 2>&1)"
check '[[ "$TARGETED" == *"oelite/test/repo #254"* ]]' 'target filter matches the recorded target'
NOTARGET="$(zsh "$repo/cli/oelite-gitlab.sh" identity-audit --target 'no-such-target-xyz' 2>&1)"
check '[[ "$NOTARGET" != *"issue-comment"* ]]' 'target filter excludes non-matching rows'

print '\n== #254: a failed API call still records the attempt as failed =='
audit_reset
POST_STATUS=500
RC=0
OUT="$(cmd_issue_comment oelite/test/repo 254 ethan 'failing note' 2>&1)" || RC=$?
if [[ $RC -ne 0 ]]; then pass 'failed API call exits non-zero'; else fail 'failed API call exited 0'; fi
check 'log_has "cmd=issue-comment"' 'a failed attempt is still logged'
check 'log_has "outcome=failed"' 'the failed outcome is recorded'
check '[[ "$(post_count)" == "1" ]]' 'the failing request was attempted once'

print '\n== #254: mr-approve refuses when the claimed identity is the MR author =='
audit_reset
MR_AUTHOR="ethan.phanes"
RC=0
OUT="$(cmd_mr_approve oelite/test/repo 7 ethan 2>&1)" || RC=$?
if [[ $RC -ne 0 ]]; then pass 'author self-approval refused'; else fail 'author self-approval was accepted'; fi
check '[[ "$OUT" == *"author_identity_refused"* ]]' 'refusal is named author_identity_refused'
check '[[ "$OUT" == *"ethan.phanes"* ]]' 'refusal names the author identity'
check '[[ "$(post_count)" == "0" ]]' 'no approval request was sent'
check 'log_has "cmd=mr-approve"' 'the refused approval attempt is audited'
check 'log_has "outcome=failed"' 'the refused approval outcome is audited'

print '\n== #254: a non-author approval still works =='
audit_reset
MR_AUTHOR="daniel.phanes"
RC=0
OUT="$(cmd_mr_approve oelite/test/repo 7 ethan 2>&1)" || RC=$?
if [[ $RC -eq 0 ]]; then pass 'non-author approval succeeds'; else fail "non-author approval failed: $OUT"; fi
check '[[ "$(post_count)" == "1" ]]' 'the non-author approval POSTs once'
check 'log_has "outcome=ok"' 'the approval outcome is audited as ok'

print '\n== #254: mr-comment is NOT author-restricted (disclosures stay postable) =='
audit_reset
MR_AUTHOR="ethan.phanes"
RC=0
OUT="$(cmd_mr_comment oelite/test/repo 7 ethan 'author disclosure' 2>&1)" || RC=$?
if [[ $RC -eq 0 ]]; then pass 'the MR author can post a comment'; else fail "author comment blocked: $OUT"; fi
check '[[ "$(post_count)" == "1" ]]' 'the author comment reaches the API'

print '\n== #254: an unwritable audit log refuses the action before any request =='
audit_reset
OLD_AUDIT="$OELITE_IDENTITY_AUDIT"
export OELITE_IDENTITY_AUDIT="/dev/null/cannot/write.log"
RC=0
OUT="$(cmd_issue_comment oelite/test/repo 254 ethan 'never sent' 2>&1)" || RC=$?
if [[ $RC -ne 0 ]]; then pass 'unwritable audit log refuses the action'; else fail 'unwritable audit log was ignored'; fi
check '[[ "$OUT" == *"identity_audit_unavailable"* ]]' 'refusal is named identity_audit_unavailable'
check '[[ "$(post_count)" == "0" ]]' 'no request was sent without an audit record'
export OELITE_IDENTITY_AUDIT="$OLD_AUDIT"

print ''
print "Results: $PASS passed, $FAIL failed"
[[ $FAIL -eq 0 ]]
