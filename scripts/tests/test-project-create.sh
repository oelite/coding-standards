#!/usr/bin/env zsh
# Offline suite for the #237 `project-create` command.
#
# Covers, with NO network access and NO live project mutation:
#   * argument/usage validation rejected before any request
#   * project-slug / group-path allowlists (no regex module dependency)
#   * oelite/ hierarchy guard (outside needs --allow-outside-oelite), zero calls
#   * endpoint/method pinning: namespace GET /groups/<encoded>, existence probe
#     GET /projects/<encoded>, create POST /projects
#   * create payload shape (path, name, namespace_id, visibility)
#   * happy path prints project path + web URL and never echoes the token
#   * already-exists (pre-probe 200) fails closed with NO POST
#   * already-exists (POST 400 "has already been taken") fails closed
#   * permission denied (group 403 / POST 403) fails closed, no success claim
#   * transport failure at namespace resolution fails closed
#
# Transport is supplied by in-process api_get/api_post doubles. The full-CLI
# entry is not exercised here because it would load real keychain PATs; the
# in-process doubles keep the suite offline and deterministic.
#
# Run from anywhere:
#   coding-standards/scripts/tests/test-project-create.sh

set -euo pipefail

SCRIPT_DIR="${0:A:h}"
WRAPPER="$SCRIPT_DIR/../oelite-gitlab.sh"

PASS=0
FAIL=0
pass() { print -P "  %F{green}[PASS]%f ${1//\%/%%}"; PASS=$((PASS + 1)); }
fail() { print -P "  %F{red}[FAIL]%f ${1//\%/%%}"; FAIL=$((FAIL + 1)); }

TMPROOT="$(mktemp -d "${TMPDIR:-/tmp}/oelite-project-create-test.XXXXXX")"
TMPROOT="${TMPROOT:A}"
trap 'rm -rf "$TMPROOT"' EXIT

# Synthetic credential source for the wrapper's environment loader.
security() {
  [[ "$1" == find-generic-password ]] || return 1
  print -r -- 'offline-project-create-fixture'
}
export OELITE_VALIDATE_PATS=false

source "$WRAPPER" help >/dev/null

PC_CALL_LOG="$TMPROOT/calls.log"
PC_POST_ENDPOINT="$TMPROOT/post.endpoint"
PC_POST_PAYLOAD="$TMPROOT/post.payload"
PC_PAT_SEEN="$TMPROOT/pat.seen"
# The stub PAT is assembled at runtime from fragments so no contiguous
# GitLab-token-shaped literal (glpat- followed by 20+ token chars) appears in
# this file: the offline secret scanner (scripts/scan-session-secrets.py) flags
# such literals even in tests. The value is a synthetic fixture, never a real
# credential. This mirrors the scanner's own canary construction.
_pc_tok_a='glpat-'
_pc_tok_b='offline-project-create-'
_pc_tok_c='secret'
PC_TOKEN="${_pc_tok_a}${_pc_tok_b}${_pc_tok_c}"

# ── in-process transport doubles ───────────────────────────────────────────
# api_* run inside command substitution subshells, so request records live in
# files. Scenario state lives in parent-shell variables inherited by the fork.
api_get() {
  print -r -- "GET:$1" >> "$PC_CALL_LOG"
  if [[ "$1" == /groups/* ]]; then
    if [[ "${PC_GROUP_TRANSPORT:-0}" == 1 ]]; then
      _API_STATUS="000"; _API_RESPONSE=""; _API_HEADERS=""; return 1
    fi
    _API_STATUS="$PC_GROUP_HTTP"; _API_RESPONSE="$PC_GROUP_BODY"
  else
    _API_STATUS="$PC_PROBE_HTTP"; _API_RESPONSE="$PC_PROBE_BODY"
  fi
  _API_HEADERS=""
  return 0
}
api_post() {
  print -r -- "POST:$1" >> "$PC_CALL_LOG"
  # Record the auth argument the real api_post places in the PRIVATE-TOKEN
  # header, so a test can prove the credential is carried into the request.
  print -r -- "${2:-}" > "$PC_PAT_SEEN"
  print -r -- "$1" > "$PC_POST_ENDPOINT"
  print -r -- "${3:-}" > "$PC_POST_PAYLOAD"
  _API_STATUS="$PC_POST_HTTP"; _API_RESPONSE="$PC_POST_BODY"; _API_HEADERS=""
  return 0
}
get_pat() { print -r -- "$PC_TOKEN"; }

reset_state() {
  PC_GROUP_TRANSPORT=0
  PC_GROUP_HTTP=200
  PC_GROUP_BODY='{"id":123,"full_path":"oelite/helios","name":"Helios"}'
  PC_PROBE_HTTP=404
  PC_PROBE_BODY='{"message":"404 Project Not Found"}'
  PC_POST_HTTP=201
  PC_POST_BODY='{"id":999,"path_with_namespace":"oelite/helios/nexus-dashboard","web_url":"https://code.phanes.ltd/oelite/helios/nexus-dashboard","visibility":"private"}'
  : > "$PC_CALL_LOG"
  : > "$PC_POST_ENDPOINT"
  : > "$PC_POST_PAYLOAD"
  : > "$PC_PAT_SEEN"
}

no_post() { [[ ! -s "$PC_POST_ENDPOINT" ]]; }
no_request() { [[ ! -s "$PC_CALL_LOG" ]]; }
no_token_leak() {
  [[ "$1" != *"$PC_TOKEN"* && "$1" != *"glpat-"* ]]
}

# ────────────────────────────────────────────────────────────────────
print "\nTEST 1 (#237): missing arguments is rejected before any request"
reset_state
RC=0
OUT="$(cmd_project_create oelite/helios ethan 2>&1)" || RC=$?
[[ $RC -ne 0 ]] && pass "missing project-slug exits non-zero" || fail "expected non-zero, got $RC"
print "$OUT" | grep -q "Usage: project-create" \
  && pass "usage line printed" || fail "usage line missing: $OUT"
no_request && pass "no API request sent on usage error" || fail "unexpected request on usage error"

print "\nTEST 2 (#237): unsafe project slug is rejected before any request"
reset_state
RC=0
OUT="$(cmd_project_create oelite/helios ethan 'bad/slug' 2>&1)" || RC=$?
[[ $RC -ne 0 ]] && pass "slash in slug exits non-zero" || fail "expected non-zero, got $RC"
print "$OUT" | grep -q "invalid project slug" \
  && pass "invalid-slug diagnostic printed" || fail "invalid-slug diagnostic missing: $OUT"
no_request && pass "no API request sent on invalid slug" || fail "unexpected request on invalid slug"

print "\nTEST 3 (#237): outside the oelite/ hierarchy needs the explicit flag, zero calls"
reset_state
RC=0
OUT="$(cmd_project_create acme/team ethan widget 2>&1)" || RC=$?
[[ $RC -ne 0 ]] && pass "non-oelite group refused without flag" || fail "expected non-zero, got $RC"
print "$OUT" | grep -q "outside the oelite/ group hierarchy" \
  && pass "hierarchy diagnostic printed" || fail "hierarchy diagnostic missing: $OUT"
no_request && pass "no API request before explicit acknowledgement" || fail "unexpected request"

print "\nTEST 4 (#237): happy path pins endpoints/method and prints path + URL (value-free)"
reset_state
RC=0
OUT="$(cmd_project_create oelite/helios ethan nexus-dashboard --name "Nexus Dashboard" --description "Helios app" 2>&1)" || RC=$?
[[ $RC -eq 0 ]] && pass "create exits 0 on HTTP 201" || fail "expected 0, got $RC: $OUT"
grep -qx "GET:/groups/oelite%2Fhelios" "$PC_CALL_LOG" \
  && pass "namespace resolved via GET /groups/<encoded>" || fail "group GET missing: $(cat "$PC_CALL_LOG")"
grep -qx "GET:/projects/oelite%2Fhelios%2Fnexus-dashboard" "$PC_CALL_LOG" \
  && pass "existence probe via GET /projects/<encoded>" || fail "project probe missing"
grep -qx "POST:/projects" "$PC_CALL_LOG" \
  && pass "create sent as POST /projects" || fail "POST /projects missing: $(cat "$PC_CALL_LOG")"
[[ "$(cat "$PC_POST_ENDPOINT")" == "/projects" ]] \
  && pass "POST endpoint is exactly /projects" || fail "wrong POST endpoint: $(cat "$PC_POST_ENDPOINT")"
PAYLOAD="$(cat "$PC_POST_PAYLOAD")"
python3 - "$PAYLOAD" <<'PY' && pass "payload carries path/name/namespace_id/visibility" || fail "payload shape wrong: $PAYLOAD"
import json, sys
data = json.loads(sys.argv[1])
assert data.get("path") == "nexus-dashboard", data
assert data.get("name") == "Nexus Dashboard", data
assert data.get("namespace_id") == 123, data
assert data.get("visibility") == "private", data
assert data.get("description") == "Helios app", data
PY
print "$OUT" | grep -q "oelite/helios/nexus-dashboard" \
  && pass "prints resulting project path" || fail "project path not printed: $OUT"
print "$OUT" | grep -q "https://code.phanes.ltd/oelite/helios/nexus-dashboard" \
  && pass "prints resulting web URL" || fail "web URL not printed: $OUT"
print "$OUT" | grep -q "protected-branches oelite/helios/nexus-dashboard" \
  && pass "points at the existing protected-branches verb" || fail "protected-branches hint missing: $OUT"
if no_token_leak "$OUT" && [[ "$(cat "$PC_PAT_SEEN")" == "$PC_TOKEN" ]]; then
  pass "token never echoed; PAT carried into the create request"
else
  fail "token leak or PAT not carried into request (header missing) — output/header check failed"
fi

print "\nTEST 5 (#237): already-exists probe fails closed with NO POST"
reset_state
PC_PROBE_HTTP=200
PC_PROBE_BODY='{"id":999,"path_with_namespace":"oelite/helios/nexus-dashboard"}'
RC=0
OUT="$(cmd_project_create oelite/helios ethan nexus-dashboard 2>&1)" || RC=$?
[[ $RC -ne 0 ]] && pass "already-exists exits non-zero" || fail "expected non-zero, got $RC"
print "$OUT" | grep -q "already exists" \
  && pass "already-exists diagnostic printed" || fail "already-exists diagnostic missing: $OUT"
print "$OUT" | grep -q "making no changes" \
  && pass "explicitly reports no changes" || fail "no-changes statement missing: $OUT"
no_post && pass "no POST sent when the probe says the project exists" || fail "unexpected POST: $(cat "$PC_POST_ENDPOINT")"
no_token_leak "$OUT" && pass "token never echoed" || fail "token leaked in output"

print "\nTEST 6 (#237): POST 400 'already been taken' fails closed"
reset_state
PC_POST_HTTP=400
PC_POST_BODY='{"message":{"path":["has already been taken"]}}'
RC=0
OUT="$(cmd_project_create oelite/helios ethan nexus-dashboard 2>&1)" || RC=$?
[[ $RC -ne 0 ]] && pass "rejected create exits non-zero" || fail "expected non-zero, got $RC"
print "$OUT" | grep -q "already exists" \
  && pass "already-exists classification from POST error" || fail "classification missing: $OUT"
[[ "$OUT" != *"[OK]"* ]] && pass "no success claim on rejected create" || fail "false success claimed: $OUT"

print "\nTEST 7 (#237): namespace permission denied (403) fails closed before any POST"
reset_state
PC_GROUP_HTTP=403
PC_GROUP_BODY='{"message":"403 Forbidden"}'
RC=0
OUT="$(cmd_project_create oelite/helios ethan nexus-dashboard 2>&1)" || RC=$?
[[ $RC -ne 0 ]] && pass "group 403 exits non-zero" || fail "expected non-zero, got $RC"
print "$OUT" | grep -q "cannot resolve group" \
  && pass "resolves-group failure named" || fail "resolution diagnostic missing: $OUT"
no_post && pass "no POST attempted when the namespace cannot be resolved" || fail "unexpected POST"
[[ "$OUT" != *"[OK]"* ]] && pass "no success claim" || fail "false success claimed: $OUT"

print "\nTEST 8 (#237): create permission denied (POST 403) fails closed, no success claim"
reset_state
PC_POST_HTTP=403
PC_POST_BODY='{"message":"403 Forbidden"}'
RC=0
OUT="$(cmd_project_create oelite/helios ethan nexus-dashboard 2>&1)" || RC=$?
[[ $RC -ne 0 ]] && pass "POST 403 exits non-zero" || fail "expected non-zero, got $RC"
print "$OUT" | grep -q "lacks permission" \
  && pass "permission-denied diagnostic printed" || fail "permission diagnostic missing: $OUT"
print "$OUT" | grep -q "no success claimed" \
  && pass "explicitly claims no success" || fail "no-success statement missing: $OUT"
[[ "$OUT" != *"[OK]"* ]] && pass "no success claim" || fail "false success claimed: $OUT"
no_token_leak "$OUT" && pass "token never echoed" || fail "token leaked in output"

print "\nTEST 9 (#237): transport failure at namespace resolution fails closed"
reset_state
PC_GROUP_TRANSPORT=1
RC=0
OUT="$(cmd_project_create oelite/helios ethan nexus-dashboard 2>&1)" || RC=$?
[[ $RC -ne 0 ]] && pass "transport failure exits non-zero" || fail "expected non-zero, got $RC"
print "$OUT" | grep -q "fail closed" \
  && pass "transport failure named as fail closed" || fail "fail-closed diagnostic missing: $OUT"
no_post && pass "no POST attempted on transport failure" || fail "unexpected POST"

print "\n──────────────────────────────────────────────"
print "project-create offline suite: $PASS passed, $FAIL failed"
if [[ $FAIL -ne 0 ]]; then
  exit 1
fi
print "PASSED the project-create offline suite."