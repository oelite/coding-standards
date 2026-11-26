#!/usr/bin/env zsh
# Offline suite for the #190 AC3 `project-approvals-set` floor command and the
# read-only `project-approval-rules` listing (incident #190 note 133880).
#
# Covers, with NO network access and NO live project mutation:
#   * argument/usage validation (rejected before any credential or transport)
#   * emma-only refusal with ZERO requests (in-process AND full-CLI entry)
#   * --expect-current-required compare-and-set refusal naming the observed value
#   * preflight malformed/ambiguity fail-closed
#   * --required 0 guard and the --i-understand-ungoverned override
#   * lowering-below-current warning
#   * idempotent no-op when values already match
#   * successful write + independent read-back, asserting the request shape:
#     PUT to the EE approval-setting endpoint
#     /projects/<encoded>/merge_request_approval_setting (NOT
#     /projects/<encoded>/approvals, which creates approval rules on this
#     GitLab version — incident 133880; and NOT the project edit endpoint
#     /projects/<encoded>, whose deprecated approvals fields are a SILENT
#     NO-OP on this GitLab version — incident #229). That surface declares
#     BOOLEAN settings only and enforces at_least_one_of (review !267 note
#     134706): the body is exactly one declared key,
#     retain_approvals_on_push = INVERSE of the desired reset; ONLY HTTP 200
#     is accepted as write-attempted; approvals_before_merge is NOT declared
#     there and is never written — when it differs the command prints the
#     count-unsettable diagnostic (#134047 rules gate) and exits nonzero
#   * read-back mismatch / failure => nonzero exit, no success claim, and no
#     settings change beyond the single refused write attempt
#   * project-approval-rules: read-only listing shape (id, name,
#     approvals_required, eligible approver count) with no token echo and
#     fail-closed on malformed rules evidence
#   * token/response hygiene (no raw response or credential ever echoed)
#
# Transport is supplied by in-process api_get/api_put doubles; the full-CLI
# zero-request case uses shimmed `security`/`curl` marker files.
#
# Run from anywhere:
#   coding-standards/scripts/tests/test-project-approvals-set.sh

set -euo pipefail

SCRIPT_DIR="${0:A:h}"
WRAPPER="$SCRIPT_DIR/../oelite-gitlab.sh"

PASS=0
FAIL=0
pass() { print -P "  %F{green}[PASS]%f $1"; PASS=$((PASS + 1)); }
fail() { print -P "  %F{red}[FAIL]%f $1"; FAIL=$((FAIL + 1)); }

TMPROOT="$(mktemp -d "${TMPDIR:-/tmp}/oelite-paset-test.XXXXXX")"
TMPROOT="${TMPROOT:A}"
trap 'rm -rf "$TMPROOT"' EXIT

# Synthetic credential source for the wrapper's environment loader.
security() {
  [[ "$1" == find-generic-password ]] || return 1
  print -r -- 'offline-paset-fixture'
}
export OELITE_VALIDATE_PATS=false

source "$WRAPPER" help >/dev/null

# ── in-process transport doubles ───────────────────────────────────────────
# Command substitution runs cmd_project_approvals_set in a subshell, so all
# transport state lives in FILES (shell variables set inside api_* would
# vanish). Each double records to files under $TMPROOT.
PA_CALL_LOG="$TMPROOT/calls.log"
PA_GETPAT_LOG="$TMPROOT/getpat.log"
PA_GET_COUNT="$TMPROOT/get.count"
PA_PREFLIGHT="$TMPROOT/preflight.json"
PA_READBACK="$TMPROOT/readback.json"
PA_GET_HTTP="$TMPROOT/get.http"
PA_READBACK_HTTP="$TMPROOT/readback.http"
PA_WRITE_HTTP="$TMPROOT/write.http"
PA_WRITE_ENDPOINT="$TMPROOT/write.endpoint"
PA_WRITE_PAYLOAD="$TMPROOT/write.payload"
PA_MARKER='synthetic-sensitive-response'

# Working write double: the settings write is a PUT to the EE approval-setting
# endpoint. POST is stubbed to fail — the settings write must never POST.
api_put() {
  print -r -- "PUT:$1" >> "$PA_CALL_LOG"
  print -r -- "$1" > "$PA_WRITE_ENDPOINT"
  print -r -- "${3:-}" > "$PA_WRITE_PAYLOAD"
  _API_STATUS="$(<"$PA_WRITE_HTTP")"
  _API_RESPONSE="$PA_MARKER"
  return 0
}
api_post() { print -r -- "POST:$1" >> "$PA_CALL_LOG"; return 99; }
api_get() {
  print -r -- "GET:$1" >> "$PA_CALL_LOG"
  local n=0
  if [[ -f "$PA_GET_COUNT" ]]; then n=$(<"$PA_GET_COUNT"); fi
  n=$(( n + 1 ))
  print -r -- "$n" > "$PA_GET_COUNT"
  if (( n == 1 )); then
    _API_STATUS="$(<"$PA_GET_HTTP")"
    _API_RESPONSE="$(<"$PA_PREFLIGHT")"
  else
    _API_STATUS="$(<"$PA_READBACK_HTTP")"
    _API_RESPONSE="$(<"$PA_READBACK")"
  fi
  return 0
}
get_pat() { print -r -- called >> "$PA_GETPAT_LOG"; print -r -- 'offline-paset-fixture'; }

state_json() { # required reset
  print -r -- "{\"approvals_required\": $1, \"reset_approvals_on_push\": $2}"
}
set_preflight() { state_json "$1" "$2" > "$PA_PREFLIGHT"; }
set_readback()  { state_json "$1" "$2" > "$PA_READBACK"; }
raw_preflight() { print -r -- "$1" > "$PA_PREFLIGHT"; }
raw_readback()  { print -r -- "$1" > "$PA_READBACK"; }
set_get_http()      { print -r -- "$1" > "$PA_GET_HTTP"; }
set_readback_http() { print -r -- "$1" > "$PA_READBACK_HTTP"; }
set_write_http()    { print -r -- "$1" > "$PA_WRITE_HTTP"; }

# Reset transport state to the benign default (live 0 / reset false).
pa_prepare() {
  : > "$PA_CALL_LOG"; : > "$PA_GETPAT_LOG"
  rm -f "$PA_GET_COUNT" "$PA_WRITE_ENDPOINT" "$PA_WRITE_PAYLOAD"
  set_preflight 0 false
  set_readback 0 false
  set_get_http 200
  set_readback_http 200
  set_write_http 200
}

# Run the command against the CURRENT prepared state.
pa_run() { # args...
  RC=0
  OUT=$(cmd_project_approvals_set "$@" 2>&1) || RC=$?
  CALLS="$(<"$PA_CALL_LOG")"
  WRITES=$(grep -E '^(POST|PUT):' "$PA_CALL_LOG" || true)
  PA_WRITE_EP_VAL=''; if [[ -f "$PA_WRITE_ENDPOINT" ]]; then PA_WRITE_EP_VAL=$(<"$PA_WRITE_ENDPOINT"); fi
  PA_WRITE_PL_VAL=''; if [[ -f "$PA_WRITE_PAYLOAD" ]]; then PA_WRITE_PL_VAL=$(<"$PA_WRITE_PAYLOAD"); fi
  PA_GETPAT_VAL=''; if [[ -f "$PA_GETPAT_LOG" ]]; then PA_GETPAT_VAL=$(<"$PA_GETPAT_LOG"); fi
}

# Prepare + run in one step for the common default-state cases.
pa_case() { pa_prepare; pa_run "$@"; }

# Zero-request rejection helper: refusal before any credential/transport.
expect_no_request_rejection() { # label expected-substring
  if [[ $RC -ne 0 && "$OUT" == *"$2"* && -z "$CALLS" && -z "$PA_GETPAT_VAL" ]]; then
    pass "$1"
  else
    fail "$1 (rc=$RC getpat=[$PA_GETPAT_VAL] calls=[$CALLS] out=$OUT)"
  fi
}
call_seq() { awk '{printf "%s%s", (NR>1?" ":""), $0} END{print ""}' "$PA_CALL_LOG"; }

print "\nPart A — argument and usage validation (zero requests)"

pa_case
expect_no_request_rejection 'A1 missing project path refused' 'requires a namespaced project path'
pa_case fixture --required 2
expect_no_request_rejection 'A2 non-namespaced project refused' 'requires a namespaced project path'
pa_case fixture/project emma
expect_no_request_rejection 'A3 missing --required refused' '--required <n> is mandatory'
for bad in '01' '101' '-1' '2.0' '+2' ' 2' '1e2' '2 ' $'2\n'; do
  pa_case fixture/project emma --required "$bad"
  expect_no_request_rejection "A4 --required '${(qq)bad}' refused" 'canonical decimal integer'
done
pa_case fixture/project emma --required 2 --bogus
expect_no_request_rejection 'A5 unknown option refused' 'Unknown project-approvals-set option'
pa_case fixture/project emma --required 2 --required 3
expect_no_request_rejection 'A6 duplicate --required refused' 'Duplicate project-approvals-set option: --required'
pa_case fixture/project emma --required
expect_no_request_rejection 'A7 --required without value refused' '--required requires a value'
pa_case fixture/project emma --required 2 --reset-on-push yes
expect_no_request_rejection 'A8 bad --reset-on-push value refused' "'true' or 'false'"
pa_case fixture/project emma --required 2 --expect-current-required 2.5
expect_no_request_rejection 'A9 bad --expect-current-required refused' 'canonical decimal integer'
pa_case fixture/project nobody --required 2
expect_no_request_rejection 'A10 unknown agent refused' 'unknown agent'
pa_case fixture/project emma --required 2 --reset-on-push true --expect-current-required 0 --i-understand-ungoverned --extra
expect_no_request_rejection 'A11 trailing unknown option refused' 'Unknown project-approvals-set option'

print "\nPart B — Emma-only identity (zero requests)"

pa_case fixture/project ethan --required 2
if [[ $RC -ne 0 && "$OUT" == *'Emma-only'* && "$OUT" == *'No request was sent.'* && -z "$CALLS" && -z "$PA_GETPAT_VAL" ]]; then
  pass 'B1 non-emma (ethan) refused before any credential load or transport'
else
  fail "B1 (rc=$RC getpat=[$PA_GETPAT_VAL] calls=[$CALLS] out=$OUT)"
fi
pa_case fixture/project grace --required 2 --reset-on-push true
if [[ $RC -ne 0 && "$OUT" == *'Emma-only'* && -z "$CALLS" && -z "$PA_GETPAT_VAL" ]]; then
  pass 'B2 non-emma (grace) refused'
else
  fail "B2 (rc=$RC getpat=[$PA_GETPAT_VAL] calls=[$CALLS] out=$OUT)"
fi

print "\nPart B2 — Emma-only refusal at full-CLI entry precedes credential loading"

shim_dir="$TMPROOT/shim"; mkdir -p "$shim_dir"
loader_marker="$TMPROOT/loader.marker"
transport_marker="$TMPROOT/transport.marker"
cat > "$shim_dir/security" <<SHIM
#!/bin/zsh
print -r -- called >> "$loader_marker"
print -r -- 'glpat-offline-secret'
SHIM
cat > "$shim_dir/curl" <<SHIM
#!/bin/zsh
print -r -- called >> "$transport_marker"
exit 22
SHIM
chmod +x "$shim_dir/security" "$shim_dir/curl"
run_paset_cli() { # args...
  rm -f "$loader_marker" "$transport_marker"
  RC=0
  CLI_OUT=$(env -i PATH="$shim_dir:$PATH" HOME="$TMPROOT" ZDOTDIR="$TMPROOT" TMPDIR="$TMPROOT" \
    OELITE_VALIDATE_PATS=true zsh "$WRAPPER" project-approvals-set "$@" 2>&1) || RC=$?
}
run_paset_cli fixture/project ethan --required 2
if [[ $RC -ne 0 && "$CLI_OUT" == *'Emma-only'* && ! -e "$loader_marker" && ! -e "$transport_marker" && "$CLI_OUT" != *'glpat-offline-secret'* ]]; then
  pass 'B3 CLI non-emma refusal: no Keychain access, no network, no token echo'
else
  fail "B3 (rc=$RC loader=$([[ -e $loader_marker ]] && echo yes || echo no) transport=$([[ -e $transport_marker ]] && echo yes || echo no))"
fi
# Positive control: an emma caller with a valid shape DOES reach the credential
# loader / transport (proving the B3 markers would have fired otherwise).
run_paset_cli fixture/project emma --required 2 --reset-on-push true
if [[ -e "$loader_marker" || -e "$transport_marker" ]]; then
  pass 'B4 positive control: emma caller reaches credential loading/transport'
else
  fail "B4 positive control did not reach the loader/transport (rc=$RC)"
fi

print "\nPart C — preflight and compare-and-set refusal"

pa_prepare; set_preflight 0 false; pa_run fixture/project emma --required 2 --expect-current-required 2
if [[ $RC -ne 0 && "$OUT" == *'compare-and-set mismatch'* && "$OUT" == *'observed=0'* && -z "$WRITES" && $(grep -c '^GET:' "$PA_CALL_LOG") == 1 ]]; then
  pass 'C1 CAS mismatch refused naming the observed value; no write, one preflight read'
else
  fail "C1 (rc=$RC writes=[$WRITES] calls=[$CALLS] out=$OUT)"
fi
pa_prepare; set_preflight 3 true; pa_run fixture/project emma --required 0 --i-understand-ungoverned --expect-current-required 2
if [[ $RC -ne 0 && "$OUT" == *'observed=3'* && -z "$WRITES" ]]; then
  pass 'C2 CAS mismatch reports the live value (3), not the expected (2)'
else
  fail "C2 (rc=$RC writes=[$WRITES] out=$OUT)"
fi
pa_prepare; set_get_http 403; pa_run fixture/project emma --required 2
if [[ $RC -ne 0 && "$OUT" == *'preflight'* && "$OUT" == *'HTTP 403'* && -z "$WRITES" ]]; then
  pass 'C3 preflight entitlement failure refuses before any write'
else
  fail "C3 (rc=$RC writes=[$WRITES] out=$OUT)"
fi
for bad in 'not-json' '{}' 'null' '[1]' \
           '{"approvals_required": 2}' \
           '{"approvals_required": "2", "reset_approvals_on_push": false}' \
           '{"approvals_required": true, "reset_approvals_on_push": false}' \
           '{"approvals_required": 2, "reset_approvals_on_push": "false"}' \
           '{"approvals_required": 2, "reset_approvals_on_push": false, "approvals_required": 3}' \
           '{"approvals_required": 2, "approvals_before_merge": 3, "reset_approvals_on_push": false}'; do
  pa_prepare; raw_preflight "$bad"; pa_run fixture/project emma --required 2
  if [[ $RC -ne 0 && "$OUT" == *'malformed or ambiguous approval evidence'* && -z "$WRITES" ]]; then
    pass "C4 malformed preflight refused (${(qq)bad})"
  else
    fail "C4 (${(qq)bad}) rc=$RC writes=[$WRITES] out=$OUT"
  fi
done
# approvals_before_merge alone is accepted as the required field.
pa_prepare; raw_preflight '{"approvals_before_merge": 0, "reset_approvals_on_push": false}'; raw_readback '{"approvals_before_merge": 2, "reset_approvals_on_push": true}'
pa_run fixture/project emma --required 2 --reset-on-push true
[[ $RC -eq 0 && "$OUT" == *'[READBACK]'* ]] &&
  pass 'C5 approvals_before_merge alias accepted for preflight/read-back' ||
  fail "C5 (rc=$RC out=$OUT)"

print "\nPart D — --required 0 guard and override"

pa_prepare; set_preflight 1 false; pa_run fixture/project emma --required 0
if [[ $RC -ne 0 && "$OUT" == *'ungoverned'* && "$OUT" == *'--i-understand-ungoverned'* && -z "$WRITES" ]]; then
  pass 'D1 --required 0 refused without the explicit override; no write'
else
  fail "D1 (rc=$RC writes=[$WRITES] out=$OUT)"
fi
pa_prepare; set_preflight 1 false; set_readback 0 false
pa_run fixture/project emma --required 0 --i-understand-ungoverned
if [[ $RC -ne 0 && "$OUT" == *'[WARN]'* && "$OUT" == *'lowers approvals_before_merge from 1 to 0'* &&
      "$OUT" == *'was NOT applied'* && "$OUT" == *'no count parameter'* && -z "$WRITES" ]]; then
  pass 'D2 --i-understand-ungoverned passes the guard (lowering warns) but the count is refused unwritten — the EE surface declares booleans only'
else
  fail "D2 (rc=$RC payload=[$PA_WRITE_PL_VAL] out=$OUT)"
fi

print "\nPart E — successful write, request shape and read-back"

# Success path: the count already matches (2), so only the reset half is
# written. The EE approval-setting surface declares BOOLEAN settings only and
# enforces at_least_one_of (review !267 note 134706), so the body is exactly
# one declared key: retain_approvals_on_push, the inverse of the desired reset.
pa_prepare; set_preflight 2 false; set_readback 2 true
pa_run fixture/project emma --required 2 --reset-on-push true
if [[ $RC -eq 0 &&
      "$PA_WRITE_EP_VAL" == '/projects/fixture%2Fproject/merge_request_approval_setting' &&
      "$PA_WRITE_PL_VAL" == '{"retain_approvals_on_push":false}' &&
      "$(call_seq)" == "GET:/projects/fixture%2Fproject/approvals PUT:/projects/fixture%2Fproject/merge_request_approval_setting GET:/projects/fixture%2Fproject/approvals" ]]; then
  pass 'E1 reset half is written to the EE approval-setting endpoint as retain_approvals_on_push (inverse), then read-back (GET PUT GET)'
else
  fail "E1 (rc=$RC endpoint=[$PA_WRITE_EP_VAL] payload=[$PA_WRITE_PL_VAL] seq=[$(call_seq)] out=$OUT)"
fi
if [[ "$OUT" == *'[READBACK] project=fixture/project'* &&
      "$OUT" == *'[READBACK] approvals_before_merge=2 (verified)'* &&
      "$OUT" == *'[READBACK] reset_approvals_on_push=true (verified; written as retain_approvals_on_push=false)'* &&
      "$OUT" == *'[OK] project-approvals-set'* && "$OUT" != *"$PA_MARKER"* ]]; then
  pass 'E2 read-back block names the verified values and the inverted write mapping; never echoes the raw response'
else
  fail "E2 (out=$OUT)"
fi
pa_prepare; set_preflight 2 true; set_readback 2 false
pa_run fixture/project emma --required 2 --reset-on-push false
[[ $RC -eq 0 && "$PA_WRITE_PL_VAL" == '{"retain_approvals_on_push":true}' ]] &&
  pass 'E3 --reset-on-push false is written as retain_approvals_on_push=true and verified' ||
  fail "E3 (rc=$RC payload=[$PA_WRITE_PL_VAL] out=$OUT)"
# Omitted --reset-on-push preserves the current reset value: no reset write is
# issued. The count still differs (0 vs 2) and is NOT settable on this
# surface, so the command refuses the count without any write.
pa_prepare; set_preflight 0 true; set_readback 0 true
pa_run fixture/project emma --required 2
if [[ $RC -ne 0 && "$OUT" == *'was NOT applied'* && -z "$WRITES" ]]; then
  pass 'E4 omitted --reset-on-push preserves the current reset value (no reset write); the differing count is refused unwritten'
else
  fail "E4 (rc=$RC payload=[$PA_WRITE_PL_VAL] out=$OUT)"
fi
pa_prepare; set_preflight 2 false; set_readback 2 true
pa_run oelite/helios/kortex emma --required 2 --reset-on-push true
[[ $RC -eq 0 && "$PA_WRITE_EP_VAL" == '/projects/oelite%2Fhelios%2Fkortex/merge_request_approval_setting' ]] &&
  pass 'E5 project path is URL-encoded in the write endpoint' ||
  fail "E5 (rc=$RC endpoint=[$PA_WRITE_EP_VAL])"
# Only HTTP 200 is write-attempted on the EE approval-setting endpoint; 201 is
# not a settings-write success on this surface and must refuse.
pa_prepare; set_preflight 0 false; set_readback 2 true; set_write_http 201
pa_run fixture/project emma --required 2 --reset-on-push true
if [[ $RC -ne 0 && "$OUT" == *"write: HTTP 201"* && "$OUT" == *'NOT verified'* &&
      "$(call_seq)" == "GET:/projects/fixture%2Fproject/approvals PUT:/projects/fixture%2Fproject/merge_request_approval_setting" ]]; then
  pass 'E6 HTTP 201 is refused on the EE approval-setting endpoint (no read-back, no success claim)'
else
  fail "E6 (rc=$RC out=$OUT)"
fi
# Issue #228 rollout incident mirror: the live settings write used the POST
# verb against the project edit endpoint (HTTP 404 on every repo). The success
# path must carry exactly one PUT to the EE setting surface and zero POST calls.
pa_prepare; set_preflight 0 false; set_readback 2 true
pa_run fixture/project emma --required 2 --reset-on-push true
if [[ $RC -eq 0 && "$(grep -c '^PUT:' "$PA_CALL_LOG")" == 1 && "$(grep -c '^POST:' "$PA_CALL_LOG")" == 0 ]]; then
  pass 'E7 #228 incident mirror: settings write is PUT (EE setting surface), never POST'
else
  fail "E7 (rc=$RC seq=[$(call_seq)] out=$OUT)"
fi
# E8: only-declared-keys / at_least_one_of compliance. The EE approval-setting
# surface filters undeclared keys and requires at least one declared key
# (review !267 note 134706), so the body must be EXACTLY one declared boolean
# key — anchored regex, no count key, no undeclared key.
pa_prepare; set_preflight 2 false; set_readback 2 true
pa_run fixture/project emma --required 2 --reset-on-push true
if [[ $RC -eq 0 ]] &&
   print -r -- "$PA_WRITE_PL_VAL" | grep -qE '^\{"(allow_author_approval|allow_committer_approval|allow_overrides_to_approver_list_per_merge_request|retain_approvals_on_push|selective_code_owner_removals|require_password_to_approve|require_reauthentication_to_approve)":(true|false)\}$' &&
   [[ "$PA_WRITE_PL_VAL" != *'approvals_before_merge'* && "$PA_WRITE_PL_VAL" != *'reset_approvals_on_push'* ]]; then
  pass 'E8 write body is exactly one DECLARED boolean key (at_least_one_of compliant; no count key, no undeclared key)'
else
  fail "E8 (rc=$RC payload=[$PA_WRITE_PL_VAL])"
fi
# E9: polarity inversion in BOTH directions — the wrapper must map desired
# reset-on-push to the inverse retain_approvals_on_push.
pa_prepare; set_preflight 2 false; set_readback 2 true
pa_run fixture/project emma --required 2 --reset-on-push true
dir_true="$PA_WRITE_PL_VAL"
pa_prepare; set_preflight 2 true; set_readback 2 false
pa_run fixture/project emma --required 2 --reset-on-push false
dir_false="$PA_WRITE_PL_VAL"
if [[ "$dir_true" == '{"retain_approvals_on_push":false}' && "$dir_false" == '{"retain_approvals_on_push":true}' ]]; then
  pass 'E9 polarity inversion: desired reset=true writes retain=false; desired reset=false writes retain=true'
else
  fail "E9 (true->[$dir_true] false->[$dir_false])"
fi
# E10: count refusal diagnostic, no-write variant. The reset half already
# matches, so nothing writable differs: the count must be refused WITHOUT any
# write, naming the surface limit and the human-gated rules audit.
pa_prepare; set_preflight 0 true; set_readback 0 true
pa_run fixture/project emma --required 2 --reset-on-push true
if [[ $RC -ne 0 &&
      "$OUT" == *'approvals_before_merge=2 was NOT applied'* &&
      "$OUT" == *'boolean settings only'* &&
      "$OUT" == *'no count parameter'* &&
      "$OUT" == *'#134047 / #134181'* &&
      "$OUT" == *'approval-rules surface'* &&
      -z "$WRITES" && "$OUT" != *'[OK] project-approvals-set'* ]]; then
  pass 'E10 count-unsettable diagnostic names the surface limit and the #134047 rules gate; refused with ZERO writes'
else
  fail "E10 (rc=$RC writes=[$WRITES] out=$OUT)"
fi
# E11: count refusal AFTER the boolean half is applied, with the inverted
# read-back mapping disclosed. The reset half is written and verified via the
# reset-vs-reset comparison; the count still differs at read-back, so the
# command exits nonzero with no count success claim — exactly one PUT.
pa_prepare; set_preflight 0 false; set_readback 1 true
pa_run fixture/project emma --required 2 --reset-on-push true
if [[ $RC -ne 0 &&
      "$OUT" == *'[READBACK] reset_approvals_on_push=true (verified; written as retain_approvals_on_push=false)'* &&
      "$OUT" == *'approvals_before_merge=2 was NOT applied'* &&
      "$OUT" == *'observed approvals_before_merge=1'* &&
      "$OUT" != *'approvals_before_merge=2 (verified)'* &&
      "$OUT" != *'[OK] project-approvals-set'* &&
      "$(grep -c '^PUT:' "$PA_CALL_LOG")" -eq 1 ]]; then
  pass 'E11 boolean half applied and read-back verified (inverted mapping) while the count is refused — no count success claim, one PUT'
else
  fail "E11 (rc=$RC out=$OUT)"
fi

print "\nPart F — lowering warning and idempotent no-op"

pa_prepare; set_preflight 2 true; set_readback 1 true
pa_run fixture/project emma --required 1 --reset-on-push true
if [[ $RC -ne 0 && "$OUT" == *'[WARN]'* && "$OUT" == *'lowers approvals_before_merge from 2 to 1'* &&
      "$OUT" == *'was NOT applied'* && -z "$WRITES" ]]; then
  pass 'F1 lowering below the current count warns, but the count is not writable on this surface — refused unwritten (nonzero)'
else
  fail "F1 (rc=$RC writes=[$WRITES] out=$OUT)"
fi
pa_prepare; set_preflight 0 false; set_readback 2 true
pa_run fixture/project emma --required 2 --reset-on-push true
[[ $RC -eq 0 && "$OUT" != *'lowers approvals_before_merge'* ]] &&
  pass 'F2 raising the floor does not warn' ||
  fail "F2 (rc=$RC out=$OUT)"
pa_prepare; set_preflight 2 true; set_readback 2 true
pa_run fixture/project emma --required 2 --reset-on-push true
if [[ $RC -eq 0 && -z "$WRITES" && "$OUT" == *'no write needed'* && $(grep -c '^GET:' "$PA_CALL_LOG") == 1 ]]; then
  pass 'F3 matching values are an idempotent no-op (no write)'
else
  fail "F3 (rc=$RC writes=[$WRITES] out=$OUT)"
fi

print "\nPart G — failed or mismatched read-back exits nonzero"

pa_prepare; set_preflight 2 true; set_readback 2 true
pa_run fixture/project emma --required 2 --reset-on-push false
if [[ $RC -ne 0 && "$OUT" == *'read-back mismatch'* &&
      "$OUT" == *'wrote retain_approvals_on_push=true (intended reset_approvals_on_push=false)'* &&
      "$OUT" == *'observed reset_approvals_on_push=true'* &&
      "$OUT" == *'NOT verified'* && "$OUT" != *'[OK] project-approvals-set'* ]] && \
     [[ $(grep -c '^PUT:' "$PA_CALL_LOG") -eq 1 ]] && \
     [[ "$(cat "$PA_PREFLIGHT")" == '{"approvals_required": 2, "reset_approvals_on_push": true}' ]]; then
  pass 'G1 inverted read-back mapping (false direction): retained-but-not-reset write is caught; mismatch names retain/intended/observed, one attempt, fixture unchanged'
else
  fail "G1 (rc=$RC out=$OUT)"
fi
pa_prepare; set_preflight 0 false; set_readback_http 500
pa_run fixture/project emma --required 2 --reset-on-push true
[[ $RC -ne 0 && "$OUT" == *'read-back: HTTP 500'* && "$OUT" == *'NOT verified'* ]] &&
  pass 'G2 read-back HTTP failure exits nonzero' ||
  fail "G2 (rc=$RC out=$OUT)"
pa_prepare; set_preflight 0 false; raw_readback 'garbage'
pa_run fixture/project emma --required 2 --reset-on-push true
[[ $RC -ne 0 && "$OUT" == *'read-back'* && "$OUT" != *'[OK] project-approvals-set'* ]] &&
  pass 'G3 malformed read-back exits nonzero' ||
  fail "G3 (rc=$RC out=$OUT)"
pa_prepare; set_preflight 0 false; set_write_http 403
pa_run fixture/project emma --required 2 --reset-on-push true
if [[ $RC -ne 0 && "$OUT" == *'write: HTTP 403'* && "$OUT" == *'NOT verified'* &&
      "$(call_seq)" == "GET:/projects/fixture%2Fproject/approvals PUT:/projects/fixture%2Fproject/merge_request_approval_setting" ]]; then
  pass 'G4 write failure exits nonzero and skips the read-back'
else
  fail "G4 (rc=$RC seq=[$(call_seq)] out=$OUT)"
fi
# Incident #229 mirror: the settings write returns HTTP 200 but the settings do
# NOT change (the deprecated project-edit silent no-op). An accepted status must
# never relax the read-back: this exits nonzero with no success claim and one
# attempt, leaving the live settings untouched.
pa_prepare; set_preflight 0 false; set_readback 0 false; set_write_http 200
pa_run fixture/project emma --required 2 --reset-on-push true
if [[ $RC -ne 0 && "$OUT" == *'read-back mismatch'* && "$OUT" == *'NOT verified'* &&
      "$OUT" == *'wrote retain_approvals_on_push=false (intended reset_approvals_on_push=true)'* &&
      "$OUT" == *'observed reset_approvals_on_push=false'* &&
      "$OUT" != *'[OK] project-approvals-set'* && "$(cat "$PA_READBACK")" == '{"approvals_required": 0, "reset_approvals_on_push": false}' &&
      $(grep -c '^PUT:' "$PA_CALL_LOG") -eq 1 ]]; then
  pass 'G5 incident mirror (#229): 200 accepted, unchanged settings caught by the inverted read-back mapping (nonzero, zero settings change)'
else
  fail "G5 (rc=$RC out=$OUT)"
fi
# Only HTTP 200 counts as write-attempted; any other success-class code refuses.
for code in 201 202 204; do
  pa_prepare; set_preflight 0 false; set_readback 2 true; set_write_http "$code"
  pa_run fixture/project emma --required 2 --reset-on-push true
  if [[ $RC -ne 0 && "$OUT" == *"write: HTTP $code"* && "$OUT" == *'NOT verified'* &&
        "$(call_seq)" == "GET:/projects/fixture%2Fproject/approvals PUT:/projects/fixture%2Fproject/merge_request_approval_setting" ]]; then
    pass "G6 write HTTP $code is not an accepted status (nonzero, no read-back)"
  else
    fail "G6/$code (rc=$RC seq=[$(call_seq)] out=$OUT)"
  fi
done

print "\nPart H — project-approval-rules (read-only rules listing)"

HR_URL="$TMPROOT/hr.url"
HR_HTTP="$TMPROOT/hr.http"
HR_JSON="$TMPROOT/hr.json"
HR_MARKER='synthetic-sensitive-response'
print -r -- 200 > "$HR_HTTP"

# Rules-specific read-only transport double: records the URL and returns the
# fixture body. The command performs exactly one GET and never writes.
api_get() {
  print -r -- "GET:$1" >> "$PA_CALL_LOG"
  print -r -- "$1" > "$HR_URL"
  _API_STATUS="$(<"$HR_HTTP")"
  _API_RESPONSE="$(<"$HR_JSON")"
  return 0
}
hr_prepare() {
  : > "$PA_CALL_LOG"; : > "$PA_GETPAT_LOG"
  rm -f "$HR_URL"
  print -r -- 200 > "$HR_HTTP"
  print -r -- '[]' > "$HR_JSON"
}
hr_run() { # args...
  RC=0
  HR_OUT=$(cmd_project_approval_rules "$@" 2>&1) || RC=$?
  HR_URL_VAL=''; if [[ -f "$HR_URL" ]]; then HR_URL_VAL=$(<"$HR_URL"); fi
  HR_GETPAT_VAL=''; if [[ -f "$PA_GETPAT_LOG" ]]; then HR_GETPAT_VAL=$(<"$PA_GETPAT_LOG"); fi
}

hr_prepare; hr_run
if [[ $RC -ne 0 && "$HR_OUT" == *'requires a namespaced project path'* && -z "$HR_URL_VAL" && -z "$HR_GETPAT_VAL" ]]; then
  pass 'H1 missing project path refused before any credential load or transport'
else
  fail "H1 (rc=$RC getpat=[$HR_GETPAT_VAL] url=[$HR_URL_VAL] out=$HR_OUT)"
fi
hr_prepare; hr_run fixture/project nobody
if [[ $RC -ne 0 && "$HR_OUT" == *'Unknown agent'* && -z "$HR_URL_VAL" && -z "$HR_GETPAT_VAL" ]]; then
  pass 'H2 unknown agent refused before any credential load or transport'
else
  fail "H2 (rc=$RC getpat=[$HR_GETPAT_VAL] url=[$HR_URL_VAL] out=$HR_OUT)"
fi
hr_prepare; hr_run fixture/project emma
if [[ $RC -eq 0 && "$HR_URL_VAL" == '/projects/fixture%2Fproject/approval_rules' &&
      "$HR_OUT" == *'Approval rules:             0'* &&
      "$HR_OUT" == *'No approval rules defined'* && "$HR_OUT" != *"$HR_MARKER"* ]]; then
  pass 'H3 empty rule set reported read-only from the encoded approval_rules endpoint'
else
  fail "H3 (rc=$RC url=[$HR_URL_VAL] out=$HR_OUT)"
fi
print -r -- '[{"id":42,"name":"OElite required approvals","rule_type":"any_approver","approvals_required":1,"eligible_approvers":[{"id":7,"username":"synthetic-sensitive-response"},{"id":12,"username":"synthetic-sensitive-response-2"}],"groups":[],"protected_branches":[]}]' > "$HR_JSON"
hr_run fixture/project emma
if [[ $RC -eq 0 &&
      "$HR_OUT" == *'ID        NAME                                  REQUIRED  ELIGIBLE APPROVERS'* &&
      "$HR_OUT" == *'Approval rules:             1'* ]] &&
   print -r -- "$HR_OUT" | grep -qE '^42 +OElite required approvals +1 +2$'; then
  pass 'H4 documented eligible_approvers shape yields the real approver count (2)'
else
  fail "H4 (rc=$RC out=$HR_OUT)"
fi
if [[ "$HR_OUT" != *"$HR_MARKER"* && "$HR_OUT" != *'offline-paset-fixture'* ]]; then
  pass 'H5 listing is value-free: no approver usernames and no credential echo'
else
  fail "H5 (out=$HR_OUT)"
fi
print -r -- '[{"id":42,"name":"ids rule","rule_type":"any_approver","approvals_required":1,"eligible_approvers_ids":[7,12]}]' > "$HR_JSON"
hr_run fixture/project emma
[[ $RC -eq 0 ]] && print -r -- "$HR_OUT" | grep -qE '^42 +ids rule +1 +2$' &&
  pass 'H8 ids-only eligible_approvers_ids fallback yields the count when the documented array is absent' ||
  fail "H8 (rc=$RC out=$HR_OUT)"
print -r -- '[{"id":42,"name":"no approvers","rule_type":"any_approver","approvals_required":1}]' > "$HR_JSON"
hr_run fixture/project emma
[[ $RC -eq 0 ]] && print -r -- "$HR_OUT" | grep -qE '^42 +no approvers +1 +0$' &&
  pass 'H9 absent approver fields report 0 with no error' ||
  fail "H9 (rc=$RC out=$HR_OUT)"
hr_prepare; print -r -- 403 > "$HR_HTTP"
hr_run fixture/project emma
if [[ $RC -ne 0 && "$HR_OUT" == *'HTTP 403'* && "$HR_OUT" != *'Approval rules:'* ]]; then
  pass 'H6 non-2xx rules read fails closed with no partial table'
else
  fail "H6 (rc=$RC out=$HR_OUT)"
fi
for bad in 'garbage' '{}' 'null' '[1]' '[{"id":"42","name":"x","approvals_required":1}]' \
           '[{"id":42,"name":"x","approvals_required":"1"}]' \
           '[{"id":42,"approvals_required":1}]' \
           '[{"id":42,"name":"x","approvals_required":1,"eligible_approvers":"7"}]' \
           '[{"id":42,"name":"x","approvals_required":1,"eligible_approvers":[7,12]}]' \
           '[{"id":42,"name":"x","approvals_required":1,"eligible_approvers":[{"id":7}],"eligible_approvers_ids":[7,12]}]' \
           '[{"id":42,"name":"x","approvals_required":1,"eligible_approvers":[{"id":7}],"eligible_approvers_ids":"7"}]' \
           '[{"id":42,"name":"x","approvals_required":1,"eligible_approvers_ids":"7"}]' \
           '[{"id":42,"name":"x","approvals_required":1,"id":43}]'; do
  hr_prepare; print -r -- "$bad" > "$HR_JSON"
  hr_run fixture/project emma
  if [[ $RC -ne 0 && "$HR_OUT" != *'Approval rules:'* && "$HR_OUT" != *"$HR_MARKER"* ]]; then
    pass "H7 malformed rules evidence refused (${(qq)bad})"
  else
    fail "H7 (${(qq)bad}) rc=$RC out=$HR_OUT"
  fi
done

print "\nPart I — project-approval-setting (read-only EE surface diagnostic, #229)"

IQ_URL="$TMPROOT/iq.url"
IQ_HTTP="$TMPROOT/iq.http"
IQ_JSON="$TMPROOT/iq.json"
print -r -- 200 > "$IQ_HTTP"
# EE-surface transport double: records the URL, returns the fixture body.
api_get() {
  print -r -- "GET:$1" >> "$PA_CALL_LOG"
  print -r -- "$1" > "$IQ_URL"
  _API_STATUS="$(<"$IQ_HTTP")"
  _API_RESPONSE="$(<"$IQ_JSON")"
  return 0
}
iq_prepare() {
  : > "$PA_CALL_LOG"; : > "$PA_GETPAT_LOG"
  rm -f "$IQ_URL"
  print -r -- 200 > "$IQ_HTTP"
  print -r -- '{"retain_approvals_on_push":{"value":true,"locked":false,"inherited_from":null},"allow_author_approval":{"value":false,"locked":false,"inherited_from":null}}' > "$IQ_JSON"
}
iq_run() { # args...
  RC=0
  IQ_OUT=$(cmd_project_approval_setting "$@" 2>&1) || RC=$?
  IQ_URL_VAL=''; if [[ -f "$IQ_URL" ]]; then IQ_URL_VAL=$(<"$IQ_URL"); fi
  IQ_GETPAT_VAL=''; if [[ -f "$PA_GETPAT_LOG" ]]; then IQ_GETPAT_VAL=$(<"$PA_GETPAT_LOG"); fi
}

iq_prepare; iq_run
if [[ $RC -ne 0 && "$IQ_OUT" == *'requires a namespaced project path'* && -z "$IQ_URL_VAL" && -z "$IQ_GETPAT_VAL" ]]; then
  pass 'I1 missing project path refused before any credential load or transport'
else
  fail "I1 (rc=$RC getpat=[$IQ_GETPAT_VAL] url=[$IQ_URL_VAL] out=$IQ_OUT)"
fi
iq_prepare; iq_run fixture/project nobody
if [[ $RC -ne 0 && "$IQ_OUT" == *'Unknown agent'* && -z "$IQ_URL_VAL" && -z "$IQ_GETPAT_VAL" ]]; then
  pass 'I2 unknown agent refused before any credential load or transport'
else
  fail "I2 (rc=$RC getpat=[$IQ_GETPAT_VAL] url=[$IQ_URL_VAL] out=$IQ_OUT)"
fi
iq_prepare; iq_run fixture/project emma
if [[ $RC -eq 0 &&
      "$IQ_URL_VAL" == '/projects/fixture%2Fproject/merge_request_approval_setting' &&
      "$IQ_OUT" == *'EE approval-setting surface'* &&
      "$IQ_OUT" == *'GET /projects/:id/merge_request_approval_setting'* ]] &&
   print -r -- "$IQ_OUT" | grep -qE '^retain_approvals_on_push +true +false$' &&
   print -r -- "$IQ_OUT" | grep -qE '^allow_author_approval +false +false$'; then
  pass 'I3 value/locked table read from the encoded EE approval-setting endpoint'
else
  fail "I3 (rc=$RC url=[$IQ_URL_VAL] out=$IQ_OUT)"
fi
if [[ "$IQ_OUT" != *'synthetic-sensitive-response'* && "$IQ_OUT" != *'offline-paset-fixture'* &&
      "$(grep -c -E '^(PUT|POST):' "$PA_CALL_LOG")" == 0 ]]; then
  pass 'I4 diagnostic is read-only and value-free (no write, no token/raw echo)'
else
  fail "I4 (out=$IQ_OUT calls=[$(call_seq)])"
fi
iq_prepare; print -r -- 403 > "$IQ_HTTP"
iq_run fixture/project emma
if [[ $RC -ne 0 && "$IQ_OUT" == *'HTTP 403'* && "$IQ_OUT" == *'fail-closed'* &&
      "$IQ_OUT" != *'SETTING'* && "$IQ_OUT" != *'Approvals required'* ]]; then
  pass 'I5 403 is reported as an entitlement boundary with no table (fail closed)'
else
  fail "I5 (rc=$RC out=$IQ_OUT)"
fi
for bad in 'garbage' '{}' 'null' '[]' \
           '{"retain_approvals_on_push":true}' \
           '{"retain_approvals_on_push":{"value":"true","locked":false}}' \
           '{"retain_approvals_on_push":{"value":true,"locked":"false"}}' \
           '{"retain_approvals_on_push":{"value":true,"locked":false},"a":2}' \
           '{"retain_approvals_on_push":{"value":true,"locked":false},"retain_approvals_on_push":{"value":false,"locked":false}}'; do
  iq_prepare; print -r -- "$bad" > "$IQ_JSON"
  iq_run fixture/project emma
  if [[ $RC -ne 0 && "$IQ_OUT" != *'SETTING'* && "$IQ_OUT" != *'synthetic-sensitive-response'* ]]; then
    pass "I6 malformed EE-surface evidence refused (${(qq)bad})"
  else
    fail "I6 (${(qq)bad}) rc=$RC out=$IQ_OUT"
  fi
done

unset -f api_get api_post api_put get_pat 2>/dev/null || true

print ""
print "════════════════════════════════════"
print "Results: $PASS passed, $FAIL failed"
if [[ $FAIL -gt 0 ]]; then exit 1; fi
print "ALL TESTS PASSED"
