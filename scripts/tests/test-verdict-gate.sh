#!/usr/bin/env zsh
# Offline negative suite for the #173 verdict-aware merge gate.
#
# Covers the refusal/allow matrix of the `mr-merge --verdict-gate` classifier
# (mr_merge_verdict_gate) and the command-level integration points, with NO
# network access and NO live merges:
#   * classifier-level: fixture notes JSON files only
#   * command-level: cmd_mr_merge with stubbed api_get/api_put, asserting the
#     verdict gate fires before any merge PUT and existing axes are unchanged
#
# Run from anywhere:
#   coding-standards/scripts/tests/test-verdict-gate.sh

set -euo pipefail

SCRIPT_DIR="${0:A:h}"
WRAPPER="$SCRIPT_DIR/../oelite-gitlab.sh"

PASS=0
FAIL=0
pass() { print -P "  %F{green}[PASS]%f $1"; PASS=$((PASS + 1)); }
fail() { print -P "  %F{red}[FAIL]%f $1"; FAIL=$((FAIL + 1)); }

TMPROOT="$(mktemp -d "${TMPDIR:-/tmp}/oelite-verdict-gate-test.XXXXXX")"
trap 'rm -rf "$TMPROOT"' EXIT

REVIEWED_SHA='76801c606a97b823b97b8da12152d3dcea2074d5'
OLD_SHA='0123456789abcdef0123456789abcdef01234567'

# Supply only synthetic credentials when the wrapper sources its environment.
security() {
  [[ "$1" == find-generic-password ]] || return 1
  print -r -- 'offline-verdict-fixture'
}
export OELITE_VALIDATE_PATS=false

source "$WRAPPER" help >/dev/null

note() { # id created author body
  print -r -- "{\"id\": $1, \"system\": false, \"created_at\": \"$2\", \"author\": {\"username\": \"$3\"}, \"body\": $(python3 -c 'import json,sys; print(json.dumps(sys.argv[1]))' "$4")}"
}

# The classifier follows the mr_merge_gate convention: it exits 0 and prints
# `REFUSE ...` on refusal, `PROCEED` on allowance. gate() captures both.
gate() {
  local file="$1" sha="$2"
  mr_merge_verdict_gate "$file" "$sha" 2>/dev/null
}

gate_refuses() { # fixture-output expected-refusal-line label
  local out="$1" expected="$2" label="$3"
  if [[ "$out" == "$expected" ]]; then
    pass "$label"
  else
    fail "$label (got: $out)"
  fi
}

gate_allows() { # fixture-output label
  local out="$1" label="$2"
  if [[ "$out" == 'PROCEED' ]]; then
    pass "$label"
  else
    fail "$label (got: $out)"
  fi
}

fixture() { # write args to a notes JSON file, print path
  local out_path="$TMPROOT/notes-$$.json"
  python3 - "$@" > "$out_path" <<'PY'
import json, sys
print(json.dumps(json.loads("[" + ",".join(sys.argv[1:]) + "]")))
PY
  print -r -- "$out_path"
}

# ────────────────────────────────────────────────────────────────────
print "\nPart A — classifier (offline, fixture notes only)"

# A1: HOLD at the reviewed SHA blocks.
F=$(fixture "$(note 11 2026-11-24T10:00:00Z maya.phanes '## HOLD: CI-conditional security hold')")
gate_refuses "$(gate "$F" "$REVIEWED_SHA")" 'REFUSE verdict 11 maya HOLD' \
  "A1 HOLD at the reviewed SHA blocks (names note, reviewer, verdict)"

# A2: HOLD then a later PASS by the same reviewer at the same SHA allows.
F=$(fixture \
  "$(note 11 2026-11-24T10:00:00Z maya.phanes '## HOLD')" \
  "$(note 12 2026-11-24T11:00:00Z maya.phanes '## PASS')")
gate_allows "$(gate "$F" "$REVIEWED_SHA")" \
  "A2 HOLD then later PASS by same reviewer allows (latest wins)"

# A3: PASS then a later HOLD by the same reviewer blocks (latest wins).
F=$(fixture \
  "$(note 11 2026-11-24T10:00:00Z maya.phanes '## PASS')" \
  "$(note 12 2026-11-24T11:00:00Z maya.phanes '## HOLD')")
gate_refuses "$(gate "$F" "$REVIEWED_SHA")" 'REFUSE verdict 12 maya HOLD' \
  "A3 PASS then later HOLD by same reviewer blocks (latest wins)"

# A4: HOLD scoped to an older SHA does not bind a new head.
F=$(fixture "$(note 11 2026-11-24T10:00:00Z maya.phanes "## HOLD at $OLD_SHA")")
gate_allows "$(gate "$F" "$REVIEWED_SHA")" \
  "A4 HOLD citing an older SHA does not block the new head"

# A5: CONDITIONAL without evidenced condition blocks.
F=$(fixture "$(note 21 2026-11-24T10:00:00Z olivia.phanes '## CONDITIONAL: merge only after E2E evidence')")
gate_refuses "$(gate "$F" "$REVIEWED_SHA")" 'REFUSE verdict 21 olivia CONDITIONAL' \
  "A5 CONDITIONAL without evidenced condition blocks"

# A6: explicit authorization naming reviewer, verdict and SHA allows.
F=$(fixture \
  "$(note 21 2026-11-24T10:00:00Z olivia.phanes '## CONDITIONAL: merge only after E2E evidence')" \
  "$(note 22 2026-11-24T11:30:00Z emma.phanes "AUTHORIZATION: clears olivia CONDITIONAL at $REVIEWED_SHA after E2E evidence recorded.")")
gate_allows "$(gate "$F" "$REVIEWED_SHA")" \
  "A6 explicit authorization (reviewer+verdict+SHA, postdates verdict) allows"

# A7: authorization omitting the verdict token refuses.
F=$(fixture \
  "$(note 21 2026-11-24T10:00:00Z olivia.phanes '## CONDITIONAL')" \
  "$(note 22 2026-11-24T11:30:00Z emma.phanes "AUTHORIZATION: clears olivia at $REVIEWED_SHA.")")
gate_refuses "$(gate "$F" "$REVIEWED_SHA")" 'REFUSE verdict 21 olivia CONDITIONAL' \
  "A7 authorization omitting the verdict token refuses"

# A8: authorization omitting the SHA refuses.
F=$(fixture \
  "$(note 21 2026-11-24T10:00:00Z maya.phanes '## HOLD')" \
  "$(note 22 2026-11-24T11:30:00Z emma.phanes 'AUTHORIZATION: clears maya HOLD.')")
gate_refuses "$(gate "$F" "$REVIEWED_SHA")" 'REFUSE verdict 21 maya HOLD' \
  "A8 authorization omitting the reviewed SHA refuses"

# A9: authorization predating the verdict refuses.
F=$(fixture \
  "$(note 22 2026-11-24T09:00:00Z emma.phanes "AUTHORIZATION: clears maya HOLD at $REVIEWED_SHA")" \
  "$(note 23 2026-11-24T10:00:00Z maya.phanes '## HOLD')")
gate_refuses "$(gate "$F" "$REVIEWED_SHA")" 'REFUSE verdict 23 maya HOLD' \
  "A9 authorization predating the verdict refuses"

# A10: verdict by an author outside the roster fails closed.
F=$(fixture "$(note 31 2026-11-24T10:00:00Z daniel.phanes '## HOLD')")
gate_refuses "$(gate "$F" "$REVIEWED_SHA")" 'REFUSE verdict_unknown_reviewer 31 daniel' \
  "A10 verdict by an unknown reviewer fails closed"

# A11: a note stating two distinct verdicts is ambiguous and fails closed.
F=$(fixture "$(note 32 2026-11-24T10:00:00Z grace.phanes '## HOLD
## PASS on the shell layer.')")
gate_refuses "$(gate "$F" "$REVIEWED_SHA")" 'REFUSE verdict_ambiguous 32' \
  "A11 ambiguous verdict text fails closed"

# A12: no verdict statements (empty notes) proceed — no contradicting verdict.
F=$(fixture "$(note 41 2026-11-24T10:00:00Z grace.phanes 'Looks good to me, thanks.')")
gate_allows "$(gate "$F" "$REVIEWED_SHA")" \
  "A12 notes without verdict statements proceed"

# A13: malformed notes evidence fails closed.
printf 'not json at all' > "$TMPROOT/bad.json"
gate_refuses "$(gate "$TMPROOT/bad.json" "$REVIEWED_SHA")" 'REFUSE verdict_notes_malformed' \
  "A13 malformed notes evidence fails closed"

# A14: a truncated (full-page) note history fails closed.
python3 - > "$TMPROOT/full.json" <<PY
import json
print(json.dumps([{"id": i, "system": False, "created_at": "2026-11-24T10:00:00Z",
                   "author": {"username": "grace.phanes"}, "body": "note %d" % i}
                  for i in range(100)]))
PY
gate_refuses "$(gate "$TMPROOT/full.json" "$REVIEWED_SHA")" 'REFUSE verdict_notes_truncated' \
  "A14 truncated note history fails closed"

# A15: CHANGES REQUESTED blocks; clearing vocabulary allows.
F=$(fixture "$(note 51 2026-11-24T10:00:00Z grace.phanes 'Verdict: CHANGES REQUESTED')")
gate_refuses "$(gate "$F" "$REVIEWED_SHA")" 'REFUSE verdict 51 grace CHANGES REQUESTED' \
  "A15 CHANGES REQUESTED blocks"
F=$(fixture "$(note 52 2026-11-24T10:00:00Z grace.phanes 'Verdict: APPROVED')")
gate_allows "$(gate "$F" "$REVIEWED_SHA")" "A15b APPROVED clears"
F=$(fixture "$(note 53 2026-11-24T10:00:00Z marcus.phanes '## CLEARED: architecture concern resolved')")
gate_allows "$(gate "$F" "$REVIEWED_SHA")" "A15c CLEARED clears"

# A16: an explicit superseded marker makes the verdict non-binding.
F=$(fixture "$(note 61 2026-11-24T10:00:00Z maya.phanes '## HOLD
Superseded: replaced by the PASS recorded after the sanctioned retry.')")
gate_allows "$(gate "$F" "$REVIEWED_SHA")" "A16 explicit superseded marker honoured"

# A17: system notes are ignored even when they contain verdict-like text.
python3 - > "$TMPROOT/sys.json" <<PY
import json
print(json.dumps([{"id": 71, "system": True, "created_at": "2026-11-24T10:00:00Z",
                   "author": {"username": "maya.phanes"}, "body": "## HOLD"}]))
PY
gate_allows "$(gate "$TMPROOT/sys.json" "$REVIEWED_SHA")" "A17 system notes ignored"

# ────────────────────────────────────────────────────────────────────
print "\nPart B — command integration (cmd_mr_merge, stubbed transport, no network)"

MERGE_CALL_LOG="$TMPROOT/calls.log"
MERGE_PAYLOAD_LOG="$TMPROOT/payload.log"
server_sha="$REVIEWED_SHA"
pipeline_status=success
pipeline_sha="$server_sha"
notes_fixture="$TMPROOT/none.json"
notes_http=200

api_get() {
  print -r -- "GET:$1" >> "$MERGE_CALL_LOG"
  case "$1" in
    */approvals)
      _API_STATUS=200
      _API_RESPONSE='{"approvals_required": 0, "approved_by": [{"user": {"username": "grace.phanes"}, "approved_at": "2026-11-24T12:00:00Z"}]}'
      return 0 ;;
    */notes*)
      _API_STATUS="$notes_http"
      _API_RESPONSE="$(<"$notes_fixture")"
      return 0 ;;
    *)
      _API_STATUS=200
      _API_RESPONSE="{\"sha\": \"$server_sha\", \"head_pipeline\": {\"status\": \"$pipeline_status\", \"sha\": \"$pipeline_sha\", \"created_at\": \"2026-11-24T12:00:00Z\"}, \"author\": {\"username\": \"daniel.phanes\"}, \"diff_refs\": {\"head_sha\": \"$server_sha\"}}"
      return 0 ;;
  esac
}
api_put() { print -r -- "PUT:$1" >> "$MERGE_CALL_LOG"; print -r -- "$3" > "$MERGE_PAYLOAD_LOG"; _API_STATUS=200; _API_RESPONSE="{\"state\": \"merged\", \"sha\": \"$REVIEWED_SHA\", \"diff_refs\": {\"head_sha\": \"$REVIEWED_SHA\"}}"; return 0; }
api_call() { print -r -- "unexpected:$1" >> "$MERGE_CALL_LOG"; return 99; }
get_pat() { print -r -- 'stub-token'; }
get_gitlab_project_path() { print -r -- oelite/test/project; }

print -r -- '[]' > "$TMPROOT/none.json"
: > "$MERGE_CALL_LOG"; : > "$MERGE_PAYLOAD_LOG"

merge_run() {
  : > "$MERGE_CALL_LOG"
  RC=0
  OUT=$(cmd_mr_merge oelite/test/project 999 "$@" 2>&1) || RC=$?
}

# B1: HOLD with --verdict-gate refuses BEFORE the merge PUT.
notes_fixture=$(fixture "$(note 11 2026-11-24T10:00:00Z maya.phanes '## HOLD')")
merge_run emma --sha "$REVIEWED_SHA" --verdict-gate
if [[ $RC -ne 0 && "$OUT" == *'active HOLD verdict from maya (note 11)'* && "$OUT" == *'No merge sent.'* ]] &&
   [[ "$(awk '{printf "%s%s", (NR>1?" ":""), $0} END{print ""}' "$MERGE_CALL_LOG")" == "GET:/projects/oelite%2Ftest%2Fproject/merge_requests/999 GET:/projects/oelite%2Ftest%2Fproject/merge_requests/999/approvals GET:/projects/oelite%2Ftest%2Fproject/merge_requests/999/notes?per_page=100&sort=asc&order_by=created_at" ]]; then
  pass "B1 HOLD blocks before the merge PUT (transport sequence exact, no PUT)"
else
  fail "B1 got rc=$RC calls=$(cat "$MERGE_CALL_LOG") out=$OUT"
fi

# B2: same MR without --verdict-gate merges exactly as today (opt-in preserved).
merge_run emma --sha "$REVIEWED_SHA"
if [[ $RC -eq 0 && "$OUT" == *'[OK] MR !999 merged by emma'* ]] && grep -q "PUT:" "$MERGE_CALL_LOG"; then
  pass "B2 without --verdict-gate behaviour unchanged (merge PUT sent)"
else
  fail "B2 got rc=$RC out=$OUT"
fi

# B3: HOLD then explicit authorization proceeds through the full command.
notes_fixture=$(fixture \
  "$(note 11 2026-11-24T10:00:00Z maya.phanes '## HOLD')" \
  "$(note 12 2026-11-24T11:00:00Z emma.phanes "AUTHORIZATION: clears maya HOLD at $REVIEWED_SHA")")
merge_run emma --sha "$REVIEWED_SHA" --verdict-gate
[[ $RC -eq 0 && "$OUT" == *'[OK] MR !999 merged by emma'* ]] \
  && pass "B3 explicit authorization proceeds end-to-end" \
  || fail "B3 got rc=$RC out=$OUT"

# B4: notes endpoint failure fails closed before any PUT.
notes_fixture="$TMPROOT/none.json"
notes_http=500
merge_run emma --sha "$REVIEWED_SHA" --verdict-gate
notes_http=200
if [[ $RC -ne 0 && "$OUT" == *'verdict notes could not be fetched (HTTP 500)'* ]] && ! grep -q "PUT:" "$MERGE_CALL_LOG"; then
  pass "B4 unavailable notes evidence fails closed before the merge PUT"
else
  fail "B4 got rc=$RC out=$OUT"
fi

# B5: non-emma identity refused before any request (unchanged by the gate).
merge_run grace --sha "$REVIEWED_SHA" --verdict-gate
if [[ $RC -ne 0 && "$OUT" == *"the 'grace' identity cannot merge"* ]] && [[ ! -s "$MERGE_CALL_LOG" ]]; then
  pass "B5 non-emma identity refused before any API request"
else
  fail "B5 got rc=$RC out=$OUT"
fi

# B6: failed pipeline still requires the explicit override flag (unchanged).
notes_fixture="$TMPROOT/none.json"
pipeline_status=failed
merge_run emma --sha "$REVIEWED_SHA" --verdict-gate
if [[ $RC -ne 0 && "$OUT" == *"head pipeline is 'failed' (not success)"* && "$OUT" == *'--i-understand-failed-pipeline'* ]]; then
  pass "B6 failed pipeline refuses without --i-understand-failed-pipeline (verdict gate present)"
else
  fail "B6 got rc=$RC out=$OUT"
fi
merge_run emma --sha "$REVIEWED_SHA" --verdict-gate --i-understand-failed-pipeline
pipeline_status=success
[[ $RC -eq 0 && "$OUT" == *'[OK] MR !999 merged by emma'* ]] \
  && pass "B6b --i-understand-failed-pipeline override still admits a failed pipeline" \
  || fail "B6b got rc=$RC out=$OUT"

# B7: verdict refusal does not disclose credential material.
notes_fixture=$(fixture "$(note 11 2026-11-24T10:00:00Z maya.phanes '## HOLD')")
merge_run emma --sha "$REVIEWED_SHA" --verdict-gate
if ! print -r -- "$OUT" | grep -qE 'glpat-|PRIVATE-TOKEN|stub-token'; then
  pass "B7 verdict refusal does not disclose PAT material"
else
  fail "B7 verdict refusal disclosed credential material: $OUT"
fi

print ""
print "Results: $PASS passed, $FAIL failed"
if [[ $FAIL -ne 0 ]]; then
  exit 1
fi
exit 0
