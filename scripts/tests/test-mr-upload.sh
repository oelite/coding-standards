#!/usr/bin/env zsh
# Offline suite for the `mr-upload` wrapper verb (issue #213).
#
# Covers the security posture of cmd_mr_upload with NO network access and NO
# real uploads:
#   * happy path — one request, uploads endpoint of the NAMED project only,
#     markdown links emitted
#   * fail-closed — non-2xx HTTP, transport failure, unreadable/missing file,
#     oversized file, unsafe form-parsing paths, non-namespaced project path
#   * secret hygiene — the PAT and header material never reach stdout/stderr,
#     response bodies are never dumped
#   * sanitization — only a single image/link with an http(s) or site-relative
#     URL is emitted; injected or foreign-target markdown is refused
#
# The harness sources the wrapper (synthetic credentials via a stubbed
# `security`) and stubs `curl` at the function level, so cmd_mr_upload's
# direct curl call is intercepted. Every request the verb makes is logged and
# asserted against the endpoint guard.

set -euo pipefail

SCRIPT_DIR="${0:A:h}"
WRAPPER="$SCRIPT_DIR/../oelite-gitlab.sh"

PASS=0
FAIL=0
pass() { print -P "  %F{green}[PASS]%f $1"; PASS=$((PASS + 1)); }
fail() { print -P "  %F{red}[FAIL]%f $1"; FAIL=$((FAIL + 1)); }

TMPROOT="$(mktemp -d "${TMPDIR:-/tmp}/oelite-mr-upload-test.XXXXXX")"
trap 'rm -rf "$TMPROOT"' EXIT

PAT='offline-mr-upload-fixture'

# Supply only synthetic credentials when the wrapper sources its environment.
security() {
  [[ "$1" == find-generic-password ]] || return 1
  print -r -- "$PAT"
}
export OELITE_VALIDATE_PATS=false

source "$WRAPPER" help >/dev/null

# curl stub: logs every invocation, returns a configurable HTTP code / rc and
# writes a configurable response body to the -o target.
CURL_LOG="$TMPROOT/curl.log"
: > "$CURL_LOG"
CURL_STUB_CODE='201'
CURL_STUB_RC=0
CURL_STUB_RESPONSE='{"alt":"evidence.png","url":"/uploads/-/system/project/42/abc/evidence.png","markdown":"![evidence.png](/uploads/-/system/project/42/abc/evidence.png)"}'

curl() {
  print -r -- "$@" >> "$CURL_LOG"
  (( CURL_STUB_RC != 0 )) && return "$CURL_STUB_RC"
  local -a args=("$@")
  local i body=""
  for ((i = 1; i <= $#args; i++)); do
    [[ "${args[$i]}" == "-o" ]] && body="${args[$((i + 1))]}"
  done
  if [[ -n "$body" ]]; then
    print -r -- "$CURL_STUB_RESPONSE" > "$body"
  fi
  print -r -- "$CURL_STUB_CODE"
  return 0
}

reset_stub() {
  CURL_STUB_CODE='201'
  CURL_STUB_RC=0
  CURL_STUB_RESPONSE='{"alt":"evidence.png","url":"/uploads/-/system/project/42/abc/evidence.png","markdown":"![evidence.png](/uploads/-/system/project/42/abc/evidence.png)"}'
}

requests() {
  local n
  n=$(grep -c "$OELITE_GITLAB_API/projects/" "$CURL_LOG" 2>/dev/null)
  print -r -- "${n:-0}"
}

# Fixture files
GOOD="$TMPROOT/evidence.png"
print -r -- 'fake png bytes' > "$GOOD"
SECOND="$TMPROOT/second.txt"
print -r -- 'more evidence' > "$SECOND"

# ---------------------------------------------------------------------------
# T1 — happy path: exactly one request to the named project's uploads endpoint
# ---------------------------------------------------------------------------
reset_stub
: > "$CURL_LOG"
RC=0
OUT=$(cmd_mr_upload oelite/test/project ethan "$GOOD" 2>&1) || RC=$?
REQ_URL=$(grep -o "$OELITE_GITLAB_API/projects/[^\" ]*/uploads" "$CURL_LOG" | head -1)
if [[ $RC -eq 0 ]] && [[ "$OUT" == *'---MARKDOWN---'* ]] &&
   [[ "$OUT" == *'![evidence.png](/uploads/-/system/project/42/abc/evidence.png)'* ]] &&
   [[ "$REQ_URL" == "$OELITE_GITLAB_API/projects/oelite%2Ftest%2Fproject/uploads" ]] &&
   [[ $(requests) -eq 1 ]]; then
  pass "T1 happy path: one request to the named project's uploads endpoint, markdown emitted"
else
  fail "T1 got rc=$RC out=$OUT url=$REQ_URL reqs=$(requests)"
fi

# ---------------------------------------------------------------------------
# T2 — PAT hygiene: credential and header material never reach stdout/stderr
# ---------------------------------------------------------------------------
if [[ "$OUT" != *"$PAT"* && "$OUT" != *'PRIVATE-TOKEN'* ]]; then
  pass "T2 no PAT or header material in stdout/stderr"
else
  fail "T2 credential leaked into output: $OUT"
fi

# ---------------------------------------------------------------------------
# T3 — multi-file happy path: one request per file, links in order
# ---------------------------------------------------------------------------
reset_stub
: > "$CURL_LOG"
RC=0
OUT=$(cmd_mr_upload oelite/test/project ethan "$GOOD" "$SECOND" 2>&1) || RC=$?
if [[ $RC -eq 0 ]] && [[ $(requests) -eq 2 ]] &&
   [[ "$OUT" == *'![evidence.png](/uploads/-/system/project/42/abc/evidence.png)'* ]] &&
   [[ "$OUT" == *"$SECOND"* ]]; then
  pass "T3 multi-file: one request per file, both links emitted"
else
  fail "T3 got rc=$RC out=$OUT reqs=$(requests)"
fi

# ---------------------------------------------------------------------------
# T4 — non-2xx fails closed: no markdown emitted, response body NOT dumped
# ---------------------------------------------------------------------------
reset_stub
CURL_STUB_CODE='404'
CURL_STUB_RESPONSE='{"message":"404 Evidence Not Found","secret_body_marker":"NEVER-DUMP-ME"}'
RC=0
OUT=$(cmd_mr_upload oelite/test/project ethan "$GOOD" 2>&1) || RC=$?
if [[ $RC -ne 0 ]] && [[ "$OUT" != *'---MARKDOWN---'* ]] &&
   [[ "$OUT" == *'HTTP 404'* ]] && [[ "$OUT" != *'NEVER-DUMP-ME'* ]] &&
   [[ "$OUT" != *'404 Evidence Not Found'* ]]; then
  pass "T4 non-2xx: fail closed, classified, response body never dumped"
else
  fail "T4 got rc=$RC out=$OUT"
fi

# ---------------------------------------------------------------------------
# T5 — transport failure fails closed (curl rc, no status line)
# ---------------------------------------------------------------------------
reset_stub
CURL_STUB_RC=7
CURL_STUB_CODE=''
RC=0
OUT=$(cmd_mr_upload oelite/test/project ethan "$GOOD" 2>&1) || RC=$?
if [[ $RC -ne 0 ]] && [[ "$OUT" != *'---MARKDOWN---'* ]] &&
   [[ "$OUT" == *'transport level'* ]]; then
  pass "T5 transport failure: fail closed with transport classification"
else
  fail "T5 got rc=$RC out=$OUT"
fi

# ---------------------------------------------------------------------------
# T6 — oversized file refused BEFORE any network call
# ---------------------------------------------------------------------------
reset_stub
BIG="$TMPROOT/big.bin"
dd if=/dev/zero of="$BIG" bs=1048576 count=2 2>/dev/null
: > "$CURL_LOG"
OELITE_MR_UPLOAD_MAX_MB=1
RC=0
OUT=$(cmd_mr_upload oelite/test/project ethan "$BIG" 2>&1) || RC=$?
OELITE_MR_UPLOAD_MAX_MB=50
if [[ $RC -ne 0 ]] && [[ "$OUT" == *'MB cap'* ]] && [[ $(requests) -eq 0 ]]; then
  pass "T6 oversized file refused before any request"
else
  fail "T6 got rc=$RC out=$OUT reqs=$(requests)"
fi

# ---------------------------------------------------------------------------
# T7 — curl --form parser hazards refused before any network call
# ---------------------------------------------------------------------------
reset_stub
: > "$CURL_LOG"
HAZARD="$TMPROOT/semi;colon.png"
print -r -- 'x' > "$HAZARD"
RC=0
OUT=$(cmd_mr_upload oelite/test/project ethan "$HAZARD" 2>&1) || RC=$?
if [[ $RC -ne 0 ]] && [[ "$OUT" == *'unsafe upload path'* ]] && [[ $(requests) -eq 0 ]]; then
  pass "T7 ';' in path refused before any request"
else
  fail "T7 got rc=$RC out=$OUT reqs=$(requests)"
fi

reset_stub
: > "$CURL_LOG"
RC=0
OUT=$(cmd_mr_upload oelite/test/project ethan "$TMPROOT/does-not-exist.png" 2>&1) || RC=$?
if [[ $RC -ne 0 ]] && [[ "$OUT" == *'Not a readable file'* ]] && [[ $(requests) -eq 0 ]]; then
  pass "T7b missing file refused before any request"
else
  fail "T7b got rc=$RC out=$OUT reqs=$(requests)"
fi

# ---------------------------------------------------------------------------
# T8 — endpoint guard: non-namespaced / traversal project paths refused
# ---------------------------------------------------------------------------
reset_stub
: > "$CURL_LOG"
RC=0
OUT=$(cmd_mr_upload not-namespaced ethan "$GOOD" 2>&1) || RC=$?
if [[ $RC -ne 0 ]] && [[ "$OUT" == *'namespaced project path'* ]] && [[ $(requests) -eq 0 ]]; then
  pass "T8 non-namespaced project path refused"
else
  fail "T8 got rc=$RC out=$OUT reqs=$(requests)"
fi

reset_stub
: > "$CURL_LOG"
RC=0
OUT=$(cmd_mr_upload oelite/../secret ethan "$GOOD" 2>&1) || RC=$?
if [[ $RC -ne 0 ]] && [[ $(requests) -eq 0 ]] &&
   [[ "$OUT" == *'path-traversal'* || "$OUT" == *'namespaced project path'* ]]; then
  pass "T8b traversal segment in project path refused before any request"
else
  fail "T8b got rc=$RC out=$OUT reqs=$(requests)"
fi

# ---------------------------------------------------------------------------
# T9 — sanitization: injected markdown (extra text, two links) refused
# ---------------------------------------------------------------------------
reset_stub
CURL_STUB_CODE='201'
CURL_STUB_RESPONSE='{"markdown":"![x](/uploads/a.png) and ![y](/uploads/b.png)"}'
RC=0
OUT=$(cmd_mr_upload oelite/test/project ethan "$GOOD" 2>&1) || RC=$?
if [[ $RC -ne 0 ]] && [[ "$OUT" != *'---MARKDOWN---'* ]] &&
   [[ "$OUT" == *'failed sanitization'* ]]; then
  pass "T9 injected multi-link markdown refused"
else
  fail "T9 got rc=$RC out=$OUT"
fi

reset_stub
CURL_STUB_CODE='201'
CURL_STUB_RESPONSE='{"markdown":"![x](javascript:alert(1))"}'
RC=0
OUT=$(cmd_mr_upload oelite/test/project ethan "$GOOD" 2>&1) || RC=$?
if [[ $RC -ne 0 ]] && [[ "$OUT" != *'---MARKDOWN---'* ]]; then
  pass "T9b non-http(s)/site-relative URL target refused"
else
  fail "T9b got rc=$RC out=$OUT"
fi

reset_stub
CURL_STUB_CODE='201'
CURL_STUB_RESPONSE="\"$PAT\""
RC=0
OUT=$(cmd_mr_upload oelite/test/project ethan "$GOOD" 2>&1) || RC=$?
if [[ $RC -ne 0 ]] && [[ "$OUT" != *'---MARKDOWN---'* ]] &&
   [[ "$OUT" != *"$PAT"* ]]; then
  pass "T9c credential material in response markdown refused and never echoed"
else
  fail "T9c got rc=$RC out=$OUT"
fi

# ---------------------------------------------------------------------------
# T10 — absolute https URL markdown is accepted
# ---------------------------------------------------------------------------
reset_stub
CURL_STUB_CODE='201'
CURL_STUB_RESPONSE='{"markdown":"![doc](https://code.phanes.ltd/uploads/-/system/project/42/abc/doc.png)"}'
RC=0
OUT=$(cmd_mr_upload oelite/test/project ethan "$GOOD" 2>&1) || RC=$?
if [[ $RC -eq 0 ]] && [[ "$OUT" == *'![doc](https://code.phanes.ltd/uploads/-/system/project/42/abc/doc.png)'* ]]; then
  pass "T10 absolute https URL markdown accepted"
else
  fail "T10 got rc=$RC out=$OUT"
fi

# ---------------------------------------------------------------------------
# T11 — empty markdown response fails closed
# ---------------------------------------------------------------------------
reset_stub
CURL_STUB_CODE='201'
CURL_STUB_RESPONSE='{"alt":"evidence.png","url":"/uploads/x"}'
RC=0
OUT=$(cmd_mr_upload oelite/test/project ethan "$GOOD" 2>&1) || RC=$?
if [[ $RC -ne 0 ]] && [[ "$OUT" == *'no markdown'* ]]; then
  pass "T11 missing markdown field fails closed"
else
  fail "T11 got rc=$RC out=$OUT"
fi

# ---------------------------------------------------------------------------
# T12 — unknown agent refused before anything else
# ---------------------------------------------------------------------------
reset_stub
: > "$CURL_LOG"
RC=0
OUT=$(cmd_mr_upload oelite/test/project not-an-agent "$GOOD" 2>&1) || RC=$?
if [[ $RC -ne 0 ]] && [[ "$OUT" == *'Unknown agent'* ]] && [[ $(requests) -eq 0 ]]; then
  pass "T12 unknown agent refused before any request"
else
  fail "T12 got rc=$RC out=$OUT reqs=$(requests)"
fi

# ---------------------------------------------------------------------------
# T13 — usage guard (too few args) and dispatcher wiring (real process)
# ---------------------------------------------------------------------------
reset_stub
: > "$CURL_LOG"
RC=0
OUT=$(cmd_mr_upload oelite/test/project ethan 2>&1) || RC=$?
if [[ $RC -ne 0 ]] && [[ "$OUT" == *'Usage: mr-upload'* ]] && [[ $(requests) -eq 0 ]]; then
  pass "T13 usage guard on too-few arguments"
else
  fail "T13 got rc=$RC out=$OUT reqs=$(requests)"
fi

DISPATCH_RC=0
DISPATCH_OUT=$(OELITE_VALIDATE_PATS=false zsh "$WRAPPER" mr-upload 2>&1) || DISPATCH_RC=$?
if [[ $DISPATCH_RC -ne 0 ]] && [[ "$DISPATCH_OUT" == *'Usage: mr-upload'* ]]; then
  pass "T13b dispatcher wiring: 'mr-upload' verb routes to cmd_mr_upload (usage via real process)"
else
  fail "T13b got rc=$DISPATCH_RC out=$DISPATCH_OUT"
fi

# ---------------------------------------------------------------------------
# T14 — help text documents the verb
# ---------------------------------------------------------------------------
HELP_OUT=$(zsh "$WRAPPER" help 2>/dev/null)
if [[ "$HELP_OUT" == *'mr-upload <project-path> <agent> <file>...'* ]]; then
  pass "T14 help text documents mr-upload"
else
  fail "T14 help output missing mr-upload section"
fi

print ""
print "Results: $PASS passed, $FAIL failed"
if [[ $FAIL -ne 0 ]]; then
  exit 1
fi
exit 0
