#!/usr/bin/env zsh
# Offline negative suite for the #173 verdict-aware merge gate.
#
# Covers the refusal/allow matrix of the `mr-merge --verdict-gate` classifier
# (mr_merge_verdict_gate) and the command-level integration points, with NO
# network access and NO live merges:
#   * classifier-level: fixture notes JSON page files only
#   * command-level: cmd_mr_merge with stubbed api_get/api_put, asserting the
#     verdict gate fires before any merge PUT and existing axes are unchanged
#
# Classifier signature (post-#173 fix round):
#   mr_merge_verdict_gate <expected-sha> <page1.json> [page2.json ...]
#   mr_merge_verdict_gate --page-count <page.json>   (prints note count)
#
# Run from anywhere:
#   coding-standards/scripts/tests/test-verdict-gate.sh

set -euo pipefail

SCRIPT_DIR="${0:A:h}"
WRAPPER="$SCRIPT_DIR/../oelite-gitlab.sh"
FIXTURES="$SCRIPT_DIR/fixtures"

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
gate() { # sha page...
  local sha="$1"; shift
  mr_merge_verdict_gate "$sha" "$@" 2>/dev/null
}

# #188: classifier call carrying the MR author, as the merge path now does.
gate_author() { # sha mr-author page...
  local sha="$1" author="$2"; shift 2
  mr_merge_verdict_gate "$sha" --mr-author "$author" "$@" 2>/dev/null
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

gate_blocks() { # fixture-output label  (any REFUSE, i.e. not PROCEED)
  local out="$1" label="$2"
  if [[ "$out" == REFUSE* ]]; then
    pass "$label"
  else
    fail "$label (got: $out)"
  fi
}

fixture() { # write args to a notes JSON page file, print path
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
gate_refuses "$(gate "$REVIEWED_SHA" "$F")" 'REFUSE verdict 11 maya HOLD' \
  "A1 HOLD at the reviewed SHA blocks (names note, reviewer, verdict)"

# A2: HOLD then a later PASS by the same reviewer at the same SHA allows.
F=$(fixture \
  "$(note 11 2026-11-24T10:00:00Z maya.phanes '## HOLD')" \
  "$(note 12 2026-11-24T11:00:00Z maya.phanes '## PASS')")
gate_allows "$(gate "$REVIEWED_SHA" "$F")" \
  "A2 HOLD then later PASS by same reviewer allows (latest wins)"

# A3: PASS then a later HOLD by the same reviewer blocks (latest wins).
F=$(fixture \
  "$(note 11 2026-11-24T10:00:00Z maya.phanes '## PASS')" \
  "$(note 12 2026-11-24T11:00:00Z maya.phanes '## HOLD')")
gate_refuses "$(gate "$REVIEWED_SHA" "$F")" 'REFUSE verdict 12 maya HOLD' \
  "A3 PASS then later HOLD by same reviewer blocks (latest wins)"

# A4: HOLD scoped to an older SHA does not bind a new head.
F=$(fixture "$(note 11 2026-11-24T10:00:00Z maya.phanes "## HOLD at $OLD_SHA")")
gate_allows "$(gate "$REVIEWED_SHA" "$F")" \
  "A4 HOLD citing an older SHA does not block the new head"

# A5: CONDITIONAL without evidenced condition blocks.
F=$(fixture "$(note 21 2026-11-24T10:00:00Z olivia.phanes '## CONDITIONAL: merge only after E2E evidence')")
gate_refuses "$(gate "$REVIEWED_SHA" "$F")" 'REFUSE verdict_conditional_undischarged 21 olivia' \
  "A5 CONDITIONAL without evidenced condition blocks"

# A6: explicit authorization (emma) naming reviewer, verdict, note id, SHA and
# the discharged condition allows.
F=$(fixture \
  "$(note 21 2026-11-24T10:00:00Z olivia.phanes '## CONDITIONAL: merge only after E2E evidence')" \
  "$(note 22 2026-11-24T11:30:00Z emma.phanes "AUTHORIZATION: clears olivia CONDITIONAL note 21 at $REVIEWED_SHA; discharge merge only after E2E evidence => E2E evidence recorded (pipeline 19510)")")
gate_allows "$(gate "$REVIEWED_SHA" "$F")" \
  "A6 explicit authorization (reviewer+verdict+note+SHA+condition+discharge) allows"

# A7: authorization omitting the verdict token refuses.
F=$(fixture \
  "$(note 21 2026-11-24T10:00:00Z olivia.phanes '## CONDITIONAL')" \
  "$(note 22 2026-11-24T11:30:00Z emma.phanes "AUTHORIZATION: clears olivia note 21 at $REVIEWED_SHA.")")
gate_refuses "$(gate "$REVIEWED_SHA" "$F")" 'REFUSE verdict_conditional_undischarged 21 olivia' \
  "A7 authorization omitting the verdict token refuses"

# A8: authorization omitting the SHA refuses.
F=$(fixture \
  "$(note 21 2026-11-24T10:00:00Z maya.phanes '## HOLD')" \
  "$(note 22 2026-11-24T11:30:00Z emma.phanes 'AUTHORIZATION: clears maya HOLD note 21.')")
gate_refuses "$(gate "$REVIEWED_SHA" "$F")" 'REFUSE verdict 21 maya HOLD' \
  "A8 authorization omitting the reviewed SHA refuses"

# A9: authorization predating the verdict refuses.
F=$(fixture \
  "$(note 22 2026-11-24T09:00:00Z emma.phanes "AUTHORIZATION: clears maya HOLD note 23 at $REVIEWED_SHA")" \
  "$(note 23 2026-11-24T10:00:00Z maya.phanes '## HOLD')")
gate_refuses "$(gate "$REVIEWED_SHA" "$F")" 'REFUSE verdict 23 maya HOLD' \
  "A9 authorization predating the verdict refuses"

# A10: verdict by an author outside the roster fails closed.
F=$(fixture "$(note 31 2026-11-24T10:00:00Z daniel.phanes '## HOLD')")
gate_refuses "$(gate "$REVIEWED_SHA" "$F")" 'REFUSE verdict_unknown_reviewer 31 daniel' \
  "A10 verdict by an unknown reviewer fails closed"

# A11: a note stating two distinct verdicts is ambiguous and fails closed.
F=$(fixture "$(note 32 2026-11-24T10:00:00Z grace.phanes '## HOLD
## PASS on the shell layer.')")
gate_refuses "$(gate "$REVIEWED_SHA" "$F")" 'REFUSE verdict_ambiguous 32' \
  "A11 ambiguous verdict text fails closed"

# A12: no verdict statements (empty notes) proceed — no contradicting verdict.
F=$(fixture "$(note 41 2026-11-24T10:00:00Z grace.phanes 'Looks good to me, thanks.')")
gate_allows "$(gate "$REVIEWED_SHA" "$F")" \
  "A12 notes without verdict statements proceed"

# A13: malformed notes evidence fails closed.
printf 'not json at all' > "$TMPROOT/bad.json"
gate_refuses "$(gate "$REVIEWED_SHA" "$TMPROOT/bad.json")" 'REFUSE verdict_notes_malformed' \
  "A13 malformed notes evidence fails closed"

# A14: note history beyond the 1000-note cap fails closed.
python3 - > "$TMPROOT/cap.json" <<PY
import json
print(json.dumps([{"id": i, "system": False, "created_at": "2026-11-24T10:00:00Z",
                   "author": {"username": "grace.phanes"}, "body": "note %d" % i}
                  for i in range(1001)]))
PY
gate_refuses "$(gate "$REVIEWED_SHA" "$TMPROOT/cap.json")" 'REFUSE verdict_notes_truncated' \
  "A14 note history beyond the 1000-note cap fails closed"

# A15: CHANGES REQUESTED blocks; clearing vocabulary allows.
F=$(fixture "$(note 51 2026-11-24T10:00:00Z grace.phanes 'Verdict: CHANGES REQUESTED')")
gate_refuses "$(gate "$REVIEWED_SHA" "$F")" 'REFUSE verdict 51 grace CHANGES REQUESTED' \
  "A15 CHANGES REQUESTED blocks"
F=$(fixture "$(note 52 2026-11-24T10:00:00Z grace.phanes 'Verdict: APPROVED')")
gate_allows "$(gate "$REVIEWED_SHA" "$F")" "A15b APPROVED clears"
F=$(fixture "$(note 53 2026-11-24T10:00:00Z marcus.phanes '## CLEARED')")
gate_allows "$(gate "$REVIEWED_SHA" "$F")" "A15c CLEARED clears"

# A16: an explicit superseded marker makes the verdict non-binding.
F=$(fixture "$(note 61 2026-11-24T10:00:00Z maya.phanes '## HOLD
Superseded: HOLD')")
gate_allows "$(gate "$REVIEWED_SHA" "$F")" "A16 explicit superseded marker honoured"

# A17: system notes are ignored even when they contain verdict-like text.
python3 - > "$TMPROOT/sys.json" <<PY
import json
print(json.dumps([{"id": 71, "system": True, "created_at": "2026-11-24T10:00:00Z",
                   "author": {"username": "maya.phanes"}, "body": "## HOLD"}]))
PY
gate_allows "$(gate "$REVIEWED_SHA" "$TMPROOT/sys.json")" "A17 system notes ignored"

# A18: a durable HOLD cannot be withdrawn by a superseded marker (W6 implemented).
F=$(fixture "$(note 81 2026-11-24T10:00:00Z maya.phanes '## HOLD
Durable: yes
Superseded: replaced by the PASS recorded after the sanctioned retry.')")
gate_refuses "$(gate "$REVIEWED_SHA" "$F")" 'REFUSE verdict 81 maya HOLD' \
  "A18 durable HOLD ignores superseded marker (W6 implemented)"

# A19: a durable HOLD is still cleared by a later verdict from the same reviewer
# (latest wins), so durable cannot deadlock the MR.
F=$(fixture \
  "$(note 81 2026-11-24T10:00:00Z maya.phanes '## HOLD
Durable: yes')" \
  "$(note 82 2026-11-24T11:00:00Z maya.phanes '## PASS')")
gate_allows "$(gate "$REVIEWED_SHA" "$F")" \
  "A19 durable HOLD cleared by later PASS from same reviewer (no deadlock)"

# ────────────────────────────────────────────────────────────────────
print "\nPart A2 — B1: real !183 house-style verdict notes (verbatim replay)"

# Grace B1: the four real predecessor !183 verdict notes must classify as
# blocking (HOLD / CHANGES REQUESTED), never PROCEED. Replayed verbatim from
# scripts/tests/fixtures/verdict-gate-183-replay.json, each against the SHA it
# cites (SHA scoping), plus the combined history.
REPLAY="$FIXTURES/verdict-gate-183-replay.json"
if [[ ! -f "$REPLAY" ]]; then
  fail "B1 replay fixture missing: $REPLAY"
else
  replay_one() { # id sha label
    local id="$1" sha="$2" label="$3" page
    page="$TMPROOT/replay-$id.json"
    python3 - "$REPLAY" "$id" <<'PY' > "$page"
import json, sys
notes = json.load(open(sys.argv[1]))
want = int(sys.argv[2])
json.dump([n for n in notes if n["id"] == want], sys.stdout)
PY
    gate_blocks "$(gate "$sha" "$page")" "$label"
  }
  replay_one 121228 "$REVIEWED_SHA" "B1 maya 121228 (changes requested) blocks"
  replay_one 121238 '0279d63026cffa048fe682e01204340d40e1d736' "B1 grace 121238 (HOLD) blocks"
  replay_one 121293 '120149a7cf5075c18e131b816dff98debff70df9' "B1 olivia 121293 (offline PASS, approval withheld) blocks"
  replay_one 121344 '120149a7cf5075c18e131b816dff98debff70df9' "B1 maya 121344 (HOLD) blocks"
  gate_blocks "$(gate '120149a7cf5075c18e131b816dff98debff70df9' "$REPLAY")" \
    "B1 combined !183 replay blocks (latest maya HOLD)"
fi

# B1b: markdown heading forms all classify HOLD (case-insensitive, decorated).
for form in '## HOLD:' '## hold' '**HOLD**' '- HOLD:' '> HOLD:' '# hold'; do
  F=$(fixture "$(note 80 2026-11-24T10:00:00Z maya.phanes "$form")")
  gate_refuses "$(gate "$REVIEWED_SHA" "$F")" 'REFUSE verdict 80 maya HOLD' \
    "B1b heading form [$form] classifies HOLD"
done

# ────────────────────────────────────────────────────────────────────
print "\nPart A3 — B2: vocabulary-exact verdict matching"

F=$(fixture "$(note 90 2026-11-24T10:00:00Z grace.phanes 'Verdict: PASS')")
gate_allows "$(gate "$REVIEWED_SHA" "$F")" "B2 clean 'Verdict: PASS' clears"
F=$(fixture "$(note 91 2026-11-24T10:00:00Z grace.phanes 'Verdict: PASSED pending tests')")
gate_refuses "$(gate "$REVIEWED_SHA" "$F")" 'REFUSE verdict_ambiguous 91' \
  "B2 'Verdict: PASSED pending tests' is ambiguous (fail closed)"
F=$(fixture "$(note 92 2026-11-24T10:00:00Z grace.phanes 'Verdict: PASS pending remediation')")
gate_blocks "$(gate "$REVIEWED_SHA" "$F")" \
  "B2 'Verdict: PASS pending remediation' does not clear"
F=$(fixture "$(note 93 2026-11-24T10:00:00Z maya.phanes '## HOLD pending CI')")
gate_refuses "$(gate "$REVIEWED_SHA" "$F")" 'REFUSE verdict 93 maya HOLD' \
  "B2 'HOLD pending ...' still withholds"

# ────────────────────────────────────────────────────────────────────
print "\nPart A4 — AUTH-2: token boundaries and negation"

F=$(fixture "$(note 100 2026-11-24T10:00:00Z grace.phanes 'BYPASSED')")
if [[ "$(gate "$REVIEWED_SHA" "$F")" != *PASS* ]]; then
  pass "AUTH-2 'BYPASSED' is not read as PASS"
else
  fail "AUTH-2 'BYPASSED' read as PASS"
fi
F=$(fixture "$(note 101 2026-11-24T10:00:00Z maya.phanes 'withhold')")
if [[ "$(gate "$REVIEWED_SHA" "$F")" != *HOLD* ]]; then
  pass "AUTH-2 standalone 'withhold' is not read as HOLD"
else
  fail "AUTH-2 standalone 'withhold' read as HOLD"
fi
F=$(fixture "$(note 102 2026-11-24T10:00:00Z maya.phanes 'We must not bypass the HOLD')")
if [[ "$(gate "$REVIEWED_SHA" "$F")" != *PASS* ]]; then
  pass "AUTH-2 'We must not bypass the HOLD' is not read as PASS"
else
  fail "AUTH-2 'We must not bypass the HOLD' read as PASS"
fi
F=$(fixture "$(note 103 2026-11-24T10:00:00Z maya.phanes 'NOT A HOLD — proceed')")
if [[ "$(gate "$REVIEWED_SHA" "$F")" != *HOLD* ]]; then
  pass "AUTH-2 'NOT A HOLD — proceed' is not read as HOLD"
else
  fail "AUTH-2 'NOT A HOLD — proceed' read as HOLD"
fi
F=$(fixture "$(note 104 2026-11-24T10:00:00Z grace.phanes 'no PASS granted')")
if [[ "$(gate "$REVIEWED_SHA" "$F")" != *PASS* ]]; then
  pass "AUTH-2 'no PASS granted' is not read as PASS"
else
  fail "AUTH-2 'no PASS granted' read as PASS"
fi

# ────────────────────────────────────────────────────────────────────
print "\nPart A5 — AUTH-1: authorization author provenance"

HOLD_NOTE="$(note 1 2026-11-24T10:00:00Z maya.phanes '## HOLD')"
AUTH_DANIEL="$(note 2 2026-11-24T11:00:00Z daniel.phanes "AUTHORIZATION: clears maya HOLD note 1 at $REVIEWED_SHA")"
AUTH_ETHAN="$(note 2 2026-11-24T11:00:00Z ethan.phanes "AUTHORIZATION: clears maya HOLD note 1 at $REVIEWED_SHA")"
AUTH_EMMA="$(note 2 2026-11-24T11:00:00Z emma.phanes "AUTHORIZATION: clears maya HOLD note 1 at $REVIEWED_SHA")"
AUTH_SELF="$(note 2 2026-11-24T11:00:00Z maya.phanes "AUTHORIZATION: clears maya HOLD note 1 at $REVIEWED_SHA")"
AUTH_SELF_OLD="$(note 2 2026-11-24T11:00:00Z maya.phanes "AUTHORIZATION: clears maya HOLD note 1 at $OLD_SHA")"

F=$(fixture "$HOLD_NOTE" "$AUTH_DANIEL")
gate_refuses "$(gate "$REVIEWED_SHA" "$F")" 'REFUSE verdict_authorization_untrusted 2 daniel' \
  "AUTH-1 daniel-authored AUTHORIZATION ignored (fail closed naming it)"
F=$(fixture "$HOLD_NOTE" "$AUTH_ETHAN")
gate_refuses "$(gate "$REVIEWED_SHA" "$F")" 'REFUSE verdict_authorization_untrusted 2 ethan' \
  "AUTH-1 ethan-authored AUTHORIZATION ignored (fail closed naming it)"
F=$(fixture "$HOLD_NOTE" "$AUTH_EMMA")
gate_allows "$(gate "$REVIEWED_SHA" "$F")" \
  "AUTH-1 emma-authored AUTHORIZATION accepted"
F=$(fixture "$HOLD_NOTE" "$AUTH_SELF")
gate_allows "$(gate "$REVIEWED_SHA" "$F")" \
  "AUTH-1 reviewer self-lift AUTHORIZATION accepted"
F=$(fixture "$HOLD_NOTE" "$AUTH_SELF_OLD")
gate_refuses "$(gate "$REVIEWED_SHA" "$F")" 'REFUSE verdict 1 maya HOLD' \
  "AUTH-1 self-lift citing an older SHA does not clear the new head"

# ────────────────────────────────────────────────────────────────────
print "\nPart A6 — B3: AUTHORIZATION anchoring and negation"

F=$(fixture "$HOLD_NOTE" "$(note 2 2026-11-24T11:00:00Z emma.phanes "AUTHORIZATION: do NOT clear maya HOLD note 1 at $REVIEWED_SHA")")
gate_refuses "$(gate "$REVIEWED_SHA" "$F")" 'REFUSE verdict 1 maya HOLD' \
  "B3 negated AUTHORIZATION does not clear"
F=$(fixture "$HOLD_NOTE" "$(note 2 2026-11-24T11:00:00Z emma.phanes "The note says AUTHORIZATION: clears maya HOLD note 1 at $REVIEWED_SHA")")
gate_refuses "$(gate "$REVIEWED_SHA" "$F")" 'REFUSE verdict 1 maya HOLD' \
  "B3 mid-line quoted AUTHORIZATION does not clear"
F=$(fixture "$HOLD_NOTE" "$(note 2 2026-11-24T11:00:00Z emma.phanes "AUTHORIZATION: clears maya HOLD note 1 at $REVIEWED_SHA")")
gate_allows "$(gate "$REVIEWED_SHA" "$F")" \
  "B3 line-anchored clean AUTHORIZATION clears"

# ────────────────────────────────────────────────────────────────────
print "\nPart A7 — B4: withdrawal markers are line-anchored"

F=$(fixture "$(note 1 2026-11-24T10:00:00Z maya.phanes '## HOLD
Superseded: rejected — this HOLD still stands')")
gate_refuses "$(gate "$REVIEWED_SHA" "$F")" 'REFUSE verdict 1 maya HOLD' \
  "B4 prose 'Superseded:' mention does not withdraw"
F=$(fixture "$(note 1 2026-11-24T10:00:00Z maya.phanes '## HOLD
Superseded: HOLD')")
gate_allows "$(gate "$REVIEWED_SHA" "$F")" \
  "B4 line-anchored 'Superseded: HOLD' withdraws"
F=$(fixture "$(note 1 2026-11-24T10:00:00Z maya.phanes '## HOLD
[superseded]')")
gate_allows "$(gate "$REVIEWED_SHA" "$F")" \
  "B4 whole-line '[superseded]' marker withdraws"

# ────────────────────────────────────────────────────────────────────
print "\nPart A8 — finding 1: one strict classifier (qualified clears withhold)"

# Same-reviewer HOLD followed by a qualified clear must NOT clear (Marcus 1).
F=$(fixture \
  "$(note 110 2026-11-24T10:00:00Z maya.phanes '## HOLD')" \
  "$(note 111 2026-11-24T11:00:00Z maya.phanes '## PASS pending checks')")
gate_refuses "$(gate "$REVIEWED_SHA" "$F")" 'REFUSE verdict_ambiguous 111' \
  "F1 same-reviewer HOLD then '## PASS pending checks' does not clear"

F=$(fixture \
  "$(note 110 2026-11-24T10:00:00Z maya.phanes '## HOLD')" \
  "$(note 112 2026-11-24T11:00:00Z maya.phanes 'Verdict: PASS: pending checks')")
gate_blocks "$(gate "$REVIEWED_SHA" "$F")" \
  "F1 'Verdict: PASS: pending checks' does not clear the active HOLD"

# Bare-token path routes through the same classifier (the head-vulnerability
# that motivated the finding): a qualified heading PASS alone withholds.
F=$(fixture "$(note 113 2026-11-24T10:00:00Z grace.phanes '## PASS pending checks')")
gate_blocks "$(gate "$REVIEWED_SHA" "$F")" \
  "F1 bare/heading '## PASS pending checks' withholds (not a bare PASS)"

F=$(fixture "$(note 114 2026-11-24T10:00:00Z grace.phanes '## PASS: pending checks')")
gate_blocks "$(gate "$REVIEWED_SHA" "$F")" \
  "F1 '## PASS: pending checks' withholds (colon text never discarded)"

F=$(fixture "$(note 115 2026-11-24T10:00:00Z grace.phanes '## PASS')")
gate_allows "$(gate "$REVIEWED_SHA" "$F")" "F1 bare unqualified '## PASS' still clears"

# An unfamiliar explicit verdict label is rejected, not silently ignored.
F=$(fixture "$(note 116 2026-11-24T10:00:00Z grace.phanes 'Verdict: looks fine to me')")
gate_refuses "$(gate "$REVIEWED_SHA" "$F")" 'REFUSE verdict_ambiguous 116' \
  "F1 unfamiliar explicit verdict label refuses (fail closed)"

# ────────────────────────────────────────────────────────────────────
print "\nPart A9 — finding 2: authorization binds the condition + discharge evidence"

CONDITION='merge only after E2E evidence'
COND_NOTE="$(note 120 2026-11-24T10:00:00Z olivia.phanes "## CONDITIONAL: $CONDITION")"

# Generic authorization that never names the condition cannot discharge it.
F=$(fixture "$COND_NOTE" \
  "$(note 121 2026-11-24T11:00:00Z emma.phanes "AUTHORIZATION: clears olivia CONDITIONAL note 120 at $REVIEWED_SHA")")
gate_refuses "$(gate "$REVIEWED_SHA" "$F")" 'REFUSE verdict_conditional_undischarged 120 olivia' \
  "F2 generic authorization does not clear an unevidenced CONDITIONAL"

# Naming the condition without discharge evidence is not enough.
F=$(fixture "$COND_NOTE" \
  "$(note 122 2026-11-24T11:00:00Z emma.phanes "AUTHORIZATION: clears olivia CONDITIONAL note 120 at $REVIEWED_SHA ; discharge $CONDITION => ...")")
gate_refuses "$(gate "$REVIEWED_SHA" "$F")" 'REFUSE verdict_conditional_undischarged 120 olivia' \
  "F2 condition named without discharge evidence refuses"

# Condition + discharge evidence clears.
F=$(fixture "$COND_NOTE" \
  "$(note 123 2026-11-24T11:00:00Z emma.phanes "AUTHORIZATION: clears olivia CONDITIONAL note 120 at $REVIEWED_SHA; discharge $CONDITION => job 51 passed")")
gate_allows "$(gate "$REVIEWED_SHA" "$F")" \
  "F2 condition named + discharge evidence clears"

# A bare CONDITIONAL (no stated condition) cannot be discharged at all.
F=$(fixture \
  "$(note 124 2026-11-24T10:00:00Z olivia.phanes '## CONDITIONAL')" \
  "$(note 125 2026-11-24T11:00:00Z emma.phanes "AUTHORIZATION: clears olivia CONDITIONAL note 124 at $REVIEWED_SHA with evidence recorded")")
gate_refuses "$(gate "$REVIEWED_SHA" "$F")" 'REFUSE verdict_conditional_undischarged 124 olivia' \
  "F2 bare CONDITIONAL stays blocked (no condition to name)"

# A wrong condition named does not discharge.
F=$(fixture "$COND_NOTE" \
  "$(note 126 2026-11-24T11:00:00Z emma.phanes "AUTHORIZATION: clears olivia CONDITIONAL note 120 at $REVIEWED_SHA; discharge docs merged => job 51 passed")")
gate_refuses "$(gate "$REVIEWED_SHA" "$F")" 'REFUSE verdict_conditional_undischarged 120 olivia' \
  "F2 authorization naming a different condition refuses"

# ────────────────────────────────────────────────────────────────────
print "\nPart A10 — verdict-line SHA scope and live note replay"
F=$(fixture "$(note 130 2026-11-24T10:00:00Z maya.phanes "## HOLD at $REVIEWED_SHA")")
gate_refuses "$(gate "$REVIEWED_SHA" "$F")" 'REFUSE verdict 130 maya HOLD' "F3 exact-head HOLD binds"
F=$(fixture "$(note 131 2026-11-24T10:00:00Z maya.phanes "## HOLD
Reviewed-SHA: $OLD_SHA")")
gate_refuses "$(gate "$REVIEWED_SHA" "$F")" 'REFUSE verdict 131 maya HOLD' "F3 separate field cannot scope HOLD"
F=$(fixture "$(note 132 2026-11-24T10:00:00Z maya.phanes "## HOLD: regression
Introduced by $OLD_SHA in the retry path.")")
gate_refuses "$(gate "$REVIEWED_SHA" "$F")" 'REFUSE verdict 132 maya HOLD' "F3 incidental SHA does not scope HOLD"
gate_refuses "$(gate "$OLD_SHA" "$F")" 'REFUSE verdict 132 maya HOLD' "F3 unscoped HOLD binds every head"
F=$(fixture "$(note 130 2026-11-24T10:00:00Z maya.phanes "## HOLD at $REVIEWED_SHA")" \
  "$(note 134 2026-11-24T11:00:00Z maya.phanes "Verdict: APPROVE at $OLD_SHA")")
gate_refuses "$(gate "$REVIEWED_SHA" "$F")" 'REFUSE verdict 130 maya HOLD' "F3 older clear cannot lift current hold"
F=$(fixture "$(note 130 2026-11-24T10:00:00Z maya.phanes "## HOLD at $REVIEWED_SHA")" \
  "$(note 134 2026-11-24T11:00:00Z maya.phanes "Verdict: APPROVE at $REVIEWED_SHA")")
gate_allows "$(gate "$REVIEWED_SHA" "$F")" "F3 exact-head APPROVE lifts same-reviewer hold"
F=$(fixture "$(note 135 2026-11-24T10:00:00Z maya.phanes "## HOLD at $REVIEWED_SHA
## HOLD at $OLD_SHA")")
gate_refuses "$(gate "$REVIEWED_SHA" "$F")" 'REFUSE verdict_scope_ambiguous 135' "F3 conflicting scopes refuse"
F=$(fixture "$(note 138 2026-11-24T10:00:00Z maya.phanes '## HOLD at 0123456')")
gate_refuses "$(gate "$REVIEWED_SHA" "$F")" 'REFUSE verdict_scope_ambiguous 138' "F3 abbreviated scope refuses"
gate_refuses "$(gate d8c9f2e6a56b67f26753c415f629b9aa15dbf7ab "$FIXTURES/verdict-gate-208-note-124835.json")" \
  'REFUSE verdict_ambiguous 124835' "F1 verbatim !208 note 124835 refuses"

# ────────────────────────────────────────────────────────────────────
print "\nPart A11 — #188: MR-author status prose is not a verdict record"

REPRO188="$FIXTURES/verdict-gate-188-author-status.json"
# The real !1448 note 125232 (MR author daniel) ends with the honest status
# sentence "No approval or merge action taken." — WITHHELD_PHRASE prose that
# used to classify HOLD and refuse as verdict_unknown_reviewer for a non-roster
# author. Body replays what `mr-notes` rendered (that view strips inline code
# spans; they never reach this classification branch).

# A20: author status note + roster PASS proceeds when the MR author is supplied
# (the #188 live repro: 125232 was the only tripping note on !1448).
gate_allows "$(gate_author "$REVIEWED_SHA" daniel.phanes "$REPRO188")" \
  "A20 !1448 author status note (125232) + roster PASS proceeds with --mr-author"

# A21: without the flag the pre-#188 strict classification is preserved — the
# exemption is author-specific, not a global weakening of the withheld branch.
gate_refuses "$(gate "$REVIEWED_SHA" "$REPRO188")" \
  'REFUSE verdict_unknown_reviewer 125232 daniel' \
  "A21 exemption is inert without --mr-author (strict classification preserved)"

# A22: the status note alone yields NO verdict record (it is not a HOLD that
# merely happens to be skipped at the roster check).
python3 - "$REPRO188" <<'PY' > "$TMPROOT/author-only.json"
import json, sys
notes = json.load(open(sys.argv[1]))
json.dump([n for n in notes if n["id"] == 125232], sys.stdout)
PY
gate_allows "$(gate_author "$REVIEWED_SHA" daniel.phanes "$TMPROOT/author-only.json")" \
  "A22 author status note alone produces no verdict record"

# A23: a NON-author outside the roster still fails closed (bare HOLD).
F=$(fixture "$(note 150 2026-11-24T10:00:00Z victor.phanes '## HOLD')")
gate_refuses "$(gate_author "$REVIEWED_SHA" daniel.phanes "$F")" \
  'REFUSE verdict_unknown_reviewer 150 victor' \
  "A23 non-roster non-author bare HOLD still refuses with --mr-author set"

# A24: a NON-author outside the roster still fails closed (scoped verdict).
F=$(fixture "$(note 151 2026-11-24T10:00:00Z victor.phanes "## HOLD at $REVIEWED_SHA")")
gate_refuses "$(gate_author "$REVIEWED_SHA" daniel.phanes "$F")" \
  'REFUSE verdict_unknown_reviewer 151 victor' \
  "A24 non-roster non-author scoped verdict still refuses with --mr-author set"

# A25: the exemption is prose-only — the MR author's own bare HOLD remains a
# verdict statement and still fails closed.
F=$(fixture "$(note 152 2026-11-24T10:00:00Z daniel.phanes '## HOLD')")
gate_refuses "$(gate_author "$REVIEWED_SHA" daniel.phanes "$F")" \
  'REFUSE verdict_unknown_reviewer 152 daniel' \
  "A25 MR author bare HOLD is NOT exempt (prose-only exemption)"

# A26: the MR author's own scoped verdict is not exempt either.
F=$(fixture "$(note 153 2026-11-24T10:00:00Z daniel.phanes "## HOLD at $REVIEWED_SHA")")
gate_refuses "$(gate_author "$REVIEWED_SHA" daniel.phanes "$F")" \
  'REFUSE verdict_unknown_reviewer 153 daniel' \
  "A26 MR author scoped verdict is NOT exempt (prose-only exemption)"

# A27: the author's status prose never masks a roster reviewer's HOLD.
F=$(fixture \
  "$(note 154 2026-11-24T10:00:00Z daniel.phanes 'Status: CI green. No approval or merge action taken.')" \
  "$(note 155 2026-11-24T11:00:00Z maya.phanes '## HOLD')")
gate_refuses "$(gate_author "$REVIEWED_SHA" daniel.phanes "$F")" \
  'REFUSE verdict 155 maya HOLD' \
  "A27 author status prose does not mask a roster HOLD"

# A28: a roster reviewer's clear with an ambiguous (abbreviated) scope still
# refuses with the scope diagnostic — unchanged by the #188 exemption.
F=$(fixture "$(note 156 2026-11-24T10:00:00Z grace.phanes '## PASS at 0123456')")
gate_refuses "$(gate_author "$REVIEWED_SHA" daniel.phanes "$F")" \
  'REFUSE verdict_scope_ambiguous 156' \
  "A28 roster PASS with an abbreviated scope still refuses with scope"

# A29: the `Verdict:`-label path shares the withheld-prose exemption ONLY for
# the MR author; the same note from a non-author stays fail-closed.
F=$(fixture "$(note 157 2026-11-24T10:00:00Z daniel.phanes 'Verdict: no approval given')")
gate_allows "$(gate_author "$REVIEWED_SHA" daniel.phanes "$F")" \
  "A29 MR author 'Verdict: no approval given' is withheld-prose status (exempt)"
F=$(fixture "$(note 158 2026-11-24T10:00:00Z victor.phanes 'Verdict: no approval given')")
gate_refuses "$(gate_author "$REVIEWED_SHA" daniel.phanes "$F")" \
  'REFUSE verdict_unknown_reviewer 158 victor' \
  "A29b non-author 'Verdict: no approval given' still refuses"

# ────────────────────────────────────────────────────────────────────
print "\nPart A12 — #191: frontend reviewer roster (felix) + exact Orion !302 lines"

# #191: felix (frontend reviewer) was missing from the hard-coded roster, so his
# exact-head PASS on oelite/uranus/orion !302 refused as verdict_unknown_reviewer.
# The roster is now {grace, maya, olivia, marcus, emma, felix}; every other
# author still fails closed.
ORION302_SHA='54437a224515ae877b29817c387c815b805dc08b'

# A30: every roster member's clean scoped clear parses (felix included).
for member in grace maya olivia marcus emma felix; do
  F=$(fixture "$(note 300 2026-11-24T10:00:00Z "$member.phanes" "Verdict: APPROVED at $REVIEWED_SHA")")
  gate_allows "$(gate "$REVIEWED_SHA" "$F")" \
    "A30 $member scoped APPROVED clears (roster member)"
done

# A31: a roster member's bare HOLD is a real withholding verdict (not unknown).
F=$(fixture "$(note 301 2026-11-24T10:00:00Z felix.phanes '## HOLD')")
gate_refuses "$(gate "$REVIEWED_SHA" "$F")" 'REFUSE verdict 301 felix HOLD' \
  "A31 felix bare HOLD withholds as a roster verdict"

# A32: fail-closed preserved — an author outside the roster still refuses.
F=$(fixture "$(note 302 2026-11-24T10:00:00Z victor.phanes "Verdict: APPROVED at $REVIEWED_SHA")")
gate_refuses "$(gate "$REVIEWED_SHA" "$F")" 'REFUSE verdict_unknown_reviewer 302 victor' \
  "A32 non-roster author still fails closed (victor)"

# A33: EXACT Orion !302 note 128153 verdict line (felix, clean scoped clear)
# now PROCEEDS instead of refusing as verdict_unknown_reviewer.
F=$(fixture "$(note 128153 2026-11-25T14:56:03Z felix.phanes "Verdict: APPROVED at $ORION302_SHA")")
gate_allows "$(gate_author "$ORION302_SHA" sophia.phanes "$F")" \
  "A33 exact Orion !302 felix note 128153 line clears (#191 roster fix)"

# A34: EXACT Orion !302 note 128586, replayed verbatim. It is no longer an
# unknown-reviewer refusal; the residual refusal is the anchored verdict grammar
# (trailing parenthetical after the scope clause, §1.9.2), which stays
# fail-closed by design. The reviewer must re-post the bare verdict line.
A34BODY=$'## PASS at exact head '"$ORION302_SHA"$' (pipeline 19721 success)\n\nShort re-confirmation of note 128153 after this session\'s full review pass; verdict unchanged, approval unchanged.\n\nFrontend lane: PASS at '"$ORION302_SHA"$'. Merge remains governed by the standing gates.'
F=$(fixture "$(note 128586 2026-11-25T17:34:52Z felix.phanes "$A34BODY")")
gate_refuses "$(gate_author "$ORION302_SHA" sophia.phanes "$F")" \
  'REFUSE verdict_scope_ambiguous 128586' \
  "A34 exact !302 note 128586 refuses on grammar only (no unknown-reviewer)"

# A35: the remediated shape of the same note (bare scoped clear) proceeds —
# the end state Orion !302 needs from the frontend reviewer.
F=$(fixture "$(note 128586 2026-11-25T17:34:52Z felix.phanes "## PASS at exact head $ORION302_SHA")")
gate_allows "$(gate_author "$ORION302_SHA" sophia.phanes "$F")" \
  "A35 felix bare scoped PASS proceeds at the Orion !302 head"

print "\nPart B — command integration (cmd_mr_merge, stubbed transport, no network)"

MERGE_CALL_LOG="$TMPROOT/calls.log"
MERGE_IDENTITY_LOG="$TMPROOT/identity.log"
MERGE_PAYLOAD_LOG="$TMPROOT/payload.log"
server_sha="$REVIEWED_SHA"
pipeline_status=success
pipeline_sha="$server_sha"
notes_fixture="$TMPROOT/none.json"
notes_page2=""
notes_full=0
notes_http=200
notes_page=0

api_get() {
  # #172 identity binding: the merge path probes GET /user under the caller's
  # PAT and fails closed without a usable username. The probe is recorded in
  # its own log, separate from the MR transport sequence, so the pre-existing
  # call-order assertions (B1/B2b) stay intact. The stub always authenticates
  # as emma.phanes — the agent every emma merge-path case here simulates;
  # non-emma callers (B5) refuse at the emma-only gate before any request.
  if [[ "$1" == "/user" ]]; then
    print -r -- "GET:/user" >> "$MERGE_IDENTITY_LOG"
    _API_STATUS=200
    _API_RESPONSE='{"username":"emma.phanes","id":7}'
    return 0
  fi
  print -r -- "GET:$1" >> "$MERGE_CALL_LOG"
  case "$1" in
    */approvals)
      _API_STATUS=200
      _API_RESPONSE='{"approvals_required": 0, "approved_by": [{"user": {"username": "grace.phanes"}, "approved_at": "2026-11-24T12:00:00Z"}]}'
      return 0 ;;
    */notes*)
      notes_page=$((notes_page + 1))
      _API_STATUS="$notes_http"
      if [[ "$notes_full" -eq 1 ]]; then
        python3 - > "$TMPROOT/fullpage.json" <<'PY'
import json
print(json.dumps([{"id": i, "system": False, "created_at": "2026-11-24T10:00:00Z",
                   "author": {"username": "grace.phanes"}, "body": "note %d" % i}
                  for i in range(100)]))
PY
        _API_RESPONSE="$(<"$TMPROOT/fullpage.json")"
      elif [[ -n "$notes_page2" && "$notes_page" -eq 2 ]]; then
        _API_RESPONSE="$(<"$notes_page2")"
      else
        _API_RESPONSE="$(<"$notes_fixture")"
      fi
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
: > "$MERGE_CALL_LOG"; : > "$MERGE_IDENTITY_LOG"; : > "$MERGE_PAYLOAD_LOG"

merge_run() {
  : > "$MERGE_CALL_LOG"
  : > "$MERGE_IDENTITY_LOG"
  notes_page=0
  RC=0
  OUT=$(cmd_mr_merge oelite/test/project 999 "$@" 2>&1) || RC=$?
}

# B1: HOLD with --verdict-gate refuses BEFORE the merge PUT.
notes_fixture=$(fixture "$(note 11 2026-11-24T10:00:00Z maya.phanes '## HOLD')")
notes_page2=""; notes_full=0
merge_run emma --sha "$REVIEWED_SHA" --verdict-gate
if [[ $RC -ne 0 && "$OUT" == *'active HOLD verdict from maya (note 11)'* && "$OUT" == *'No merge sent.'* ]] &&
   [[ "$(awk '{printf "%s%s", (NR>1?" ":""), $0} END{print ""}' "$MERGE_CALL_LOG")" == "GET:/projects/oelite%2Ftest%2Fproject/merge_requests/999 GET:/projects/oelite%2Ftest%2Fproject/merge_requests/999/approvals GET:/projects/oelite%2Ftest%2Fproject/merge_requests/999/notes?per_page=100&page=1&sort=asc&order_by=created_at" ]]; then
  pass "B1 HOLD blocks before the merge PUT (transport sequence exact, no PUT)"
else
  fail "B1 got rc=$RC calls=$(cat "$MERGE_CALL_LOG") out=$OUT"
fi

# B2: omitting --verdict-gate cannot bypass evaluation on the governed path.
# Active HOLD, CONDITIONAL and BLOCKED all refuse before PUT; only a clear
# verdict slate proceeds, with the same notes GET sequence either way.
notes_fixture=$(fixture "$(note 90 2026-11-24T10:00:00Z maya.phanes '## HOLD')")
notes_page2=""; notes_full=0
merge_run emma --sha "$REVIEWED_SHA"
if [[ $RC -ne 0 && "$OUT" == *'active HOLD verdict from maya (note 90)'* ]] && ! grep -q 'PUT:' "$MERGE_CALL_LOG"; then
  pass "B2 unflagged HOLD refuses before merge PUT"
else
  fail "B2 unflagged HOLD got rc=$RC out=$OUT"
fi

notes_fixture=$(fixture "$(note 91 2026-11-24T10:00:00Z olivia.phanes '## CONDITIONAL: security evidence reviewed')")
merge_run emma --sha "$REVIEWED_SHA"
if [[ $RC -ne 0 && "$OUT" == *'active CONDITIONAL verdict'* ]] && ! grep -q 'PUT:' "$MERGE_CALL_LOG"; then
  pass "B2 unflagged CONDITIONAL refuses before merge PUT"
else
  fail "B2 unflagged CONDITIONAL got rc=$RC out=$OUT"
fi

notes_fixture=$(fixture "$(note 92 2026-11-24T10:00:00Z marcus.phanes '## BLOCKED')")
merge_run emma --sha "$REVIEWED_SHA"
if [[ $RC -ne 0 && "$OUT" == *'active BLOCKED verdict from marcus (note 92)'* ]] && ! grep -q 'PUT:' "$MERGE_CALL_LOG"; then
  pass "B2 unflagged BLOCKED refuses before merge PUT"
else
  fail "B2 unflagged BLOCKED got rc=$RC out=$OUT"
fi

notes_fixture="$TMPROOT/none.json"
merge_run emma --sha "$REVIEWED_SHA"
if [[ $RC -eq 0 && "$OUT" == *'[OK] MR !999 merged by emma'* ]] && grep -q 'PUT:' "$MERGE_CALL_LOG" && grep -q 'notes?per_page=100&page=1' "$MERGE_CALL_LOG"; then
  pass "B2 unflagged clear verdict slate is evaluated and proceeds"
else
  fail "B2 unflagged clear slate got rc=$RC out=$OUT"
fi

# B2b (Marcus !211 125836 regression): a withholding verdict scoped to the
# EXACT reviewed head must block a merge whose invocation OMITS --verdict-gate.
# The evaluation must have actually run (exact transport sequence ends at the
# notes GET) and the merge PUT must NEVER be sent.
notes_fixture=$(fixture "$(note 93 2026-11-24T10:00:00Z marcus.phanes "## HOLD at $REVIEWED_SHA")")
notes_page2=""; notes_full=0
merge_run emma --sha "$REVIEWED_SHA"
merge_calls="$(awk '{printf "%s%s", (NR>1?" ":""), $0} END{print ""}' "$MERGE_CALL_LOG")"
if [[ $RC -ne 0 && "$OUT" == *'active HOLD verdict from marcus (note 93)'* && "$OUT" == *'No merge sent.'* ]] &&
   [[ "$merge_calls" == "GET:/projects/oelite%2Ftest%2Fproject/merge_requests/999 GET:/projects/oelite%2Ftest%2Fproject/merge_requests/999/approvals GET:/projects/oelite%2Ftest%2Fproject/merge_requests/999/notes?per_page=100&page=1&sort=asc&order_by=created_at" ]] &&
   [[ "$merge_calls" != *'PUT:'* ]]; then
  pass "B2b unflagged exact-head HOLD: evaluation ran, no merge PUT reachable"
else
  fail "B2b got rc=$RC calls=$merge_calls out=$OUT"
fi

# B2c: the SAME omission is NOT a blanket refusal — a withholding verdict
# scoped to a DIFFERENT head does not bind the reviewed head, so the unflagged
# invocation evaluates the notes and proceeds to the merge PUT. This proves the
# block is bound to the exact head, not merely to flag omission.
notes_fixture=$(fixture "$(note 94 2026-11-24T10:00:00Z marcus.phanes "## HOLD at $OLD_SHA")")
notes_page2=""; notes_full=0
merge_run emma --sha "$REVIEWED_SHA"
if [[ $RC -eq 0 && "$OUT" == *'[OK] MR !999 merged by emma'* ]] &&
   grep -q 'notes?per_page=100&page=1' "$MERGE_CALL_LOG" &&
   grep -q 'PUT:/projects/oelite%2Ftest%2Fproject/merge_requests/999/merge' "$MERGE_CALL_LOG"; then
  pass "B2c unflagged older-head HOLD does not bind: evaluation ran, merge proceeds"
else
  fail "B2c got rc=$RC out=$OUT calls=$(cat "$MERGE_CALL_LOG")"
fi

# B3: HOLD then explicit authorization (emma) proceeds through the full command.
notes_fixture=$(fixture \
  "$(note 11 2026-11-24T10:00:00Z maya.phanes '## HOLD')" \
  "$(note 12 2026-11-24T11:00:00Z emma.phanes "AUTHORIZATION: clears maya HOLD note 11 at $REVIEWED_SHA")")
notes_page2=""; notes_full=0
merge_run emma --sha "$REVIEWED_SHA" --verdict-gate
[[ $RC -eq 0 && "$OUT" == *'[OK] MR !999 merged by emma'* ]] \
  && pass "B3 explicit authorization proceeds end-to-end" \
  || fail "B3 got rc=$RC out=$OUT"

# B4: notes endpoint failure fails closed before any PUT.
notes_fixture="$TMPROOT/none.json"; notes_page2=""; notes_full=0
notes_http=500
merge_run emma --sha "$REVIEWED_SHA" --verdict-gate
notes_http=200
if [[ $RC -ne 0 && "$OUT" == *'verdict notes could not be fetched (HTTP 500)'* ]] && ! grep -q "PUT:" "$MERGE_CALL_LOG"; then
  pass "B4 unavailable notes evidence fails closed before the merge PUT"
else
  fail "B4 got rc=$RC out=$OUT"
fi

# B5: non-emma identity refused before any request (unchanged by the gate).
# #172 reworded the emma-only refusal; the semantic assertion (refusal text +
# zero MR requests) is unchanged.
merge_run grace --sha "$REVIEWED_SHA" --verdict-gate
if [[ $RC -ne 0 && "$OUT" == *"'grace' cannot merge"* ]] && [[ ! -s "$MERGE_CALL_LOG" ]]; then
  pass "B5 non-emma identity refused before any API request"
else
  fail "B5 got rc=$RC out=$OUT"
fi

# B6: failed pipeline still requires the explicit override flag (unchanged).
notes_fixture="$TMPROOT/none.json"; notes_page2=""; notes_full=0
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
notes_page2=""; notes_full=0
merge_run emma --sha "$REVIEWED_SHA" --verdict-gate
if ! print -r -- "$OUT" | grep -qE 'glpat-|PRIVATE-TOKEN|stub-token'; then
  pass "B7 verdict refusal does not disclose PAT material"
else
  fail "B7 verdict refusal disclosed credential material: $OUT"
fi

# B8: pagination — a full first page is followed by a second page (AUTH-3).
notes_fixture="$TMPROOT/none.json"
python3 - > "$TMPROOT/page1.json" <<'PY'
import json
print(json.dumps([{"id": i, "system": False, "created_at": "2026-11-24T10:00:00Z",
                   "author": {"username": "grace.phanes"}, "body": "note %d" % i}
                  for i in range(100)]))
PY
notes_fixture="$TMPROOT/page1.json"
notes_page2=$(fixture "$(note 200 2026-11-24T11:00:00Z maya.phanes '## HOLD')")
notes_full=0
merge_run emma --sha "$REVIEWED_SHA" --verdict-gate
if [[ $RC -ne 0 && "$OUT" == *'active HOLD verdict from maya (note 200)'* ]] &&
   [[ "$(grep -c 'notes?per_page=100&page=' "$MERGE_CALL_LOG")" -eq 2 ]]; then
  pass "B8 pagination follows a full first page to a second page"
else
  fail "B8 got rc=$RC pages=$(grep -c 'notes?per_page=100&page=' "$MERGE_CALL_LOG") out=$OUT"
fi

# B9: pagination cap — 10 full pages fail closed with a remedy message.
notes_fixture="$TMPROOT/none.json"; notes_page2=""
notes_full=1
merge_run emma --sha "$REVIEWED_SHA" --verdict-gate
notes_full=0
if [[ $RC -ne 0 && "$OUT" == *'exceeds the 1000-note safety cap'* && "$OUT" == *'explicit authorization note'* ]] && ! grep -q "PUT:" "$MERGE_CALL_LOG"; then
  pass "B9 pagination cap fails closed with a remedy message (no PUT)"
else
  fail "B9 got rc=$RC out=$OUT"
fi

print "\nPart B2 — post-126119 regression pins (classifier + probe diagnostic)"

# B10: the published title-style clearing shape (note 125813) must parse as
# exactly ONE clean scoped verdict. Its title line embeds a `verdict:` label
# with an unrecognised tail ("exact-head scope"); that tail is prose ABOUT a
# verdict and is ignored after Grace !211 126119 — it used to record a
# verdict_ambiguous and make the note multi-distinct and un-clearable.
B10BODY=$'## Architecture verdict: exact-head scope\n\nVerdict: APPROVE at exact head '"$REVIEWED_SHA"
F=$(fixture "$(note 100 2026-11-24T10:00:00Z marcus.phanes "$B10BODY")")
gate_allows "$(gate "$REVIEWED_SHA" "$F")" \
  "B10 title-style clearing note parses as exactly one clean scoped verdict"

# B15: the SECOND published clearing shape (note 125843: em-dash embedded
# label in the title, APPROVED verdict line) must also parse as exactly ONE
# clean scoped verdict. Completes pin (1) of Grace 126119: BOTH published
# house-style clearing notes proceed.
B15BODY=$'## Backend review verdict — exact-head scope\n\nVerdict: APPROVED at exact head '"$REVIEWED_SHA"
F=$(fixture "$(note 104 2026-11-24T10:00:00Z grace.phanes "$B15BODY")")
gate_allows "$(gate "$REVIEWED_SHA" "$F")" \
  "B15 em-dash title-style clearing note (125843 shape) parses as one clean scoped verdict"

# B11: an embedded label whose tail DOES begin with a recognised token stays a
# real (quoted, never-clearing) withholding statement with its scoped token.
F=$(fixture "$(note 101 2026-11-24T10:00:00Z maya.phanes "Reviewing the verdict: HOLD at $REVIEWED_SHA")")
gate_refuses "$(gate "$REVIEWED_SHA" "$F")" 'REFUSE verdict 101 maya HOLD' \
  "B11 embedded withholding label still refuses with the scoped token"

# B12: two recognised-token statements in one note remain multi-distinct
# (one verdict per note); the ambiguity guard is unchanged by the B10 fix.
B12BODY=$'## PASS at '"$REVIEWED_SHA"$'\n\nEmbedded verdict: HOLD at '"$REVIEWED_SHA"
F=$(fixture "$(note 102 2026-11-24T10:00:00Z grace.phanes "$B12BODY")")
gate_refuses "$(gate "$REVIEWED_SHA" "$F")" 'REFUSE verdict_ambiguous 102' \
  "B12 multi-distinct still refuses when both tails are recognised tokens"

# B13: the durable conditional shape rejects as conditional-undischarged
# (not as multi-distinct) — the Durable marker is not verdict evidence.
B13BODY=$'Durable: yes\n\nVerdict: CONDITIONAL at '"$REVIEWED_SHA"$': merge only after E2E evidence'
F=$(fixture "$(note 103 2026-11-24T10:00:00Z olivia.phanes "$B13BODY")")
gate_refuses "$(gate "$REVIEWED_SHA" "$F")" 'REFUSE verdict_conditional_undischarged 103 olivia' \
  "B13 durable conditional shape rejects as conditional-undischarged"

# B14: a 200 response carrying a malformed notes body must fail closed with the
# ACCURATE malformed-evidence diagnostic after a single page (no bad-math
# noise, no ten-page crawl, no misleading 1000-note-cap message, no PUT).
print -r -- 'NOT_JSON_AT_ALL' > "$TMPROOT/malformed-page.json"
notes_fixture="$TMPROOT/malformed-page.json"; notes_page2=""; notes_full=0; notes_http=200
merge_run emma --sha "$REVIEWED_SHA" --verdict-gate
notes_fixture="$TMPROOT/none.json"
if [[ $RC -ne 0 && "$OUT" == *'verdict notes page probe returned malformed evidence'* && "$OUT" == *'verdict_notes_malformed'* ]] &&
   [[ "$(grep -c 'notes?per_page=100&page=' "$MERGE_CALL_LOG")" -eq 1 ]] && ! grep -q 'PUT:' "$MERGE_CALL_LOG"; then
  pass "B14 200 + malformed notes body fails closed with the accurate diagnostic (one page, no PUT)"
else
  fail "B14 got rc=$RC pages=$(grep -c 'notes?per_page=100&page=' "$MERGE_CALL_LOG") out=$OUT"
fi

# ────────────────────────────────────────────────────────────────────
print "\nPart B3 — #188: author-exemption wiring (cmd_mr_merge, stubbed transport)"

# The stubbed MR JSON (see api_get above) reports the MR author as
# daniel.phanes, so these cases exercise the real merge-path wiring: author
# extraction from the fetched MR JSON and --mr-author hand-off to the
# classifier.

# B16: the live !1448 shape — the MR author's status note (withheld-phrase
# prose) plus a roster PASS — proceeds through the full command and the merge
# PUT is sent.
notes_fixture=$(fixture \
  "$(note 125232 2026-11-25T00:38:55Z daniel.phanes "Verification at exact head $REVIEWED_SHA: pipeline success. No approval or merge action taken.")" \
  "$(note 125299 2026-11-25T00:44:00Z grace.phanes '## PASS')")
notes_page2=""; notes_full=0
merge_run emma --sha "$REVIEWED_SHA"
if [[ $RC -eq 0 && "$OUT" == *'[OK] MR !999 merged by emma'* ]] &&
   grep -q 'PUT:/projects/oelite%2Ftest%2Fproject/merge_requests/999/merge' "$MERGE_CALL_LOG"; then
  pass "B16 MR-author status note + roster PASS proceeds end-to-end (PUT sent)"
else
  fail "B16 got rc=$RC out=$OUT calls=$(cat "$MERGE_CALL_LOG")"
fi

# B17: a non-author outside the roster still refuses before the PUT.
notes_fixture=$(fixture "$(note 160 2026-11-25T01:00:00Z victor.phanes '## HOLD')")
notes_page2=""; notes_full=0
merge_run emma --sha "$REVIEWED_SHA"
if [[ $RC -ne 0 && "$OUT" == *'outside the reviewer roster (note 160, author victor)'* ]] && ! grep -q 'PUT:' "$MERGE_CALL_LOG"; then
  pass "B17 non-roster non-author HOLD still refuses before the merge PUT"
else
  fail "B17 got rc=$RC out=$OUT"
fi

# B18: the MR author's own BARE verdict is not exempt end-to-end (prose-only).
notes_fixture=$(fixture "$(note 161 2026-11-25T01:00:00Z daniel.phanes '## HOLD')")
notes_page2=""; notes_full=0
merge_run emma --sha "$REVIEWED_SHA"
if [[ $RC -ne 0 && "$OUT" == *'outside the reviewer roster (note 161, author daniel)'* ]] && ! grep -q 'PUT:' "$MERGE_CALL_LOG"; then
  pass "B18 MR author bare HOLD still refuses end-to-end (prose-only exemption)"
else
  fail "B18 got rc=$RC out=$OUT"
fi

# B19/B20 (#192): a verdict line prefixed by a leading Unicode format/invisible
# codepoint classifies identically to the clean line — a withholding token still
# withholds, a clearing token still clears. Covers U+200B/200C/200D/2060/FEFF.
for cp in 200b 200c 200d 2060 feff; do
  invis=$(python3 -c 'import sys; sys.stdout.write(chr(int(sys.argv[1],16)))' "$cp")
  # Withholding: <invis>HOLD must still refuse as HOLD for a roster reviewer.
  F=$(fixture "$(note 200 2026-11-25T02:00:00Z grace.phanes "${invis}HOLD")")
  gate_refuses "$(gate "$REVIEWED_SHA" "$F")" 'REFUSE verdict 200 grace HOLD' \
    "B19 U+$cp leading codepoint does not defeat a HOLD"
  # Clearing: <invis>PASS at exact head <sha> must still clear.
  F=$(fixture "$(note 201 2026-11-25T02:00:00Z grace.phanes "${invis}PASS at exact head $REVIEWED_SHA")")
  gate_allows "$(gate "$REVIEWED_SHA" "$F")" \
    "B20 U+$cp leading codepoint does not defeat a scoped PASS"
done

print ""
print "Results: $PASS passed, $FAIL failed"
if [[ $FAIL -ne 0 ]]; then
  exit 1
fi
exit 0