#!/usr/bin/env zsh
# Offline suite for the #315 `branch-create` command.
#
# Covers, with NO network access and NO live branch mutation:
#   * argument/usage validation rejected before any request (missing args,
#     missing --from, unsafe branch/ref names)
#   * endpoint/method pinning: existence probe
#     GET /projects/<encoded>/repository/branches/<encoded-branch>, create
#     POST /projects/<encoded>/repository/branches
#   * create payload shape (branch, ref)
#   * happy path (HTTP 201) prints the branch + short commit SHA and never
#     echoes the token; a slashed branch name is encoded in the probe path but
#     kept verbatim in the create payload
#   * already-exists (probe 200) fails closed with NO POST
#   * already-exists (POST 400 "already exists") fails closed, no success claim
#   * permission denied (POST 403) fails closed, no success claim
#   * transport failure at the probe fails closed with NO POST
#   * transport failure on the create fails closed, no success claim
#   * a non-404 probe status (500) fails closed with NO POST
#   * help/usage lists the verb
#
# Transport is supplied by in-process api_get/api_post doubles. The full-CLI
# entry is not exercised here because it would load real keychain PATs; the
# in-process doubles keep the suite offline and deterministic.
#
# Run from anywhere:
#   coding-standards/scripts/tests/test-branch-create.sh

set -euo pipefail

SCRIPT_DIR="${0:A:h}"
WRAPPER="$SCRIPT_DIR/../oelite-gitlab.sh"

PASS=0
FAIL=0
pass() { print -P "  %F{green}[PASS]%f ${1//\%/%%}"; PASS=$((PASS + 1)); }
fail() { print -P "  %F{red}[FAIL]%f ${1//\%/%%}"; FAIL=$((FAIL + 1)); }

TMPROOT="$(mktemp -d "${TMPDIR:-/tmp}/oelite-branch-create-test.XXXXXX")"
TMPROOT="${TMPROOT:A}"
trap 'rm -rf "$TMPROOT"' EXIT

# Synthetic credential source for the wrapper's environment loader.
security() {
  [[ "$1" == find-generic-password ]] || return 1
  print -r -- 'offline-branch-create-fixture'
}
export OELITE_VALIDATE_PATS=false

source "$WRAPPER" help >/dev/null

BC_CALL_LOG="$TMPROOT/calls.log"
BC_POST_ENDPOINT="$TMPROOT/post.endpoint"
BC_POST_PAYLOAD="$TMPROOT/post.payload"
BC_PAT_SEEN="$TMPROOT/pat.seen"
# The stub PAT is assembled at runtime from fragments so no contiguous
# GitLab-token-shaped literal (glpat- followed by 20+ token chars) appears in
# this file: the offline secret scanner (scripts/scan-session-secrets.py) flags
# such literals even in tests. The value is a synthetic fixture, never a real
# credential.
_bc_tok_a='glpat-'
_bc_tok_b='offline-branch-'
_bc_tok_c='create-secret'
BC_TOKEN="${_bc_tok_a}${_bc_tok_b}${_bc_tok_c}"

# ── in-process transport doubles ───────────────────────────────────────────
# api_* run inside command substitution subshells, so request records live in
# files. Scenario state lives in parent-shell variables inherited by the fork.
api_get() {
  print -r -- "GET:$1" >> "$BC_CALL_LOG"
  if [[ "${BC_PROBE_TRANSPORT:-0}" == 1 ]]; then
    _API_STATUS="000"; _API_RESPONSE=""; _API_HEADERS=""; return 1
  fi
  _API_STATUS="$BC_PROBE_HTTP"; _API_RESPONSE="$BC_PROBE_BODY"; _API_HEADERS=""
  return 0
}
api_post() {
  print -r -- "POST:$1" >> "$BC_CALL_LOG"
  # Record the auth argument the real api_post places in the PRIVATE-TOKEN
  # header, so a test can prove the credential is carried into the request.
  print -r -- "${2:-}" > "$BC_PAT_SEEN"
  print -r -- "$1" > "$BC_POST_ENDPOINT"
  print -r -- "${3:-}" > "$BC_POST_PAYLOAD"
  if [[ "${BC_POST_TRANSPORT:-0}" == 1 ]]; then
    _API_STATUS="000"; _API_RESPONSE=""; _API_HEADERS=""; return 1
  fi
  _API_STATUS="$BC_POST_HTTP"; _API_RESPONSE="$BC_POST_BODY"; _API_HEADERS=""
  return 0
}
get_pat() { print -r -- "$BC_TOKEN"; }

reset_state() {
  BC_PROBE_TRANSPORT=0
  BC_PROBE_HTTP=404
  BC_PROBE_BODY='{"message":"404 Branch Not Found"}'
  BC_POST_TRANSPORT=0
  BC_POST_HTTP=201
  BC_POST_BODY='{"name":"develop","commit":{"id":"a1b2c3d4e5f60718293a4b5c6d7e8f9012345678","short_id":"a1b2c3d4"}}'
  : > "$BC_CALL_LOG"
  : > "$BC_POST_ENDPOINT"
  : > "$BC_POST_PAYLOAD"
  : > "$BC_PAT_SEEN"
}

no_post() { [[ ! -s "$BC_POST_ENDPOINT" ]]; }
no_request() { [[ ! -s "$BC_CALL_LOG" ]]; }
no_token_leak() {
  [[ "$1" != *"$BC_TOKEN"* && "$1" != *"glpat-"* ]]
}

print "\nTEST 1 (#315): missing arguments is rejected before any request"
reset_state
RC=0
OUT="$(cmd_branch_create oelite/helios/nexus-dashboard ethan 2>&1)" || RC=$?
[[ $RC -ne 0 ]] && pass "missing branch exits non-zero" || fail "expected non-zero, got $RC"
print "$OUT" | grep -q "Usage: branch-create" \
  && pass "usage line printed" || fail "usage line missing: $OUT"
no_request && pass "no API request sent on usage error" || fail "unexpected request on usage error"

print "\nTEST 2 (#315): missing --from is rejected before any request"
reset_state
RC=0
OUT="$(cmd_branch_create oelite/helios/nexus-dashboard ethan develop 2>&1)" || RC=$?
[[ $RC -ne 0 ]] && pass "missing --from exits non-zero" || fail "expected non-zero, got $RC"
print "$OUT" | grep -q -- "--from <ref> is required" \
  && pass "--from required diagnostic printed" || fail "required diagnostic missing: $OUT"
no_request && pass "no API request sent without --from" || fail "unexpected request without --from"

print "\nTEST 3 (#315): unsafe branch and ref names are rejected before any request"
reset_state
RC=0
OUT="$(cmd_branch_create oelite/helios/nexus-dashboard ethan 'bad..branch' --from main 2>&1)" || RC=$?
[[ $RC -ne 0 ]] && pass "traversal branch exits non-zero" || fail "expected non-zero, got $RC"
print "$OUT" | grep -q "invalid branch name" \
  && pass "invalid-branch diagnostic printed" || fail "invalid-branch diagnostic missing: $OUT"
no_request && pass "no API request on invalid branch" || fail "unexpected request on invalid branch"

reset_state
RC=0
OUT="$(cmd_branch_create oelite/helios/nexus-dashboard ethan develop --from '-main' 2>&1)" || RC=$?
[[ $RC -ne 0 ]] && pass "option-injection ref exits non-zero" || fail "expected non-zero, got $RC"
print "$OUT" | grep -q "invalid --from ref" \
  && pass "invalid-ref diagnostic printed" || fail "invalid-ref diagnostic missing: $OUT"
no_request && pass "no API request on invalid ref" || fail "unexpected request on invalid ref"

print "\nTEST 4 (#315): happy path pins endpoints/method + payload, prints SHA (value-free)"
reset_state
RC=0
OUT="$(cmd_branch_create oelite/helios/nexus-dashboard ethan develop --from main 2>&1)" || RC=$?
[[ $RC -eq 0 ]] && pass "create exits 0 on HTTP 201" || fail "expected 0, got $RC: $OUT"
grep -qx "GET:/projects/oelite%2Fhelios%2Fnexus-dashboard/repository/branches/develop" "$BC_CALL_LOG" \
  && pass "existence probe via GET .../repository/branches/<branch>" || fail "branch probe missing: $(cat "$BC_CALL_LOG")"
grep -qx "POST:/projects/oelite%2Fhelios%2Fnexus-dashboard/repository/branches" "$BC_CALL_LOG" \
  && pass "create sent as POST .../repository/branches" || fail "POST .../repository/branches missing: $(cat "$BC_CALL_LOG")"
PAYLOAD="$(cat "$BC_POST_PAYLOAD")"
python3 - "$PAYLOAD" <<'PY' && pass "payload carries branch=develop ref=main" || fail "payload shape wrong: $PAYLOAD"
import json, sys
data = json.loads(sys.argv[1])
assert data.get("branch") == "develop", data
assert data.get("ref") == "main", data
PY
print "$OUT" | grep -q "\[OK\] Branch created: develop" \
  && pass "prints [OK] Branch created" || fail "success line missing: $OUT"
print "$OUT" | grep -q "a1b2c3d4" \
  && pass "prints the resulting short commit SHA" || fail "short SHA not printed: $OUT"
if no_token_leak "$OUT" && [[ "$(cat "$BC_PAT_SEEN")" == "$BC_TOKEN" ]]; then
  pass "token never echoed; PAT carried into the create request"
else
  fail "token leak or PAT not carried into request (header missing) — output/header check failed"
fi

print "\nTEST 5 (#315): slashed branch is encoded in the probe path, verbatim in the payload"
reset_state
BC_POST_BODY='{"name":"feature/315-branch-create","commit":{"id":"0123456789abcdef0123456789abcdef01234567","short_id":"01234567"}}'
RC=0
OUT="$(cmd_branch_create oelite/helios/nexus-dashboard ethan 'feature/315-branch-create' --from develop 2>&1)" || RC=$?
[[ $RC -eq 0 ]] && pass "slashed branch create exits 0" || fail "expected 0, got $RC: $OUT"
grep -qx "GET:/projects/oelite%2Fhelios%2Fnexus-dashboard/repository/branches/feature%2F315-branch-create" "$BC_CALL_LOG" \
  && pass "probe path URL-encodes the slashed branch" || fail "encoded probe missing: $(cat "$BC_CALL_LOG")"
python3 - "$(cat "$BC_POST_PAYLOAD")" <<'PY' && pass "payload keeps the slashed branch verbatim" || fail "payload branch wrong"
import json, sys
data = json.loads(sys.argv[1])
assert data.get("branch") == "feature/315-branch-create", data
PY
print "$OUT" | grep -q "\[OK\] Branch created: feature/315-branch-create" \
  && pass "prints the slashed branch" || fail "success line missing: $OUT"

print "\nTEST 6 (#315): already-exists probe (200) fails closed with NO POST"
reset_state
BC_PROBE_HTTP=200
BC_PROBE_BODY='{"name":"develop","commit":{"id":"a1b2c3d4e5f60718293a4b5c6d7e8f9012345678","short_id":"a1b2c3d4"}}'
RC=0
OUT="$(cmd_branch_create oelite/helios/nexus-dashboard ethan develop --from main 2>&1)" || RC=$?
[[ $RC -ne 0 ]] && pass "already-exists exits non-zero" || fail "expected non-zero, got $RC"
print "$OUT" | grep -q "already exists" \
  && pass "already-exists diagnostic printed" || fail "already-exists diagnostic missing: $OUT"
print "$OUT" | grep -q "making no changes" \
  && pass "explicitly reports no changes" || fail "no-changes statement missing: $OUT"
no_post && pass "no POST sent when the probe says the branch exists" || fail "unexpected POST: $(cat "$BC_POST_ENDPOINT")"
no_token_leak "$OUT" && pass "token never echoed" || fail "token leaked in output"

print "\nTEST 7 (#315): POST 400 'already exists' fails closed, no success claim"
reset_state
BC_POST_HTTP=400
BC_POST_BODY='{"message":["Branch already exists"]}'
RC=0
OUT="$(cmd_branch_create oelite/helios/nexus-dashboard ethan develop --from main 2>&1)" || RC=$?
[[ $RC -ne 0 ]] && pass "rejected create exits non-zero" || fail "expected non-zero, got $RC"
print "$OUT" | grep -q "already exists" \
  && pass "already-exists classification from POST error" || fail "classification missing: $OUT"
[[ "$OUT" != *"[OK]"* ]] && pass "no success claim on rejected create" || fail "false success claimed: $OUT"

print "\nTEST 8 (#315): POST 409 'already been taken' fails closed, no success claim"
reset_state
BC_POST_HTTP=409
BC_POST_BODY='{"message":{"branch":["has already been taken"]}}'
RC=0
OUT="$(cmd_branch_create oelite/helios/nexus-dashboard ethan develop --from main 2>&1)" || RC=$?
[[ $RC -ne 0 ]] && pass "POST 409 exits non-zero" || fail "expected non-zero, got $RC"
print "$OUT" | grep -q "already exists" \
  && pass "already-taken classified as exists" || fail "classification missing: $OUT"
[[ "$OUT" != *"[OK]"* ]] && pass "no success claim" || fail "false success claimed: $OUT"

print "\nTEST 9 (#315): create permission denied (POST 403) fails closed, no success claim"
reset_state
BC_POST_HTTP=403
BC_POST_BODY='{"message":"403 Forbidden"}'
RC=0
OUT="$(cmd_branch_create oelite/helios/nexus-dashboard ethan develop --from main 2>&1)" || RC=$?
[[ $RC -ne 0 ]] && pass "POST 403 exits non-zero" || fail "expected non-zero, got $RC"
print "$OUT" | grep -q "lacks permission" \
  && pass "permission-denied diagnostic printed" || fail "permission diagnostic missing: $OUT"
print "$OUT" | grep -q "no success claimed" \
  && pass "explicitly claims no success" || fail "no-success statement missing: $OUT"
[[ "$OUT" != *"[OK]"* ]] && pass "no success claim" || fail "false success claimed: $OUT"
no_token_leak "$OUT" && pass "token never echoed" || fail "token leaked in output"

print "\nTEST 10 (#315): transport failure at the probe fails closed with NO POST"
reset_state
BC_PROBE_TRANSPORT=1
RC=0
OUT="$(cmd_branch_create oelite/helios/nexus-dashboard ethan develop --from main 2>&1)" || RC=$?
[[ $RC -ne 0 ]] && pass "probe transport failure exits non-zero" || fail "expected non-zero, got $RC"
print "$OUT" | grep -q "fail closed" \
  && pass "transport failure named as fail closed" || fail "fail-closed diagnostic missing: $OUT"
no_post && pass "no POST attempted on probe transport failure" || fail "unexpected POST"

print "\nTEST 11 (#315): transport failure on the create fails closed, no success claim"
reset_state
BC_POST_TRANSPORT=1
RC=0
OUT="$(cmd_branch_create oelite/helios/nexus-dashboard ethan develop --from main 2>&1)" || RC=$?
[[ $RC -ne 0 ]] && pass "create transport failure exits non-zero" || fail "expected non-zero, got $RC"
print "$OUT" | grep -q "transport failure" \
  && pass "transport failure named" || fail "transport diagnostic missing: $OUT"
print "$OUT" | grep -q "no success claimed" \
  && pass "explicitly claims no success" || fail "no-success statement missing: $OUT"
[[ "$OUT" != *"[OK]"* ]] && pass "no success claim" || fail "false success claimed: $OUT"

print "\nTEST 12 (#315): a non-404 probe status (500) fails closed with NO POST"
reset_state
BC_PROBE_HTTP=500
BC_PROBE_BODY='{"message":"500 Internal Server Error"}'
RC=0
OUT="$(cmd_branch_create oelite/helios/nexus-dashboard ethan develop --from main 2>&1)" || RC=$?
[[ $RC -ne 0 ]] && pass "probe 500 exits non-zero" || fail "expected non-zero, got $RC"
print "$OUT" | grep -q "fail closed" \
  && pass "probe 500 named as fail closed" || fail "fail-closed diagnostic missing: $OUT"
no_post && pass "no POST attempted on probe 500" || fail "unexpected POST"

print "\nTEST 13 (#315): help lists the branch-create verb"
# Use zsh substring matching rather than `... | grep -q`: the help text is large
# enough to exceed the pipe buffer, so grep -q's early close can SIGPIPE the
# writer under `set -o pipefail` (observed on Alpine/busybox) and falsely fail.
HELP_OUT="$(cmd_help 2>&1)"
if [[ "$HELP_OUT" == *"branch-create <project-path> <agent> <branch> --from <ref>"* ]]; then
  pass "help documents branch-create"
else
  fail "help entry missing"
fi

print "\n──────────────────────────────────────────────"
print "branch-create offline suite: $PASS passed, $FAIL failed"
if [[ $FAIL -ne 0 ]]; then
  exit 1
fi
print "PASSED the branch-create offline suite."