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
# Captured before the wrapper is sourced: the wrapper reassigns SCRIPT_DIR to its
# own directory, so REPO_ROOT must be derived here.
REPO_ROOT="${SCRIPT_DIR}/../.."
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
# #190c stubs: the reviewer-coverage gate reads the MR diff. Defaults describe
# a NON-security path with two distinct non-author approvals (grace + felix, no
# maya) — proving the security-reviewer rule does not fire without cause.
approvals_fixture=""
changes_fixture=""
changes_http=200
mr_author_fixture=""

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
      if [[ -n "$approvals_fixture" ]]; then
        _API_RESPONSE="$approvals_fixture"
      else
        _API_RESPONSE='{"approvals_required": 0, "approved_by": [{"user": {"username": "grace.phanes"}, "approved_at": "2026-11-24T12:00:00Z"}, {"user": {"username": "felix.phanes"}, "approved_at": "2026-11-24T12:00:00Z"}]}'
      fi
      return 0 ;;
    */changes)
      _API_STATUS="${changes_http:-200}"
      if [[ -n "${changes_fixture:-}" ]]; then
        _API_RESPONSE="$changes_fixture"
      else
        _API_RESPONSE='{"changes":[{"old_path":"scripts/tooling.sh","new_path":"scripts/tooling.sh"}]}'
      fi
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
      _API_RESPONSE="{\"sha\": \"$server_sha\", \"head_pipeline\": {\"status\": \"$pipeline_status\", \"sha\": \"$pipeline_sha\", \"created_at\": \"2026-11-24T12:00:00Z\"}, \"author\": {\"username\": \"${mr_author_fixture:-daniel.phanes}\"}, \"diff_refs\": {\"head_sha\": \"$server_sha\"}}"
      return 0 ;;
  esac
}
MERGE_NOTE_LOG="$TMPROOT/merge-note.log"
api_put() { print -r -- "PUT:$1" >> "$MERGE_CALL_LOG"; print -r -- "$3" > "$MERGE_PAYLOAD_LOG"; _API_STATUS=200; _API_RESPONSE="{\"state\": \"merged\", \"sha\": \"$REVIEWED_SHA\", \"diff_refs\": {\"head_sha\": \"$REVIEWED_SHA\"}}"; return 0; }
# #196 Condition B: cmd_mr_merge appends the SELF_VERDICT disclosure as an MR
# note after a successful merge. The offline harness records that POST here.
api_post() { print -r -- "POST:$1" >> "$MERGE_CALL_LOG"; print -r -- "${3:-}" >> "$MERGE_NOTE_LOG"; _API_STATUS="${merge_note_http:-201}"; _API_RESPONSE='{"id": 424242}'; return 0; }
api_call() { print -r -- "unexpected:$1" >> "$MERGE_CALL_LOG"; return 99; }
get_pat() { print -r -- 'stub-token'; }
get_gitlab_project_path() { print -r -- oelite/test/project; }

print -r -- '[]' > "$TMPROOT/none.json"
: > "$MERGE_CALL_LOG"; : > "$MERGE_IDENTITY_LOG"; : > "$MERGE_PAYLOAD_LOG"

merge_run() {
  : > "$MERGE_CALL_LOG"
  : > "$MERGE_IDENTITY_LOG"
  : > "$MERGE_NOTE_LOG"
  notes_page=0
  RC=0
  OUT=$(cmd_mr_merge oelite/test/project 999 "$@" 2>&1) || RC=$?
}

# B1: HOLD with --verdict-gate refuses BEFORE the merge PUT.
notes_fixture=$(fixture "$(note 11 2026-11-24T10:00:00Z maya.phanes '## HOLD')")
notes_page2=""; notes_full=0
merge_run emma --sha "$REVIEWED_SHA" --verdict-gate
if [[ $RC -ne 0 && "$OUT" == *'active HOLD verdict from maya (note 11)'* && "$OUT" == *'No merge sent.'* ]] &&
   [[ "$(awk '{printf "%s%s", (NR>1?" ":""), $0} END{print ""}' "$MERGE_CALL_LOG")" == "GET:/projects/oelite%2Ftest%2Fproject/merge_requests/999 GET:/projects/oelite%2Ftest%2Fproject/merge_requests/999/approvals GET:/projects/oelite%2Ftest%2Fproject/merge_requests/999/changes GET:/projects/oelite%2Ftest%2Fproject/merge_requests/999/notes?per_page=100&page=1&sort=asc&order_by=created_at" ]]; then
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
   [[ "$merge_calls" == "GET:/projects/oelite%2Ftest%2Fproject/merge_requests/999 GET:/projects/oelite%2Ftest%2Fproject/merge_requests/999/approvals GET:/projects/oelite%2Ftest%2Fproject/merge_requests/999/changes GET:/projects/oelite%2Ftest%2Fproject/merge_requests/999/notes?per_page=100&page=1&sort=asc&order_by=created_at" ]] &&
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

# ────────────────────────────────────────────────────────────────────
# Part B4 — #190/#196: verdict-anchoring, self-author, reviewer coverage
# ────────────────────────────────────────────────────────────────────
print "\nPart B4 — #190/#196: verdict anchoring, self-author, coverage pins"

# B21 (#190a, !243 note 130017 EXACT shape): a `Verdict: PASS at <sha>` line
# followed by a trailing "Approved at the head SHA." prose sentence — the
# trailing clearing restatement must NOT record a second (ambiguous) verdict.
F=$(fixture "$(note 130017 2026-11-25T21:28:00Z grace.phanes "Verdict: PASS at $REVIEWED_SHA

Reviewed the regex tightening. Root cause verified.

No fail-open introduced:
- Legitimate keys still pass.

Tests: 43/43 pass. Branch hygiene: single commit.

Approved at the head SHA. No merge, no close.")")
gate_allows "$(gate_author "$REVIEWED_SHA" ethan.phanes "$F")" \
  "B21 #190a PASS verdict + trailing 'Approved at the head SHA.' prose proceeds"

# B22 (#190a): an embedded CLEARING restatement after an explicit clean clear
# (`Verdict: PASS ...` then a later `Verdict: PASS was recorded ...` line) is
# prose restatement, never a second verdict. Embedded WITHHOLDING tokens (B11)
# still refuse.
F=$(fixture "$(note 130075 2026-11-25T21:43:47Z maya.phanes "Verdict: PASS at $REVIEWED_SHA

1. Regression closed.

Verdict: PASS was recorded earlier in this thread.")")
gate_allows "$(gate_author "$REVIEWED_SHA" ethan.phanes "$F")" \
  "B22 #190a embedded clearing restatement after a clean clear is prose"

# B23 (#190a guard): a WITHHOLDING token on its own line after a clean clear is
# NEVER suppressed — the note is still multi-distinct and fails closed.
F=$(fixture "$(note 220 2026-11-25T21:50:00Z grace.phanes "Verdict: PASS at $REVIEWED_SHA

## HOLD pending the runner post-mortem.")")
gate_refuses "$(gate "$REVIEWED_SHA" "$F")" 'REFUSE verdict_ambiguous 220' \
  "B23 #190a trailing HOLD after PASS still fails closed (multi-distinct)"

# B24 (#190b, apex !648 note 129980 shape): after an explicit verdict, a
# withheld-phrase prose line scoped to a pipeline-pending qualifier is CI
# commentary, not a second HOLD.
F=$(fixture "$(note 129980 2026-11-25T21:20:41Z maya.phanes "Verdict: PASS at $REVIEWED_SHA

Mechanical strict PASS. Security disposition only: head pipeline 19879 remains failed at this SHA (runner_system_failure on build jobs), so no approval is cast at this head and this note is not a merge-readiness signal.")")
gate_allows "$(gate_author "$REVIEWED_SHA" ethan.phanes "$F")" \
  "B24 #190b pipeline-scoped withhold prose after a verdict is CI commentary"

# B25 (#190b guard): the same withheld phrase WITHOUT a pipeline-pending scope
# still fails closed after an explicit verdict.
F=$(fixture "$(note 221 2026-11-25T21:51:00Z maya.phanes "Verdict: PASS at $REVIEWED_SHA

Approval withheld until the security addendum lands.")")
gate_blocks "$(gate "$REVIEWED_SHA" "$F")" \
  "B25 #190b unscoped withhold prose after a verdict still fails closed"

# B26 (#190b guard): a note that LEADS with the withheld phrase still
# withholds exactly as before — the scoping fix only applies after an
# explicit verdict statement.
F=$(fixture "$(note 222 2026-11-25T21:52:00Z grace.phanes "Approval withheld on CI: pipeline pending.")")
gate_refuses "$(gate "$REVIEWED_SHA" "$F")" 'REFUSE verdict 222 grace HOLD' \
  "B26 #190b lead withhold phrase unchanged"

# B27 (#196): a roster-member MR author's own verdict statement is excluded
# from the consent set and surfaced as a SELF_VERDICT record; it neither
# clears nor blocks. The classifier's first line PROCEEDs (no verdict record)
# and a SELF_VERDICT marker line names the author's note.
F=$(fixture "$(note 230 2026-11-25T22:00:00Z grace.phanes "Verdict: PASS at $REVIEWED_SHA")")
OUT27=$(gate_author "$REVIEWED_SHA" grace.phanes "$F")
if [[ "$OUT27" == PROCEED* && "$OUT27" == *'SELF_VERDICT 230 grace PASS'* ]]; then
  pass "B27 #196 roster-author self-PASS is excluded from consent and surfaced as SELF_VERDICT"
else
  fail "B27 #196 got: $OUT27"
fi

# B28 (#196 Condition A, Emma note 130446): a roster-author's WITHHOLDING
# self-verdict is no longer silently ignored — it REFUSES, naming the note, the
# author and the token, until a later emma-authored override clears it.
F=$(fixture "$(note 231 2026-11-25T22:01:00Z grace.phanes '## HOLD')")
OUT28=$(gate_author "$REVIEWED_SHA" grace.phanes "$F")
if [[ "$OUT28" == 'REFUSE verdict_self_author_withheld 231 grace HOLD' ]]; then
  pass "B28 #196 author HOLD on own MR refuses verdict_self_author_withheld"
else
  fail "B28 #196 got: $OUT28"
fi

# B29 (#196): a non-author roster verdict is untouched — same note, different
# author proceeds normally.
F=$(fixture "$(note 232 2026-11-25T22:02:00Z maya.phanes "Verdict: PASS at $REVIEWED_SHA")")
gate_allows "$(gate_author "$REVIEWED_SHA" grace.phanes "$F")" \
  "B29 #196 non-author reviewer verdict unaffected by the self-author rule"

# B30 (#190c, command-level): exactly ONE distinct non-author approval refuses
# with approvals_coverage; approvals_required=0 is not sufficient.
approvals_fixture='{"approvals_required": 0, "approved_by": [{"user": {"username": "grace.phanes"}, "approved_at": "2026-11-24T12:00:00Z"}]}'
notes_fixture="$TMPROOT/none.json"; notes_page2=""; notes_full=0
merge_run emma --sha "$REVIEWED_SHA"
if [[ $RC -ne 0 && "$OUT" == *'only 1 distinct exact-head non-author approval'* ]] && ! grep -q 'PUT:' "$MERGE_CALL_LOG"; then
  pass "B30 #190c single distinct exact-head approval refuses approvals_coverage (no PUT)"
else
  fail "B30 got rc=$RC out=$OUT"
fi

# B31 (#190c): two approvals where one is the MR author still refuse — the
# author's own approval does not count toward independent coverage.
approvals_fixture='{"approvals_required": 0, "approved_by": [{"user": {"username": "grace.phanes"}, "approved_at": "2026-11-24T12:00:00Z"}, {"user": {"username": "daniel.phanes"}, "approved_at": "2026-11-24T12:00:00Z"}]}'
merge_run emma --sha "$REVIEWED_SHA"
if [[ $RC -ne 0 && "$OUT" == *'only 1 distinct exact-head non-author approval'* ]] && ! grep -q 'PUT:' "$MERGE_CALL_LOG"; then
  pass "B31 #190c author approval does not satisfy reviewer coverage"
else
  fail "B31 got rc=$RC out=$OUT"
fi

# B32 (#190c): a security-relevant diff path requires the security reviewer
# among the exact-head approvals.
changes_fixture='{"changes":[{"old_path":"origin-auth/Service/CredentialStore.cs","new_path":"origin-auth/Service/CredentialStore.cs"}]}'
approvals_fixture=""
merge_run emma --sha "$REVIEWED_SHA"
if [[ $RC -ne 0 && "$OUT" == *"diff touches the security-relevant path"* ]] && ! grep -q 'PUT:' "$MERGE_CALL_LOG"; then
  pass "B32 #190c security path without the security reviewer refuses"
else
  fail "B32 got rc=$RC out=$OUT"
fi

# B33 (#190c): the same security path WITH maya among the approvers proceeds.
changes_fixture='{"changes":[{"old_path":"origin-auth/Service/CredentialStore.cs","new_path":"origin-auth/Service/CredentialStore.cs"}]}'
approvals_fixture='{"approvals_required": 0, "approved_by": [{"user": {"username": "grace.phanes"}, "approved_at": "2026-11-24T12:00:00Z"}, {"user": {"username": "felix.phanes"}, "approved_at": "2026-11-24T12:00:00Z"}, {"user": {"username": "maya.phanes"}, "approved_at": "2026-11-24T12:00:00Z"}]}'
merge_run emma --sha "$REVIEWED_SHA"
if [[ $RC -eq 0 && "$OUT" == *'[OK] MR !999 merged by emma'* ]] && grep -q 'PUT:' "$MERGE_CALL_LOG"; then
  pass "B33 #190c security path with maya among exact-head approvals proceeds"
else
  fail "B33 got rc=$RC out=$OUT"
fi

# B34 (#190c): unavailable or malformed diff evidence fails closed.
changes_http=500
changes_fixture=""
approvals_fixture=""
merge_run emma --sha "$REVIEWED_SHA"
if [[ $RC -ne 0 && "$OUT" == *'changed-path evidence unavailable'* ]] && ! grep -q 'PUT:' "$MERGE_CALL_LOG"; then
  pass "B34 #190c changes HTTP failure refuses fail-closed"
else
  fail "B34 got rc=$RC out=$OUT"
fi
changes_http=200
changes_fixture='{"changes": "not-a-list"}'
merge_run emma --sha "$REVIEWED_SHA"
if [[ $RC -ne 0 && "$OUT" == *'changed-path evidence is missing, empty or malformed'* ]] && ! grep -q 'PUT:' "$MERGE_CALL_LOG"; then
  pass "B34 #190c malformed changes payload refuses fail-closed"
else
  fail "B34b got rc=$RC out=$OUT"
fi
changes_fixture=""

# B35 (#190d): transposed arguments produce the argument-order diagnostic.
approvals_fixture=""
OUT=$(cmd_mr_merge 999 grace 2>&1) || RC=$?
if [[ $RC -ne 0 && "$OUT" == *'[ERROR] argument order: use mr-merge <project> <iid> [agent]'* ]]; then
  pass "B35 #190d transposed mr-merge args produce the argument-order diagnostic"
else
  fail "B35 got rc=$RC out=$OUT"
fi

# B36 (#190e): the verdict refusal carries the prose-remedy HINT.
notes_fixture=$(fixture "$(note 240 2026-11-25T22:10:00Z maya.phanes '## HOLD')")
notes_page2=""; notes_full=0
merge_run emma --sha "$REVIEWED_SHA"
if [[ $RC -ne 0 && "$OUT" == *"prose update does NOT clear a machine-readable verdict"* &&
      "$OUT" == *"Verdict: PASS at $REVIEWED_SHA"* ]]; then
  pass "B36 #190e verdict refusal names the bare-restate remedy in the HINT"
else
  fail "B36 got rc=$RC out=$OUT"
fi

# B37 (#196, end-to-end): a roster-member author's self-PASS note is excluded
# from consent and surfaced as a WARN; with two independent non-author
# approvals the merge proceeds and the warning is visible.
mr_author_fixture=grace.phanes
notes_fixture=$(fixture "$(note 250 2026-11-25T22:20:00Z grace.phanes "Verdict: PASS at $REVIEWED_SHA")")
notes_page2=""; notes_full=0
approvals_fixture='{"approvals_required": 0, "approved_by": [{"user": {"username": "felix.phanes"}, "approved_at": "2026-11-24T12:00:00Z"}, {"user": {"username": "olivia.phanes"}, "approved_at": "2026-11-24T12:00:00Z"}]}'
merge_run emma --sha "$REVIEWED_SHA"
mr_author_fixture=""
if [[ $RC -eq 0 && "$OUT" == *'[OK] MR !999 merged by emma'* &&
      "$OUT" == *'verdict_self_author'* && "$OUT" == *'note 250 by grace'* ]] &&
   grep -q 'PUT:' "$MERGE_CALL_LOG"; then
  pass "B37 #196 author self-verdict surfaced as WARN; merge proceeds on independent approvals"
else
  fail "B37 got rc=$RC out=$OUT"
fi

# ────────────────────────────────────────────────────────────────────
# Part B5 — #196 AC4-plus-conditions (Emma note 130446)
# ────────────────────────────────────────────────────────────────────
print "\nPart B5 — #196 Conditions A–D (Emma 130446): withholding self-verdict, override, DEFICIT"

# D(i) HALF — author PASS on own MR: excluded from consent, surfaced, proceeds.
# (B27 above already pins the classifier-level shape; this pins the exact
# trip-wire for the decision's matrix row.)
F=$(fixture "$(note 232 2026-11-25T22:02:00Z grace.phanes "Verdict: PASS at $REVIEWED_SHA")")
OUT=$(gate_author "$REVIEWED_SHA" grace.phanes "$F")
if [[ "$OUT" == PROCEED* && "$OUT" == *'SELF_VERDICT 232 grace PASS'* ]]; then
  pass "D-i author PASS on own MR is excluded from consent and surfaced (proceeds)"
else
  fail "D-i got: $OUT"
fi

# D(ii) — author HOLD on own MR refuses; every withholding token family does.
for c1_token in HOLD BLOCKED 'CHANGES REQUESTED' CONDITIONAL; do
  F=$(fixture "$(note 260 2026-11-25T22:05:00Z grace.phanes "## $c1_token")")
  gate_refuses "$(gate_author "$REVIEWED_SHA" grace.phanes "$F")" \
    "REFUSE verdict_self_author_withheld 260 grace $c1_token" \
    "D-ii author '$c1_token' on own MR refuses verdict_self_author_withheld"
done

# D(ii) — a LATER emma override with the §1.9.4 grammar clears that note at the
# exact head (post-dating).
F=$(fixture "$(note 231 2026-11-25T22:01:00Z grace.phanes '## HOLD')" \
            "$(note 270 2026-11-25T22:30:00Z emma.phanes "AUTHORIZATION: clears grace HOLD note 231 at $REVIEWED_SHA because PO accepted the residual risk")")
OUT=$(gate_author "$REVIEWED_SHA" grace.phanes "$F")
if [[ "$OUT" == PROCEED* && "$OUT" == *'SELF_VERDICT 231 grace HOLD'* ]]; then
  pass "D-ii later emma override clears the author HOLD at the exact head"
else
  fail "D-ii override got: $OUT"
fi

# D(ii) — an override that PREDATES the withholding note never clears.
F=$(fixture "$(note 269 2026-11-25T21:00:00Z emma.phanes "AUTHORIZATION: clears grace HOLD note 231 at $REVIEWED_SHA")" \
            "$(note 231 2026-11-25T22:01:00Z grace.phanes '## HOLD')")
gate_refuses "$(gate_author "$REVIEWED_SHA" grace.phanes "$F")" \
  'REFUSE verdict_self_author_withheld 231 grace HOLD' \
  "D-ii predating override does not clear the author HOLD"

# D(ii) — an override naming a different SHA never clears.
F=$(fixture "$(note 231 2026-11-25T22:01:00Z grace.phanes '## HOLD')" \
            "$(note 271 2026-11-25T22:30:00Z emma.phanes "AUTHORIZATION: clears grace HOLD note 231 at $OLD_SHA")")
gate_refuses "$(gate_author "$REVIEWED_SHA" grace.phanes "$F")" \
  'REFUSE verdict_self_author_withheld 231 grace HOLD' \
  "D-ii override at a different SHA does not clear the author HOLD"

# D(ii) — only emma may override; another roster reviewer cannot.
F=$(fixture "$(note 231 2026-11-25T22:01:00Z grace.phanes '## HOLD')" \
            "$(note 272 2026-11-25T22:30:00Z marcus.phanes "AUTHORIZATION: clears grace HOLD note 231 at $REVIEWED_SHA")")
gate_refuses "$(gate_author "$REVIEWED_SHA" grace.phanes "$F")" \
  'REFUSE verdict_authorization_untrusted 272 marcus' \
  "D-ii non-emma override refuses as verdict_authorization_untrusted"

# D(ii) — a later clearing self-verdict from the same author supersedes the
# earlier withholding one (latest wins, as for any reviewer).
F=$(fixture "$(note 231 2026-11-25T22:01:00Z grace.phanes '## HOLD')" \
            "$(note 273 2026-11-25T22:40:00Z grace.phanes "## PASS at $REVIEWED_SHA")")
OUT=$(gate_author "$REVIEWED_SHA" grace.phanes "$F")
if [[ "$OUT" == PROCEED* && "$OUT" == *'SELF_VERDICT 231 grace HOLD'* && "$OUT" == *'SELF_VERDICT 273 grace PASS'* ]]; then
  pass "D-ii author HOLD then later author PASS proceeds (latest wins), both surfaced"
else
  fail "D-ii latest-wins got: $OUT"
fi

# D(iii) — a NON-author roster HOLD still blocks.
F=$(fixture "$(note 277 2026-11-25T22:09:00Z maya.phanes '## HOLD')")
gate_refuses "$(gate_author "$REVIEWED_SHA" grace.phanes "$F")" \
  'REFUSE verdict 277 maya HOLD' \
  "D-iii non-author roster HOLD still blocks"

# D(iv) — non-roster author unchanged: prose-only exempt, bare token still refuses.
F=$(fixture "$(note 276 2026-11-25T22:08:00Z daniel.phanes 'No approval or merge action taken.')")
gate_allows "$(gate_author "$REVIEWED_SHA" daniel.phanes "$F")" \
  "D-iv non-roster author prose-only note is exempt (#188 unchanged)"
F=$(fixture "$(note 275 2026-11-25T22:07:00Z daniel.phanes '## HOLD')")
gate_refuses "$(gate_author "$REVIEWED_SHA" daniel.phanes "$F")" \
  'REFUSE verdict_unknown_reviewer 275 daniel' \
  "D-iv non-roster author bare HOLD still refuses (token-led refusal stays)"

# #188 unchanged for the roster author's own withheld-PHRASE prose: status
# reporting, not a verdict record (no refusal, no SELF_VERDICT).
F=$(fixture "$(note 274 2026-11-25T22:06:00Z grace.phanes 'Approval withheld on CI: pipeline pending.')")
OUT=$(gate_author "$REVIEWED_SHA" grace.phanes "$F")
if [[ "$OUT" == 'PROCEED' ]]; then
  pass "author withheld-phrase prose stays exempt (no verdict record, #188)"
else
  fail "author prose got: $OUT"
fi

# D(v) — a security-glob MR without the security reviewer is refused even when
# the roster author self-clears: the coverage gate is the structural consent
# boundary, not the note verdict.
mr_author_fixture=grace.phanes
notes_fixture=$(fixture "$(note 250 2026-11-25T22:20:00Z grace.phanes "Verdict: PASS at $REVIEWED_SHA")")
changes_fixture='{"changes":[{"old_path":"infra/credential-store.sh","new_path":"infra/credential-store.sh"}]}'
approvals_fixture='{"approvals_required": 0, "approved_by": [{"user": {"username": "olivia.phanes"}, "approved_at": "2026-11-24T12:00:00Z"}, {"user": {"username": "felix.phanes"}, "approved_at": "2026-11-24T12:00:00Z"}]}'
merge_run emma --sha "$REVIEWED_SHA"
mr_author_fixture=""
changes_fixture=""
approvals_fixture=""
if [[ $RC -ne 0 && "$OUT" == *'diff touches the security-relevant path'* ]] && ! grep -q 'PUT:' "$MERGE_CALL_LOG"; then
  pass "D-v security path without the security reviewer refuses (author PASS does not help)"
else
  fail "D-v got rc=$RC out=$OUT"
fi

# Condition A, command-level: author HOLD refuses before the PUT with a
# diagnostic naming the note/author/token and the emma-override remedy.
two_non_author='{"approvals_required": 0, "approved_by": [{"user": {"username": "olivia.phanes"}, "approved_at": "2026-11-24T12:00:00Z"}, {"user": {"username": "felix.phanes"}, "approved_at": "2026-11-24T12:00:00Z"}]}'
mr_author_fixture=grace.phanes
notes_fixture=$(fixture "$(note 231 2026-11-25T22:01:00Z grace.phanes '## HOLD')")
approvals_fixture="$two_non_author"
merge_run emma --sha "$REVIEWED_SHA"
if [[ $RC -ne 0 && "$OUT" == *'verdict_self_author_withheld'* &&
      "$OUT" == *'AUTHORIZATION: clears grace HOLD note 231 at'* ]] &&
   ! grep -q 'PUT:' "$MERGE_CALL_LOG"; then
  pass "A/CLI author HOLD refuses with the emma-override HINT (no PUT)"
else
  fail "A/CLI got rc=$RC out=$OUT"
fi

# Condition B: with the emma override present, the merge proceeds and the
# SELF_VERDICT marker is in the output block AND recorded in an MR note (POST).
notes_fixture=$(fixture "$(note 231 2026-11-25T22:01:00Z grace.phanes '## HOLD')" \
                        "$(note 270 2026-11-25T22:30:00Z emma.phanes "AUTHORIZATION: clears grace HOLD note 231 at $REVIEWED_SHA because PO accepted the residual risk")")
merge_run emma --sha "$REVIEWED_SHA"
if [[ $RC -eq 0 && "$OUT" == *'[OK] MR !999 merged by emma'* &&
      "$OUT" == *'SELF_VERDICT 231 grace HOLD'* &&
      "$OUT" == *'recorded in merge note 424242'* ]] &&
   grep -q 'PUT:' "$MERGE_CALL_LOG" &&
   grep -q 'SELF_VERDICT 231 grace HOLD' "$MERGE_NOTE_LOG"; then
  pass "B: override proceeds; SELF_VERDICT in the output block AND recorded as an MR note"
else
  fail "B got rc=$RC out=$OUT note=$(cat "$MERGE_NOTE_LOG" 2>/dev/null)"
fi

# Condition B fail-open-after-merge: a failed note write cannot unmerge; the
# merge stands and the WARN states the manual record duty.
merge_note_http=500
notes_fixture=$(fixture "$(note 231 2026-11-25T22:01:00Z grace.phanes '## HOLD')" \
                        "$(note 270 2026-11-25T22:30:00Z emma.phanes "AUTHORIZATION: clears grace HOLD note 231 at $REVIEWED_SHA")")
merge_run emma --sha "$REVIEWED_SHA"
merge_note_http=""
mr_author_fixture=""
approvals_fixture=""
if [[ $RC -eq 0 && "$OUT" == *'could not be recorded'* && "$OUT" == *'Condition B'* ]] &&
   grep -q 'PUT:' "$MERGE_CALL_LOG"; then
  pass "B: note-write failure does not undo the merge; WARN names the manual record duty"
else
  fail "B/fail got rc=$RC out=$OUT"
fi

# Condition C: mr-status surfaces the DEFICIT line with token and note id.
mr_author_fixture=grace.phanes
notes_fixture=$(fixture "$(note 231 2026-11-25T22:01:00Z grace.phanes '## HOLD')")
OUT=$(cmd_mr_status oelite/test/project 999 2>&1) || true
if [[ "$OUT" == *'DEFICIT: self-verdict by author grace (HOLD, note 231)'* ]]; then
  pass "C mr-status shows the DEFICIT line for an author self-verdict"
else
  fail "C got: $OUT"
fi

# Condition C: no self-verdict renders no self-verdict DEFICIT line.
notes_fixture=$(fixture "$(note 300 2026-11-25T22:12:00Z maya.phanes "Verdict: PASS at $REVIEWED_SHA")")
OUT=$(cmd_mr_status oelite/test/project 999 2>&1) || true
mr_author_fixture=""
if [[ "$OUT" != *'self-verdict by author'* ]]; then
  pass "C mr-status renders no self-verdict DEFICIT when no self-verdict exists"
else
  fail "C/absent got: $OUT"
fi

# Condition C: unavailable notes evidence is reported as unknown, never as
# "no self-verdict" (fail closed).
notes_http=500
OUT=$(cmd_mr_status oelite/test/project 999 2>&1) || true
notes_http=200
if [[ "$OUT" == *'DEFICIT: self-verdict evidence unavailable'* ]]; then
  pass "C unavailable self-verdict evidence renders unknown (fail closed)"
else
  fail "C/unavailable got: $OUT"
fi
notes_fixture="$TMPROOT/none.json"

# ────────────────────────────────────────────────────────────────────
# Part B6 — author self-verdict HEAD SCOPE (Grace @abd35ee findings 1 & 2)
# The scope filter used to sit below the self-verdict branch, so an author's
# PASS at an unrelated head lifted their own HOLD at the reviewed head (fail
# open) and an author's HOLD at an old head blocked every later head (fail
# closed false block).
# ────────────────────────────────────────────────────────────────────
print "\nPart B6 — author self-verdict head scope (Grace findings 1–2)"

# G1: HOLD scoped to another head does not block the reviewed head.
F=$(fixture "$(note 401 2026-11-25T22:01:00Z grace.phanes "## HOLD at $OLD_SHA")")
OUT=$(gate_author "$REVIEWED_SHA" grace.phanes "$F")
if [[ "$OUT" == 'PROCEED' ]]; then
  pass "G1 author HOLD at another head does not block the reviewed head"
else
  fail "G1 got: $OUT"
fi

# G2 (the fail-open): HOLD at the reviewed head + PASS at an UNRELATED head
# must still refuse. Before the fix the later-created PASS superseded on
# timestamp alone and the merge proceeded with no emma override.
F=$(fixture "$(note 402 2026-11-25T22:01:00Z grace.phanes "## HOLD at $REVIEWED_SHA")" \
            "$(note 403 2026-11-25T22:30:00Z grace.phanes "Verdict: PASS at $OLD_SHA")")
gate_refuses "$(gate_author "$REVIEWED_SHA" grace.phanes "$F")" \
  "REFUSE verdict_self_author_withheld 402 grace HOLD" \
  "G2 author PASS at an unrelated head does NOT lift the HOLD at the reviewed head"

# G3: HOLD then PASS, both scoped to the reviewed head -> latest wins, proceeds.
F=$(fixture "$(note 404 2026-11-25T22:01:00Z grace.phanes "## HOLD at $REVIEWED_SHA")" \
            "$(note 405 2026-11-25T22:30:00Z grace.phanes "Verdict: PASS at $REVIEWED_SHA")")
OUT=$(gate_author "$REVIEWED_SHA" grace.phanes "$F")
if [[ "$OUT" == PROCEED* ]]; then
  pass "G3 author HOLD then PASS at the same head lifts it (latest wins, in scope)"
else
  fail "G3 got: $OUT"
fi

# G4: PASS then HOLD at the same head -> refuses.
F=$(fixture "$(note 406 2026-11-25T22:01:00Z grace.phanes "Verdict: PASS at $REVIEWED_SHA")" \
            "$(note 407 2026-11-25T22:30:00Z grace.phanes "## HOLD at $REVIEWED_SHA")")
gate_refuses "$(gate_author "$REVIEWED_SHA" grace.phanes "$F")" \
  "REFUSE verdict_self_author_withheld 407 grace HOLD" \
  "G4 author PASS then HOLD at the same head refuses"

# G5: an unscoped self-verdict still binds every head (reviewer-path rule
# preserved: no scope clause = binds until superseded or cleared).
F=$(fixture "$(note 408 2026-11-25T22:01:00Z grace.phanes '## HOLD')")
gate_refuses "$(gate_author "$OLD_SHA" grace.phanes "$F")" \
  "REFUSE verdict_self_author_withheld 408 grace HOLD" \
  "G5 an unscoped author HOLD binds every head (no-scope rule unchanged)"

# G6 (Grace finding 3): mr_readiness.py without the evidence argument must
# render the disclosure as UNKNOWN, never as absence.
g_mr="$TMPROOT/gr-mr.json"
g_appr="$TMPROOT/gr-approvals.json"
print -r -- '{"iid": 999, "state": "opened", "sha": "'"$REVIEWED_SHA"'", "title": "scope test", "author": {"username": "grace.phanes"}, "head_pipeline": {"status": "success", "sha": "'"$REVIEWED_SHA"'", "created_at": "2026-11-24T12:00:00Z"}, "detailed_merge_status": "mergeable"}' > "$g_mr"
print -r -- '{"approvals_required": 0, "approved_by": []}' > "$g_appr"
OUT=$(python3 "$(dirname "$WRAPPER")/mr_readiness.py" status "$g_mr" "$g_appr" 2>&1) || true
if [[ "$OUT" == *'DEFICIT: self-verdict evidence unavailable'* && "$OUT" == *'notes (self-verdict disclosure)'* ]]; then
  pass "G6 mr_readiness.py without evidence renders unknown, not absence"
else
  fail "G6 got: $OUT"
fi

# ────────────────────────────────────────────────────────────────────
# Part B7 — #190c override safety (Maya !245 130376 Objection 1 / 130553)
# ────────────────────────────────────────────────────────────────────
print "\nPart B7 — #190c security overrides may only widen"

credential_change='{"changes":[{"old_path":"origin-auth/Service/CredentialStore.cs","new_path":"origin-auth/Service/CredentialStore.cs"}]}'
grace_felix='{"approvals_required": 0, "approved_by": [{"user": {"username": "grace.phanes"}, "approved_at": "2026-11-24T12:00:00Z"}, {"user": {"username": "felix.phanes"}, "approved_at": "2026-11-24T12:00:00Z"}]}'

# M1: a matches-nothing override can no longer remove the requirement. This is
# Maya's exact reproduction at 30bf0c2 (credential diff merged on grace+felix).
export OELITE_SECURITY_PATH_PATTERNS='zzz-matches-nothing'
changes_fixture="$credential_change"
approvals_fixture="$grace_felix"
merge_run emma --sha "$REVIEWED_SHA"
unset OELITE_SECURITY_PATH_PATTERNS
if [[ $RC -ne 0 && "$OUT" == *'diff touches the security-relevant path'* ]] && ! grep -q 'PUT:' "$MERGE_CALL_LOG"; then
  pass "M1 a matches-nothing OELITE_SECURITY_PATH_PATTERNS cannot remove the requirement"
else
  fail "M1 got rc=$RC out=$OUT"
fi

# M2: the override only ADDS. A path matching no default is unaffected until the
# extra pattern is exported; then the requirement applies.
neutral_change='{"changes":[{"old_path":"src/Reporting/MonthlyReport.cs","new_path":"src/Reporting/MonthlyReport.cs"}]}'
changes_fixture="$neutral_change"
approvals_fixture="$grace_felix"
merge_run emma --sha "$REVIEWED_SHA"
m2_baseline_rc=$RC
export OELITE_SECURITY_PATH_PATTERNS='*reporting*'
changes_fixture="$neutral_change"
approvals_fixture="$grace_felix"
merge_run emma --sha "$REVIEWED_SHA"
unset OELITE_SECURITY_PATH_PATTERNS
if [[ $m2_baseline_rc -eq 0 && $RC -ne 0 && "$OUT" == *'diff touches the security-relevant path'* ]]; then
  pass "M2 OELITE_SECURITY_PATH_PATTERNS only adds patterns (new path now covered)"
else
  fail "M2 got baseline_rc=$m2_baseline_rc rc=$RC out=$OUT"
fi

# M3: re-pointing the reviewer at the merge authority refuses outright.
export OELITE_SECURITY_REVIEWERS='emma'
changes_fixture="$credential_change"
approvals_fixture="$grace_felix"
merge_run emma --sha "$REVIEWED_SHA"
unset OELITE_SECURITY_REVIEWERS
if [[ $RC -ne 0 && "$OUT" == *"security reviewer 'emma' refused"* && "$OUT" == *'merge authority'* ]] &&
   ! grep -q 'PUT:' "$MERGE_CALL_LOG"; then
  pass "M3 OELITE_SECURITY_REVIEWERS=emma refuses (merge authority cannot satisfy itself)"
else
  fail "M3 got rc=$RC out=$OUT"
fi

# M4: ambient reviewers are ADDITIVE in the widen-only direction: adding olivia
# leaves maya REQUIRED and adds olivia as an additional requirement. The refusal
# names "maya,olivia" and the missing reviewer; both approvals then proceed.
grace_felix_olivia='{"approvals_required": 0, "approved_by": [{"user": {"username": "grace.phanes"}, "approved_at": "2026-11-24T12:00:00Z"}, {"user": {"username": "felix.phanes"}, "approved_at": "2026-11-24T12:00:00Z"}, {"user": {"username": "olivia.phanes"}, "approved_at": "2026-11-24T12:00:00Z"}]}'
grace_felix_olivia_maya='{"approvals_required": 0, "approved_by": [{"user": {"username": "grace.phanes"}, "approved_at": "2026-11-24T12:00:00Z"}, {"user": {"username": "felix.phanes"}, "approved_at": "2026-11-24T12:00:00Z"}, {"user": {"username": "olivia.phanes"}, "approved_at": "2026-11-24T12:00:00Z"}, {"user": {"username": "maya.phanes"}, "approved_at": "2026-11-24T12:00:00Z"}]}'
export OELITE_SECURITY_REVIEWERS='olivia'
changes_fixture="$credential_change"
approvals_fixture="$grace_felix_olivia"
merge_run emma --sha "$REVIEWED_SHA"
m4a_rc=$RC
m4a_out="$OUT"
changes_fixture="$credential_change"
approvals_fixture="$grace_felix_olivia_maya"
merge_run emma --sha "$REVIEWED_SHA"
unset OELITE_SECURITY_REVIEWERS
if [[ $m4a_rc -ne 0 && "$m4a_out" == *'maya,olivia must be among'* && "$m4a_out" == *'missing: maya'* ]] &&
   [[ $RC -eq 0 && "$OUT" == *'[OK] MR !999 merged by emma'* ]]; then
  pass "M4 OELITE_SECURITY_REVIEWERS adds a requirement without replacing maya"
else
  fail "M4 got m4a_rc=$m4a_rc m4a_out=$m4a_out rc=$RC out=$OUT"
fi

# M5/S1: the substitution flag needs both arguments.
changes_fixture="$credential_change"
approvals_fixture="$grace_felix"
merge_run emma --sha "$REVIEWED_SHA" --substitute-reviewer marcus
if [[ $RC -ne 0 && "$OUT" == *'--substitute-reviewer requires two arguments'* ]] && ! grep -q 'PUT:' "$MERGE_CALL_LOG"; then
  pass "S1 --substitute-reviewer without a reason refuses before any request"
else
  fail "S1 got rc=$RC out=$OUT"
fi

# S2: duplicate flag use refuses.
merge_run emma --sha "$REVIEWED_SHA" --substitute-reviewer marcus "a b" --substitute-reviewer felix "c d"
if [[ $RC -ne 0 && "$OUT" == *'may be supplied only once'* ]] && ! grep -q 'PUT:' "$MERGE_CALL_LOG"; then
  pass "S2 duplicate --substitute-reviewer refuses"
else
  fail "S2 got rc=$RC out=$OUT"
fi

# S3: the merge authority may not be the substitute.
merge_run emma --sha "$REVIEWED_SHA" --substitute-reviewer emma "operator convenience"
if [[ $RC -ne 0 && "$OUT" == *"refuses 'emma'"* && "$OUT" == *'merge authority'* ]] && ! grep -q 'PUT:' "$MERGE_CALL_LOG"; then
  pass "S3 --substitute-reviewer emma refuses (merge-authority set refused)"
else
  fail "S3 got rc=$RC out=$OUT"
fi

# S4: the MR author may not be the substitute.
mr_author_fixture=grace.phanes
merge_run emma --sha "$REVIEWED_SHA" --substitute-reviewer grace "author is the only reviewer"
if [[ $RC -ne 0 && "$OUT" == *'that agent is the MR author'* ]] && ! grep -q 'PUT:' "$MERGE_CALL_LOG"; then
  pass "S4 --substitute-reviewer naming the MR author refuses"
else
  fail "S4 got rc=$RC out=$OUT"
fi
mr_author_fixture=""

# S5: a recorded substitution on a security path proceeds, is echoed in the
# merge output block and lands in the durable merge record.
maya_author_approvals='{"approvals_required": 0, "approved_by": [{"user": {"username": "grace.phanes"}, "approved_at": "2026-11-24T12:00:00Z"}, {"user": {"username": "felix.phanes"}, "approved_at": "2026-11-24T12:00:00Z"}, {"user": {"username": "marcus.phanes"}, "approved_at": "2026-11-24T12:00:00Z"}]}'
mr_author_fixture=maya.phanes
changes_fixture="$credential_change"
approvals_fixture="$maya_author_approvals"
merge_run emma --sha "$REVIEWED_SHA" --substitute-reviewer marcus "maya authored this change"
if [[ $RC -eq 0 && "$OUT" == *'[MERGE-RECORD] SECURITY_SUBSTITUTION required=maya -> required=marcus'* &&
      "$OUT" == *'recorded in merge note 424242'* ]] &&
   grep -q 'SECURITY_SUBSTITUTION' "$MERGE_NOTE_LOG"; then
  pass "S5 substitution proceeds, is echoed, and is recorded in the merge note"
else
  fail "S5 got rc=$RC out=$OUT note=$(cat "$MERGE_NOTE_LOG" 2>/dev/null)"
fi

# S6: naming a substitute does not by itself satisfy the requirement — the
# named reviewer must still hold an exact-head approval.
mr_author_fixture=maya.phanes
changes_fixture="$credential_change"
approvals_fixture="$grace_felix"
merge_run emma --sha "$REVIEWED_SHA" --substitute-reviewer marcus "maya authored this change"
if [[ $RC -ne 0 && "$OUT" == *'diff touches the security-relevant path'* && "$OUT" == *'marcus'* &&
      "$OUT" != *'[MERGE-RECORD] SECURITY_SUBSTITUTION'* ]]; then
  pass "S6 a named substitute without its own approval still refuses (no PUT)"
else
  fail "S6 got rc=$RC out=$OUT"
fi
mr_author_fixture=""
changes_fixture=""
approvals_fixture=""

# ────────────────────────────────────────────────────────────────────
# Part B8 — #190c widened defaults (Maya 130553 item 3)
# Each new default must match a REAL path in this repository, and a diff
# touching only that path must require the security reviewer.
# ────────────────────────────────────────────────────────────────────
print "\nPart B8 — widened default security surface (Maya 130553 item 3)"

p_changes() {
  python3 -c 'import json,sys; print(json.dumps({"changes":[{"old_path":sys.argv[1],"new_path":sys.argv[1]}]}))' "$1"
}

# P1: every widened default has a real file in this repository behind it.
p_repo_paths=(
  "scripts/oelite-gitlab.sh"
  "scripts/mr_readiness.py"
  "scripts/tests/test-verdict-gate.sh"
  "scripts/hooks/oelite-guard.sh"
  "scripts/opencode-plugin-oelite/index.ts"
  ".gitlab-ci.yml"
  "1_dotNet_coding_standards/SECURITY-PATTERNS.md"
)
for p_path in "${p_repo_paths[@]}"; do
  if [[ ! -e "$REPO_ROOT/$p_path" ]]; then
    fail "P1 default pattern has no real repo path: $p_path"
    continue
  fi
  changes_fixture=$(p_changes "$p_path")
  approvals_fixture="$grace_felix"
  merge_run emma --sha "$REVIEWED_SHA"
  if [[ $RC -ne 0 && "$OUT" == *"diff touches the security-relevant path '$p_path'"* ]]; then
    pass "P1 default covers real path $p_path"
  else
    fail "P1 $p_path -> rc=$RC out=$OUT"
  fi
done

# P2: the Kortex gateway surface. Kortex is a SEPARATE GitLab project, so its
# diff paths are repo-relative and cannot be verified against this checkout; the
# three files below were read from /helios/kortex when this change was made and
# match none of the pre-existing defaults (*auth*/*secret*/*credential*/*scanner*)
# — that gap is Maya's finding. `*kortex*` covers them.
p_kortex_paths=(
  "src/OElite.Servers.Kortex/Middleware/BotDetectionMiddleware.cs"
  "src/OElite.Common.Kortex/Proxy/ProxySecurityConfig.cs"
  "src/OElite.Servers.Kortex/Middleware/TrafficRulesMiddleware.cs"
)
for p_path in "${p_kortex_paths[@]}"; do
  changes_fixture=$(p_changes "$p_path")
  approvals_fixture="$grace_felix"
  merge_run emma --sha "$REVIEWED_SHA"
  if [[ $RC -ne 0 && "$OUT" == *"diff touches the security-relevant path '$p_path'"* ]]; then
    pass "P2 default covers Kortex path $p_path"
  else
    fail "P2 $p_path -> rc=$RC out=$OUT"
  fi
done

# P3: the widened defaults are still WIDEN-ONLY — a matches-nothing export
# cannot remove any of the new entries either.
export OELITE_SECURITY_PATH_PATTERNS='zzz-matches-nothing'
changes_fixture=$(p_changes "scripts/oelite-gitlab.sh")
approvals_fixture="$grace_felix"
merge_run emma --sha "$REVIEWED_SHA"
unset OELITE_SECURITY_PATH_PATTERNS
if [[ $RC -ne 0 && "$OUT" == *'diff touches the security-relevant path'* ]]; then
  pass "P3 widen-only still holds with the larger default set"
else
  fail "P3 got rc=$RC out=$OUT"
fi

# P4: a credential-path diff with maya among the approvers still proceeds
# (the widened set does not over-block the classic case).
p_grace_felix_maya='{"approvals_required": 0, "approved_by": [{"user": {"username": "grace.phanes"}, "approved_at": "2026-11-24T12:00:00Z"}, {"user": {"username": "felix.phanes"}, "approved_at": "2026-11-24T12:00:00Z"}, {"user": {"username": "maya.phanes"}, "approved_at": "2026-11-24T12:00:00Z"}]}'
changes_fixture="$credential_change"
approvals_fixture="$p_grace_felix_maya"
mr_author_fixture=grace.phanes
merge_run emma --sha "$REVIEWED_SHA"
mr_author_fixture=""
if [[ $RC -eq 0 && "$OUT" == *'[OK] MR !999 merged by emma'* ]]; then
  pass "P4 credential path with maya approving still proceeds"
else
  fail "P4 got rc=$RC out=$OUT"
fi

changes_fixture=""
approvals_fixture=""

# B38 (#197): mr-undraft clears the draft flag with a draft:false PUT and no
# head change; the response readback confirms draft=false at the same SHA.
undraft_mr='{"iid":"888","state":"opened","draft":true,"title":"Draft: wrapper verdict gate bundle","sha":"'"$REVIEWED_SHA"'","author":{"username":"ethan.phanes"},"head_pipeline":{"id":9,"status":"success","sha":"'"$REVIEWED_SHA"'","created_at":"2026-11-24T12:00:00Z"},"diff_refs":{"head_sha":"'"$REVIEWED_SHA"'"}}'
undraft_undrafted='{"iid":"888","state":"opened","draft":false,"title":"Draft: wrapper verdict gate bundle","sha":"'"$REVIEWED_SHA"'","author":{"username":"ethan.phanes"},"head_pipeline":{"id":9,"status":"success","sha":"'"$REVIEWED_SHA"'","created_at":"2026-11-24T12:00:00Z"},"diff_refs":{"head_sha":"'"$REVIEWED_SHA"'"}}'
undraft_merged=${undraft_undrafted/'"state":"opened"'/'"state":"merged"'}
undraft_undraft_log="$TMPROOT/undraft-put.log"
api_get() {
  if [[ "$1" == "/user" ]]; then
    _API_STATUS=200; _API_RESPONSE='{"username":"emma.phanes","id":7}'; return 0
  fi
  _API_STATUS=200
  case "$1" in
    */merge_requests/888) _API_RESPONSE="$UNDRAFT_MR_STATE" ;;
    *) _API_RESPONSE="$undraft_mr" ;;
  esac
  return 0
}
api_put() {
  if [[ "$1" == */merge_requests/888 ]]; then
    print -r -- "$3" > "$undraft_undraft_log"
    _API_STATUS=200
    _API_RESPONSE="$undraft_undrafted"
    return 0
  fi
  _API_STATUS=500; _API_RESPONSE='{}'; return 0
}
UNDRAFT_MR_STATE="$undraft_mr"
RC=0
OUT=$(cmd_mr_undraft oelite/test/project 888 emma --expect-sha "$REVIEWED_SHA" 2>&1) || RC=$?
if [[ $RC -eq 0 && "$OUT" == *'draft flag cleared'* ]] &&
   [[ "$(cat "$undraft_undraft_log" 2>/dev/null)" == '{"draft": false}' ]]; then
  pass "B38 #197 mr-undraft sends a draft:false PUT and confirms the readback"
else
  fail "B38 got rc=$RC out=$OUT payload=$(cat "$undraft_undraft_log" 2>/dev/null)"
fi

# B39 (#197): already un-drafted is an idempotent no-op success with NO write.
UNDRAFT_MR_STATE="$undraft_undrafted"
: > "$undraft_undraft_log"
RC=0
OUT=$(cmd_mr_undraft oelite/test/project 888 emma 2>&1) || RC=$?
if [[ $RC -eq 0 && "$OUT" == *'already un-drafted'* && ! -s "$undraft_undraft_log" ]]; then
  pass "B39 #197 already un-drafted is an idempotent success with no PUT"
else
  fail "B39 got rc=$RC out=$OUT"
fi

# B40 (#197): a merged MR refuses naming the state; no PUT.
# The "no write was sent" half is a real assertion: `&& ! -s "$log"` outside
# `[[ ]]` ran a command named `-s` (exit 127) and negated it, so the conjunct was
# always true (Maya !245 note 130376; Marcus residual gap 4). RC is reset
# explicitly so B41/B42 do not inherit a stale status.
UNDRAFT_MR_STATE="$undraft_merged"
: > "$undraft_undraft_log"
RC=0
OUT=$(cmd_mr_undraft oelite/test/project 888 emma 2>&1) || RC=$?
if [[ $RC -ne 0 && "$OUT" == *'is merged; the draft flag cannot be cleared'* ]] && [[ ! -s "$undraft_undraft_log" ]]; then
  pass "B40 #197 merged MR refuses"
else
  fail "B40 got rc=$RC out=$OUT"
fi

# B41 (#197): head-SHA mismatch refuses fail-closed.
UNDRAFT_MR_STATE="$undraft_mr"
: > "$undraft_undraft_log"
RC=0
OUT=$(cmd_mr_undraft oelite/test/project 888 emma --expect-sha "$OLD_SHA" 2>&1) || RC=$?
if [[ $RC -ne 0 && "$OUT" == *'head SHA mismatch'* ]] && [[ ! -s "$undraft_undraft_log" ]]; then
  pass "B41 #197 expect-sha mismatch refuses with no change sent"
else
  fail "B41 got rc=$RC out=$OUT"
fi

# B42 (#197): a caller that is neither the author nor an authorized role
# refuses before any write.
UNDRAFT_MR_STATE="$undraft_mr"
: > "$undraft_undraft_log"
RC=0
OUT=$(cmd_mr_undraft oelite/test/project 888 felix --expect-sha "$REVIEWED_SHA" 2>&1) || RC=$?
if [[ $RC -ne 0 && "$OUT" == *'neither the MR author'* ]] && [[ ! -s "$undraft_undraft_log" ]]; then
  pass "B42 #197 unauthorized caller refuses"
else
  fail "B42 got rc=$RC out=$OUT"
fi

# B40-PC (#197 positive control, Maya 130376 "prove the fix is real"): the same
# predicate and the same command, with the write log deliberately poisoned.
# The refusal clauses must still hold and the `[[ ! -s ]]` guard must now
# report non-empty — if this case passes, the three assertions above are not
# vacuous.
UNDRAFT_MR_STATE="$undraft_merged"
RC=0
OUT=$(cmd_mr_undraft oelite/test/project 888 emma 2>&1) || RC=$?
print -r -- 'PUT:injected-by-positive-control' >> "$undraft_undraft_log"
if [[ $RC -ne 0 && "$OUT" == *'is merged; the draft flag cannot be cleared'* ]] && [[ ! -s "$undraft_undraft_log" ]]; then
  fail "B40-PC positive control is vacuous: the no-write assertion passed with a non-empty log"
else
  pass "B40-PC positive control: the [[ ! -s ]] guard fails on a non-empty write log"
fi
: > "$undraft_undraft_log"

# B43 (#197): the MR author (non-emma) is authorized — role name matches the
# GitLab username after normalization.
UNDRAFT_MR_STATE="$undraft_mr"
RC=0
OUT=$(cmd_mr_undraft oelite/test/project 888 ethan 2>&1) || RC=$?
if [[ $RC -eq 0 && "$OUT" == *'draft flag cleared'* ]]; then
  pass "B43 #197 the MR author may clear their own draft flag"
else
  fail "B43 got rc=$RC out=$OUT"
fi

# B44 (#197): --normalize-title strips a GitLab draft prefix in the same PUT.
undraft_normalize_log="$TMPROOT/undraft-normalize.log"
UNDRAFT_MR_STATE="$undraft_mr"
RC=0
OUT=$(cmd_mr_undraft oelite/test/project 888 emma --normalize-title 2>&1) || RC=$?
if [[ $RC -eq 0 && "$OUT" == *'draft flag cleared'* ]] &&
   python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); sys.exit(0 if d.get("title","").startswith("wrapper verdict") else 1)' "$undraft_undraft_log" 2>/dev/null; then
  pass "B44 #197 --normalize-title strips the Draft: prefix in the same PUT"
else
  fail "B44 got rc=$RC out=$OUT payload=$(cat "$undraft_undraft_log" 2>/dev/null)"
fi

print ""
print "Results: $PASS passed, $FAIL failed"
if [[ $FAIL -ne 0 ]]; then
  exit 1
fi
exit 0