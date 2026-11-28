#!/usr/bin/env zsh
# Offline suite pinning fail-closed behaviour for `pipeline-jobs` and the
# PAT-cache arithmetic path (issue #240).
#
# Defect 1: `pipeline-jobs` could exit 0 with no data when a helper failed
#   (historically a missing `zsh/regex` module aborted the verb and left the
#   caller reading exit 0 as "no failed jobs"). The verb must fail CLOSED:
#   non-zero exit + a diagnostic NAMING the failing dependency/helper.
# Defect 2: the PAT-validity cache performed arithmetic on an unvalidated
#   TTL, emitting a bare "bad math expression" / "parameter not set" shell
#   error. A non-numeric value must be treated as absent and re-derived.
#
# No network access: `api_get` is stubbed, `curl`/`security` are shimmed for
# the one subprocess test that exercises the real environment loader, and the
# PAT cache is redirected into the throwaway test root.
#
# Run from anywhere:
#   coding-standards/scripts/tests/test-pipeline-jobs-fail-closed.sh

set -euo pipefail

SCRIPT_DIR="${0:A:h}"
WRAPPER="$SCRIPT_DIR/../oelite-gitlab.sh"

PASS=0
FAIL=0
pass() { print -P "  %F{green}[PASS]%f $1"; PASS=$((PASS + 1)); }
fail() { print -P "  %F{red}[FAIL]%f $1"; FAIL=$((FAIL + 1)); }

TMPROOT="$(mktemp -d "${TMPDIR:-/tmp}/oelite-pipeline-jobs-test.XXXXXX")"
trap 'rm -rf "$TMPROOT"' EXIT
TMPROOT="${TMPROOT:A}"

# Host-independence shim. `pipeline-jobs` gates on `require_cmd curl`, but this
# suite stubs `api_get` and never touches the network. alpine:3.20 (the
# scripts-regression image) ships libcurl WITHOUT the `curl` CLI, so a PATH
# shim keeps the offline suite deterministic on any image. T6 still pins the
# production gate by re-running the verb with an empty PATH.
STUB_BIN="$TMPROOT/stubbin"
mkdir -p "$STUB_BIN" "$TMPROOT/emptypath"
printf '#!/bin/sh\nexit 0\n' > "$STUB_BIN/curl"
chmod +x "$STUB_BIN/curl"
export PATH="$STUB_BIN:$PATH"

# Supply only synthetic credentials when the wrapper sources its environment.
security() {
  [[ "$1" == find-generic-password ]] || return 1
  print -r -- 'offline-pipeline-jobs-fixture'
}
export OELITE_VALIDATE_PATS=false

source "$WRAPPER" help >/dev/null

# ── Stub the API so no GitLab state is touched ──
API_STATUS="200"
API_RESPONSE='[{"id":111,"stage":"test","status":"failed","name":"unit","failure_reason":"script_failure"},{"id":112,"stage":"build","status":"success","name":"compile"}]'
api_get() {
  _API_HEADERS=""
  _API_STATUS="$API_STATUS"
  _API_RESPONSE="$API_RESPONSE"
  return 0
}

# ---------------------------------------------------------------------------
# T1 — valid pipeline: lists jobs with stage/status AND the failed job id
# ---------------------------------------------------------------------------
API_STATUS="200"
API_RESPONSE='[{"id":111,"stage":"test","status":"failed","name":"unit","failure_reason":"script_failure"},{"id":112,"stage":"build","status":"success","name":"compile"}]'
RC=0
OUT="$(cmd_pipeline_jobs oelite/x 20509 2>&1)" || RC=$?
if [[ ${RC:-0} -eq 0 && "$OUT" == *"STAGE"* && "$OUT" == *"STATUS"* &&
      "$OUT" == *"111"* && "$OUT" == *"failed"* && "$OUT" == *"FAILED JOB IDS: 111"* ]]; then
  pass "valid pipeline lists stage/status and the failed job id"
else
  fail "valid pipeline output wrong (rc=$RC): $OUT"
fi

# ---------------------------------------------------------------------------
# T2 — non-existent pipeline id: non-zero + clear "not found"
# ---------------------------------------------------------------------------
API_STATUS="404"
API_RESPONSE='{"message":"404 Not found"}'
RC=0
OUT="$(cmd_pipeline_jobs oelite/x 999999999 2>&1)" || RC=$?
if [[ ${RC:-0} -ne 0 && "$OUT" == *"not found"* && "$OUT" == *"999999999"* ]]; then
  pass "non-existent pipeline fails closed with a 'not found' diagnostic"
else
  fail "non-existent pipeline did not fail closed (rc=$RC): $OUT"
fi

# ---------------------------------------------------------------------------
# T3 — server-side failure: non-zero, never a green result
# ---------------------------------------------------------------------------
API_STATUS="500"
API_RESPONSE='{"message":"500 Internal Server Error"}'
RC=0
OUT="$(cmd_pipeline_jobs oelite/x 20509 2>&1)" || RC=$?
if [[ ${RC:-0} -ne 0 && "$OUT" == *"Failed to fetch jobs"* && "$OUT" == *"HTTP 500"* ]]; then
  pass "server error fails closed (non-zero + HTTP diagnostic)"
else
  fail "server error did not fail closed (rc=$RC): $OUT"
fi

# ---------------------------------------------------------------------------
# T4 — malformed JSON: non-zero + named parse diagnostic (not empty output)
# ---------------------------------------------------------------------------
API_STATUS="200"
API_RESPONSE='this is not json'
RC=0
OUT="$(cmd_pipeline_jobs oelite/x 20509 2>&1)" || RC=$?
if [[ ${RC:-0} -ne 0 && "$OUT" == *"malformed jobs response"* ]]; then
  pass "malformed jobs response fails closed with a named diagnostic"
else
  fail "malformed response did not fail closed (rc=$RC): $OUT"
fi

# ---------------------------------------------------------------------------
# T5 — simulated dependency failure: python3 renderer broken.
#   Assert NON-ZERO exit (not merely empty output) + a diagnostic naming it.
# ---------------------------------------------------------------------------
API_STATUS="200"
API_RESPONSE='[{"id":111,"stage":"test","status":"failed","name":"unit"}]'
python3() { print -r -- "python3: simulated failure (dependency unavailable)" >&2; return 127 }
RC=0
OUT="$(cmd_pipeline_jobs oelite/x 20509 2>&1)" || RC=$?
unfunction python3
if [[ ${RC:-0} -ne 0 && "$OUT" == *"JSON renderer (python3) failed"* ]]; then
  pass "simulated dependency failure exits non-zero with a named diagnostic"
else
  fail "dependency failure was not fail-closed (rc=$RC): $OUT"
fi

# ---------------------------------------------------------------------------
# T6 — require_cmd: a genuinely missing helper is named, non-zero. Plus the
#   verb-level gate: with no `curl` on PATH, `pipeline-jobs` must refuse before
#   touching the transport — never proceed and never exit 0.
# ---------------------------------------------------------------------------
RC=0
OUT="$(require_cmd oelite-definitely-not-a-real-binary-xyz "test purpose" 2>&1)" || RC=$?
RC_VERB=0
OUT_VERB="$(PATH="$TMPROOT/emptypath" cmd_pipeline_jobs oelite/x 20509 2>&1)" || RC_VERB=$?
if [[ ${RC:-0} -ne 0 && "$OUT" == *"Missing required dependency: oelite-definitely-not-a-real-binary-xyz"* &&
      ${RC_VERB:-0} -ne 0 && "$OUT_VERB" == *"Missing required dependency: curl"* ]]; then
  pass "require_cmd names the missing dependency and returns non-zero (verb-level gate pinned)"
else
  fail "require_cmd did not fail closed (rc=$RC / verb rc=$RC_VERB): $OUT $OUT_VERB"
fi

# ---------------------------------------------------------------------------
# T7 — numeric-ID validation must not depend on zsh/regex; bad id fails closed
# ---------------------------------------------------------------------------
RC=0
OUT="$(cmd_pipeline_jobs oelite/x 12a 2>&1)" || RC=$?
if [[ ${RC:-0} -ne 0 && "$OUT" == *"Numeric pipeline ID required"* ]]; then
  pass "non-numeric pipeline id fails closed (regex-free validation)"
else
  fail "non-numeric pipeline id not refused (rc=$RC): $OUT"
fi

# ---------------------------------------------------------------------------
# T8 — PAT-cache TTL: a non-numeric value must NOT emit a bare math error.
#   Exercises the REAL environment loader in a subprocess with curl/security
#   shims and a throwaway TMPDIR so the shared cache is never touched.
# ---------------------------------------------------------------------------
SHIM="$TMPROOT/shim"
PCTMP="$TMPROOT/patcache"
mkdir -p "$SHIM" "$PCTMP"
cat > "$SHIM/security" <<'SH'
#!/bin/sh
case "$1" in
  find-generic-password) printf '%s\n' "offline-fixture-pat"; exit 0 ;;
  *) exit 0 ;;
esac
SH
cat > "$SHIM/curl" <<'SH'
#!/bin/sh
printf '%s' "200"
SH
chmod +x "$SHIM/security" "$SHIM/curl"

RC=0
OUT="$(TMPDIR="$PCTMP" OELITE_PAT_CACHE_TTL=300s OELITE_VALIDATE_PATS=true \
  PATH="$SHIM:$PATH" zsh "$WRAPPER" help 2>&1)" || RC=$?
if [[ ${RC:-0} -eq 0 && "$OUT" != *"bad math"* && "$OUT" != *"parameter not set"* &&
      "$OUT" == *"using default 300s"* ]]; then
  pass "non-numeric PAT cache TTL is treated as absent (no bare math error)"
else
  fail "PAT cache TTL not hardened (rc=$RC): $OUT"
fi

print ""
print "════════════════════════════════════"
print "Results: $PASS passed, $FAIL failed"
if [[ $FAIL -gt 0 ]]; then exit 1; fi
print "ALL TESTS PASSED"
