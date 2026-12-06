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

# #289/#278: offline attribution capture must be deterministic — the invoking
# session id is environment-dependent, so the harness clears the session chain
# once (individual tests set exactly the variable they exercise).
unset OPENCODE_SESSION_ID CLAUDE_CODE_SESSION_ID CLAUDE_SESSION_ID OELITE_SESSION_ID 2>/dev/null || true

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
  # The classifier may append CLEARING / SELF_VERDICT records after PROCEED
  # (#190 AC2 / #196 Conditions A-C); PROCEED* keeps those visible while the
  # exact-line REFUSE checks in gate_refuses stay strict.
  if [[ "$out" == PROCEED* ]]; then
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

# #209 fix round (Marcus 132594): every fixture() call gets a UNIQUE path.
# The previous implementation wrote all fixtures to one shared
# `$TMPROOT/notes-$$.json`, so the LAST-written fixture silently won for every
# holder of the path (e.g. `notes_clear` captured early resolved to a later
# maya clear, making security-path cases wrongly merge). fixture() is invoked
# inside command substitution (a subshell), so a shell counter would not
# persist; mktemp gives each call its own file with no shared state.
fixture() { # write args to a notes JSON page file, print path
  local out_path
  out_path=$(mktemp "$TMPROOT/notes.XXXXXXXX") || return 1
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

# A4: HOLD scoped to an older SHA does not bind a new head. Consent at the
# reviewed head is supplied separately (#209: absence alone fails closed).
F=$(fixture \
  "$(note 11 2026-11-24T10:00:00Z maya.phanes "## HOLD at $OLD_SHA")" \
  "$(note 12 2026-11-24T11:00:00Z grace.phanes '## PASS')")
gate_allows "$(gate "$REVIEWED_SHA" "$F")" \
  "A4 HOLD citing an older SHA does not block the new head (head has a clear)"

# A4b (#209): the older-SHA HOLD alone leaves the reviewed head unreviewed.
F=$(fixture "$(note 11 2026-11-24T10:00:00Z maya.phanes "## HOLD at $OLD_SHA")")
gate_refuses "$(gate "$REVIEWED_SHA" "$F")" "REFUSE verdict_absent $REVIEWED_SHA" \
  "A4b older-SHA HOLD alone is no consent at the new head (verdict_absent)"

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

# A12: no verdict statements (empty notes) → verdict_absent: no consent recorded.
F=$(fixture "$(note 41 2026-11-24T10:00:00Z grace.phanes 'Looks good to me, thanks.')")
gate_refuses "$(gate "$REVIEWED_SHA" "$F")" "REFUSE verdict_absent $REVIEWED_SHA" \
  "A12 notes without verdict statements proceed → no verdict record = verdict_absent (fail closed)"

# A12b (#209, companion): prose note + an explicit roster clearing verdict at head.
F=$(fixture \
  "$(note 41 2026-11-24T10:00:00Z grace.phanes 'Looks good to me, thanks.')" \
  "$(note 42 2026-11-24T11:00:00Z grace.phanes '## PASS')")
gate_allows "$(gate "$REVIEWED_SHA" "$F")" \
  "A12b prose note + roster PASS at head proceeds (consent recorded)"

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

# A16: an explicit superseded marker makes the verdict non-binding; withdrawal
# removes the active hold record but does not supply consent, so verdict_absent
# still applies (#209). The hold was withdrawn; the head has no consent.
F=$(fixture "$(note 61 2026-11-24T10:00:00Z maya.phanes '## HOLD
Superseded: HOLD')")
gate_refuses "$(gate "$REVIEWED_SHA" "$F")" "REFUSE verdict_absent $REVIEWED_SHA" \
  "A16 superseded HOLD withdrawal removes the block; absence still fails closed"
# A16b (#209, companion): superseded + explicit roster clearing at head.
F=$(fixture \
  "$(note 61 2026-11-24T10:00:00Z maya.phanes '## HOLD
Superseded: HOLD')" \
  "$(note 62 2026-11-24T11:00:00Z grace.phanes '## PASS')")
gate_allows "$(gate "$REVIEWED_SHA" "$F")" \
  "A16b superseded + PASS at head proceeds (hold withdrawn, new consent added)"

# A17: system notes are ignored even when they contain verdict-like text — their
# HOLD is not a verdict AND their content is not consent: verdict_absent (#209).
python3 - > "$TMPROOT/sys.json" <<PY
import json
print(json.dumps([{"id": 71, "system": True, "created_at": "2026-11-24T10:00:00Z",
                   "author": {"username": "maya.phanes"}, "body": "## HOLD"}]))
PY
gate_refuses "$(gate "$REVIEWED_SHA" "$TMPROOT/sys.json")" "REFUSE verdict_absent $REVIEWED_SHA" \
  "A17 system notes ignored (no HOLD, no consent → verdict_absent)"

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
gate_refuses "$(gate "$REVIEWED_SHA" "$F")" "REFUSE verdict_absent $REVIEWED_SHA" \
  "B4 line-anchored 'Superseded: HOLD' withdraws the hold (absence fails closed)"
F=$(fixture "$(note 1 2026-11-24T10:00:00Z maya.phanes '## HOLD
[superseded]')")
gate_refuses "$(gate "$REVIEWED_SHA" "$F")" "REFUSE verdict_absent $REVIEWED_SHA" \
  "B4 whole-line '[superseded]' marker withdraws (absence fails closed)"
# B4c: withdrawn hold + a fresh explicit clear at the head proceeds.
F=$(fixture \
  "$(note 1 2026-11-24T10:00:00Z maya.phanes '## HOLD
Superseded: HOLD')" \
  "$(note 2 2026-11-24T11:00:00Z maya.phanes "Verdict: APPROVED at $REVIEWED_SHA")")
gate_allows "$(gate "$REVIEWED_SHA" "$F")" \
  "B4c withdrawn hold + fresh scoped APPROVED proceeds"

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
# merely happens to be skipped at the roster check), so consent is absent.
python3 - "$REPRO188" <<'PY' > "$TMPROOT/author-only.json"
import json, sys
notes = json.load(open(sys.argv[1]))
json.dump([n for n in notes if n["id"] == 125232], sys.stdout)
PY
gate_refuses "$(gate_author "$REVIEWED_SHA" daniel.phanes "$TMPROOT/author-only.json")" \
  "REFUSE verdict_absent $REVIEWED_SHA" \
  "A22 author status note alone produces no verdict record → verdict_absent"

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
gate_refuses "$(gate_author "$REVIEWED_SHA" daniel.phanes "$F")" \
  "REFUSE verdict_absent $REVIEWED_SHA" \
  "A29 MR author 'Verdict: no approval given' is exempted prose → no record → verdict_absent"
F=$(fixture "$(note 158 2026-11-24T10:00:00Z victor.phanes 'Verdict: no approval given')")
gate_refuses "$(gate_author "$REVIEWED_SHA" daniel.phanes "$F")" \
  'REFUSE verdict_unknown_reviewer 158 victor' \
  "A29b non-author 'Verdict: no approval given' still refuses"

# ────────────────────────────────────────────────────────────────────
print "\nPart A11b — #219: non-roster, non-author withheld-phrase prose is not a verdict record"

# The orion !307 shape (note 130054): a backend-fix author outside the
# reviewer roster and not the MR author posts ordinary technical commentary
# ending "No approval, merge, or state change performed." WITHHELD_PHRASE used
# to classify it HOLD and refuse verdict_unknown_reviewer, blocking the merge
# on prose that carries no consent. The #219 exemption mirrors #188 exactly:
# prose-only, and only for a note author who resolves, is NOT the MR author,
# and is off-roster (victor is the canonical non-roster non-author, A23/A24).

# N1 (AC1): non-roster non-author withheld-phrase prose + a roster PASS at
# head proceeds — no verdict record, no provenance refusal (live !307 shape).
F=$(fixture \
  "$(note 1700 2026-11-24T10:00:00Z victor.phanes 'Rebased and re-ran the suite. No approval, merge, or state change performed.')" \
  "$(note 1701 2026-11-24T11:00:00Z grace.phanes "Verdict: PASS at $REVIEWED_SHA")")
gate_allows "$(gate_author "$REVIEWED_SHA" daniel.phanes "$F")" \
  "N1 non-roster non-author withheld-phrase prose proceeds (no verdict record)"

# N2 (AC1b): the same prose note ALONE creates no record — consent is absent,
# so absence fails closed as verdict_absent, never as verdict_unknown_reviewer.
F=$(fixture "$(note 1702 2026-11-24T10:00:00Z victor.phanes 'Documentation refreshed. No approval given.')")
gate_refuses "$(gate_author "$REVIEWED_SHA" daniel.phanes "$F")" \
  "REFUSE verdict_absent $REVIEWED_SHA" \
  "N2 non-roster prose alone → verdict_absent (no record, no provenance refusal)"

# N3 (AC2): a non-roster non-author's leading-token line STILL refuses
# fail-closed — the exemption is prose-only.
F=$(fixture "$(note 1703 2026-11-24T10:00:00Z victor.phanes '## HOLD: regression in payout flow')")
gate_refuses "$(gate_author "$REVIEWED_SHA" daniel.phanes "$F")" \
  'REFUSE verdict_unknown_reviewer 1703 victor' \
  "N3 non-roster non-author leading-token HOLD still refuses"

# N4 (AC2b): a non-roster non-author's Verdict:-label token statement still
# refuses.
F=$(fixture "$(note 1704 2026-11-24T10:00:00Z victor.phanes 'Verdict: BLOCKED')")
gate_refuses "$(gate_author "$REVIEWED_SHA" daniel.phanes "$F")" \
  'REFUSE verdict_unknown_reviewer 1704 victor' \
  "N4 non-roster non-author 'Verdict: BLOCKED' still refuses"

# N5 (AC2c): the `Verdict:`-label path is NOT exempted for non-roster authors
# even when the label tail is withheld prose — an explicit verdict form stays
# strict (the A29b shape with --mr-author set).
F=$(fixture "$(note 1705 2026-11-24T10:00:00Z victor.phanes 'Verdict: no approval given')")
gate_refuses "$(gate_author "$REVIEWED_SHA" daniel.phanes "$F")" \
  'REFUSE verdict_unknown_reviewer 1705 victor' \
  "N5 non-roster non-author 'Verdict: no approval given' (label path) still refuses"

# N6 (AC3): a roster reviewer's withheld-phrase prose STILL withholds — no
# weakening for real reviewers (#222 prose-only-withhold cause preserved).
F=$(fixture "$(note 1706 2026-11-24T10:00:00Z grace.phanes 'Docs refreshed; no approval cast.')")
gate_refuses "$(gate_author "$REVIEWED_SHA" daniel.phanes "$F")" \
  'REFUSE verdict_prose_only_withhold 1706 grace' \
  "N6 roster reviewer withheld-phrase prose still refuses (prose-only-withhold)"

# N7 (AC3b): a roster reviewer's bare token still refuses as a verdict HOLD
# (scope-less binding rule preserved).
F=$(fixture "$(note 1707 2026-11-24T10:00:00Z grace.phanes '## HOLD')")
gate_refuses "$(gate_author "$REVIEWED_SHA" daniel.phanes "$F")" \
  'REFUSE verdict 1707 grace HOLD' \
  "N7 roster reviewer bare HOLD still refuses as verdict"

# N8 (AC1c, Emma #219 note 132318): the exemption spans the author's whole
# note set — an early withheld-phrase note plus a LATER clean technical note
# by the same non-roster author does not refuse (pre-fix the early note was an
# unmergeable tombstone with no rehabilitation path).
F=$(fixture \
  "$(note 1708 2026-11-24T10:00:00Z victor.phanes 'First pass done. No approval recorded.')" \
  "$(note 1709 2026-11-24T11:00:00Z victor.phanes 'Clean-up note: fixtures moved, suite green.')" \
  "$(note 1710 2026-11-24T12:00:00Z maya.phanes "Verdict: PASS at $REVIEWED_SHA")")
gate_allows "$(gate_author "$REVIEWED_SHA" daniel.phanes "$F")" \
  "N8 early prose + later clean note by same non-roster author proceeds"

# N9 (guard): without --mr-author the #219 exemption is inert — strict
# classification preserved (the N1 shape under `gate`, mirroring A21).
F=$(fixture "$(note 1711 2026-11-24T10:00:00Z victor.phanes 'No approval, merge, or state change performed.')")
gate_refuses "$(gate "$REVIEWED_SHA" "$F")" \
  'REFUSE verdict_unknown_reviewer 1711 victor' \
  "N9 #219 exemption inert without --mr-author (strict classification preserved)"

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

print "\nPart A13 — #209: verdict ABSENCE is a fail-closed condition"

# The reviewed head must carry a recognised clearing verdict from the roster.
# An empty/withdrawn/author-only/foreign-SHA history is missing evidence, not
# consent: refuse as verdict_absent naming the head, never PROCEED.

# A36: an EMPTY notes page (the !325 live shape: 0 approvals, 0 verdicts).
print -r -- '[]' > "$TMPROOT/empty-notes.json"
gate_refuses "$(gate "$REVIEWED_SHA" "$TMPROOT/empty-notes.json")" \
  "REFUSE verdict_absent $REVIEWED_SHA" \
  "A36 zero verdict notes refuse verdict_absent naming the head"

# A37: an only-author status history (the #188 exemption) creates no record.
F=$(fixture "$(note 500 2026-11-24T10:00:00Z daniel.phanes "Verification at exact head $REVIEWED_SHA: pipeline success. No approval or merge action taken.")")
gate_refuses "$(gate_author "$REVIEWED_SHA" daniel.phanes "$F")" \
  "REFUSE verdict_absent $REVIEWED_SHA" \
  "A37 only-author status prose leaves no verdict record → verdict_absent"

# A38: a clearing verdict scoped to a DIFFERENT SHA does not consent here.
F=$(fixture "$(note 501 2026-11-24T10:00:00Z grace.phanes "Verdict: APPROVED at $OLD_SHA")")
gate_refuses "$(gate "$REVIEWED_SHA" "$F")" "REFUSE verdict_absent $REVIEWED_SHA" \
  "A38 clear scoped to another head is not consent at this head (verdict_absent)"

# A39: ONE clearing verdict at the exact head proceeds (happy path, no regression).
F=$(fixture "$(note 502 2026-11-24T10:00:00Z grace.phanes "Verdict: PASS at exact head $REVIEWED_SHA")")
gate_allows "$(gate "$REVIEWED_SHA" "$F")" \
  "A39 a single clearing verdict at the exact head proceeds"

# A40: TWO independent clearing verdicts proceed.
F=$(fixture \
  "$(note 503 2026-11-24T10:00:00Z grace.phanes "Verdict: APPROVED at $REVIEWED_SHA")" \
  "$(note 504 2026-11-24T10:10:00Z felix.phanes "## PASS at $REVIEWED_SHA")")
gate_allows "$(gate "$REVIEWED_SHA" "$F")" \
  "A40 two independent clearing verdicts at the head proceed"

# A41: a CONTRADICTION refuses as the verdict itself, never as absence.
F=$(fixture \
  "$(note 505 2026-11-24T10:00:00Z grace.phanes '## PASS')" \
  "$(note 506 2026-11-24T10:10:00Z maya.phanes '## HOLD')")
gate_refuses "$(gate "$REVIEWED_SHA" "$F")" 'REFUSE verdict 506 maya HOLD' \
  "A41 contradictory HOLD alongside a clear still refuses as the verdict (unchanged)"

# A42: an AUTHORIZED conditional discharge is consent-bearing evidence (#174) and
# is NOT treated as absence.
F=$(fixture \
  "$(note 507 2026-11-24T10:00:00Z olivia.phanes '## CONDITIONAL: merge only after E2E evidence')" \
  "$(note 508 2026-11-24T11:00:00Z emma.phanes "AUTHORIZATION: clears olivia CONDITIONAL note 507 at $REVIEWED_SHA; discharge merge only after E2E evidence => E2E job 51 passed")")
gate_allows "$(gate "$REVIEWED_SHA" "$F")" \
  "A42 authorized CONDITIONAL discharge counts as consent (not verdict_absent)"

# A43: prose from a NON-roster author with no verdict token is still absence, not
# an unknown-reviewer refusal (no verdict statement was made).
F=$(fixture "$(note 509 2026-11-24T10:00:00Z victor.phanes 'Reviewed the diff; looks reasonable.')")
gate_refuses "$(gate "$REVIEWED_SHA" "$F")" "REFUSE verdict_absent $REVIEWED_SHA" \
  "A43 non-roster prose (no token) is absence, not unknown-reviewer"

# A44: an unscoped clear is consent at the reviewed head (no-scope = binds every
# head, the original #173 contract, unchanged by #209).
F=$(fixture "$(note 510 2026-11-24T10:00:00Z marcus.phanes '## APPROVED')")
gate_allows "$(gate "$OLD_SHA" "$F")" \
  "A44 unscoped clear is consent at the reviewed head (no-scope contract preserved)"

# A46 (#209 fix round, Marcus 132594): the rebase artifact emitted TWO
# `PROCEED` decision lines. The gate's decision stdout must carry EXACTLY ONE
# `PROCEED` line (CLEARING/SELF_VERDICT records may follow). Mutation-check:
# re-adding the duplicate print makes this count 2 and flips A46 to FAIL.
F=$(fixture "$(note 511 2026-11-24T10:00:00Z grace.phanes '## PASS')")
OUT46=$(gate "$REVIEWED_SHA" "$F")
proceed_lines=$(printf '%s\n' "$OUT46" | grep -c '^PROCEED$')
if [[ "$proceed_lines" -eq 1 && "$(printf '%s\n' "$OUT46" | sed -n '1p')" == 'PROCEED' ]]; then
  pass "A46 gate decision stdout is exactly one PROCEED line (no rebase duplicate)"
else
  fail "A46 expected exactly 1 PROCEED line, got $proceed_lines: [$OUT46]"
fi

# A45: a WITHDRAWN clearing verdict is not consent either — a retired PASS leaves
# the head without evidence (absence), it does not silently authorize.
F=$(fixture "$(note 511 2026-11-24T10:00:00Z grace.phanes '## PASS
Superseded: PASS retired, re-scoped after a new push')")
gate_refuses "$(gate "$REVIEWED_SHA" "$F")" "REFUSE verdict_absent $REVIEWED_SHA" \
  "A45 withdrawn clearing verdict is not consent (verdict_absent)"

# ────────────────────────────────────────────────────────────────────
print "\nPart A13 — #233: latest-state-per-author precedes the provenance refusal"

# The provenance refusal (`verdict_unknown_reviewer`) used to fire at collection
# time on ANY out-of-roster note carrying a verdict statement — even one whose
# §1.9.3 withdrawal was valid (orion !361 note 135411 + the withdrawn tombstone
# it left unmergeable). The gate now classifies the author's LATEST state first:
# a valid withdrawal (same-note, or a LATER note by the same author carrying the
# strict line-anchored negation-free marker) makes the verdict INERT for any
# author; only an ACTIVE out-of-roster verdict statement refuses on provenance.
# Grammar is unchanged: quoted/negated forms never withdraw, `Durable: yes` /
# `[durable]` still blocks withdrawal, and a later verdict note from the same
# author re-activates the classification (latest wins).

# A47 (a): a withdrawn out-of-roster verdict does NOT refuse on provenance —
# the verdict is inert, so with no other consent the head is verdict_absent.
F=$(fixture "$(note 601 2026-11-24T10:00:00Z sophia.phanes '## HOLD
Superseded: HOLD retired, out-of-roster statement')")
gate_refuses "$(gate "$REVIEWED_SHA" "$F")" "REFUSE verdict_absent $REVIEWED_SHA" \
  "A47 withdrawn out-of-roster verdict is inert (verdict_absent, no provenance refusal)"
# A47b (a): the same inertness lets the merge proceed on in-roster evidence.
F=$(fixture \
  "$(note 601 2026-11-24T10:00:00Z sophia.phanes '## HOLD
Superseded: HOLD retired, out-of-roster statement')" \
  "$(note 602 2026-11-24T11:00:00Z maya.phanes '## PASS')")
gate_allows "$(gate "$REVIEWED_SHA" "$F")" \
  "A47b withdrawn out-of-roster verdict + roster clear proceeds (no provenance refusal)"
# A47c (a, cross-note): a LATER note by the same out-of-roster author carrying a
# valid §1.9.3 marker retires the earlier verdict (latest-state-per-author).
F=$(fixture \
  "$(note 603 2026-11-24T10:00:00Z sophia.phanes "Verdict: PASS at $REVIEWED_SHA")" \
  "$(note 604 2026-11-24T11:00:00Z sophia.phanes 'Superseded: PASS')" \
  "$(note 605 2026-11-24T12:00:00Z maya.phanes '## PASS')")
gate_allows "$(gate "$REVIEWED_SHA" "$F")" \
  "A47c later out-of-roster withdrawal note retires the earlier verdict (proceeds)"

# A48 (b): an ACTIVE out-of-roster verdict still refuses fail-closed.
F=$(fixture "$(note 606 2026-11-24T10:00:00Z sophia.phanes '## HOLD')")
gate_refuses "$(gate "$REVIEWED_SHA" "$F")" 'REFUSE verdict_unknown_reviewer 606 sophia' \
  "A48 active out-of-roster verdict still refuses (fail closed)"
# A48b (b): the active out-of-roster PASS shape from orion !361 (a verdict note
# without any withdrawal) refuses on provenance exactly as before.
F=$(fixture "$(note 607 2026-11-24T10:00:00Z sophia.phanes "Verdict: PASS at $REVIEWED_SHA")" \
  "$(note 608 2026-11-24T11:00:00Z marcus.phanes "Verdict: PASS at $REVIEWED_SHA")")
gate_refuses "$(gate "$REVIEWED_SHA" "$F")" 'REFUSE verdict_unknown_reviewer 607 sophia' \
  "A48b active out-of-roster PASS alongside a roster PASS still refuses"

# A49 (c): quoted/negated withdrawal forms do NOT withdraw — the verdict stays
# active and refuses on provenance (grammar preserved; §1.9.3).
F=$(fixture "$(note 609 2026-11-24T10:00:00Z sophia.phanes '## HOLD
Superseded: rejected — this HOLD still stands')")
gate_refuses "$(gate "$REVIEWED_SHA" "$F")" 'REFUSE verdict_unknown_reviewer 609 sophia' \
  "A49 negated withdrawal marker does not withdraw (active verdict refuses)"
F=$(fixture "$(note 610 2026-11-24T10:00:00Z sophia.phanes '## HOLD
> Superseded: HOLD retired')")
gate_refuses "$(gate "$REVIEWED_SHA" "$F")" 'REFUSE verdict_unknown_reviewer 610 sophia' \
  "A49b blockquoted withdrawal marker does not withdraw (active verdict refuses)"
F=$(fixture "$(note 611 2026-11-24T10:00:00Z sophia.phanes '## HOLD
`Superseded: HOLD retired`')")
gate_refuses "$(gate "$REVIEWED_SHA" "$F")" 'REFUSE verdict_unknown_reviewer 611 sophia' \
  "A49c inline-code withdrawal marker does not withdraw (active verdict refuses)"
# A49d (c, cross-note): a negated LATER marker leaves the verdict active too.
F=$(fixture \
  "$(note 612 2026-11-24T10:00:00Z sophia.phanes '## HOLD')" \
  "$(note 613 2026-11-24T11:00:00Z sophia.phanes 'Superseded: rejected — this HOLD still stands')")
gate_refuses "$(gate "$REVIEWED_SHA" "$F")" 'REFUSE verdict_unknown_reviewer 612 sophia' \
  "A49d negated later marker does not withdraw (active verdict refuses)"
# A49e (c, cross-note): a LATER note by a DIFFERENT author never retires the
# verdict — the withdrawal must come from the verdict's own author.
F=$(fixture \
  "$(note 614 2026-11-24T10:00:00Z sophia.phanes '## HOLD')" \
  "$(note 615 2026-11-24T11:00:00Z maya.phanes 'Superseded: HOLD retired, re-scoped')")
gate_refuses "$(gate "$REVIEWED_SHA" "$F")" 'REFUSE verdict_unknown_reviewer 614 sophia' \
  "A49e a different author's withdrawal note never retires the verdict"

# A50 (d): a DURABLE out-of-roster verdict cannot be withdrawn by a superseded
# marker (same-note or cross-note) — it stays active and refuses (W6 preserved).
F=$(fixture "$(note 616 2026-11-24T10:00:00Z sophia.phanes '## HOLD
Durable: yes
Superseded: HOLD retired')")
gate_refuses "$(gate "$REVIEWED_SHA" "$F")" 'REFUSE verdict_unknown_reviewer 616 sophia' \
  "A50 durable out-of-roster verdict ignores same-note superseded marker"
F=$(fixture \
  "$(note 617 2026-11-24T10:00:00Z sophia.phanes '## HOLD
Durable: yes')" \
  "$(note 618 2026-11-24T11:00:00Z sophia.phanes 'Superseded: HOLD retired')")
gate_refuses "$(gate "$REVIEWED_SHA" "$F")" 'REFUSE verdict_unknown_reviewer 617 sophia' \
  "A50b durable out-of-roster verdict ignores a later superseded marker"

# A51 (e): a re-posted verdict by the same out-of-roster author re-activates the
# provenance refusal — withdrawal inertness does not survive a new statement.
F=$(fixture \
  "$(note 619 2026-11-24T10:00:00Z sophia.phanes '## HOLD
Superseded: HOLD retired')" \
  "$(note 620 2026-11-24T11:00:00Z sophia.phanes '## PASS')")
gate_refuses "$(gate "$REVIEWED_SHA" "$F")" 'REFUSE verdict_unknown_reviewer 620 sophia' \
  "A51 re-posted out-of-roster verdict re-activates the provenance refusal"
# A51b (e, cross-note shape): withdrawal note, then a fresh verdict note.
F=$(fixture \
  "$(note 621 2026-11-24T10:00:00Z sophia.phanes '## HOLD')" \
  "$(note 622 2026-11-24T11:00:00Z sophia.phanes 'Superseded: HOLD retired')" \
  "$(note 623 2026-11-24T12:00:00Z sophia.phanes '## PASS')")
gate_refuses "$(gate "$REVIEWED_SHA" "$F")" 'REFUSE verdict_unknown_reviewer 623 sophia' \
  "A51b re-posted verdict after a later withdrawal re-activates the refusal"

# A52 (f): in-roster regression — the same withdrawal shapes keep their
# pre-#233 behavior byte-for-byte (consent accounting, absence refusals).
F=$(fixture "$(note 624 2026-11-24T10:00:00Z maya.phanes '## HOLD
Superseded: HOLD retired')")
gate_refuses "$(gate "$REVIEWED_SHA" "$F")" "REFUSE verdict_absent $REVIEWED_SHA" \
  "A52f in-roster withdrawn HOLD still lands on verdict_absent (unchanged)"
F=$(fixture \
  "$(note 625 2026-11-24T10:00:00Z maya.phanes '## HOLD
Superseded: HOLD retired')" \
  "$(note 626 2026-11-24T11:00:00Z grace.phanes '## PASS')")
gate_allows "$(gate "$REVIEWED_SHA" "$F")" \
  "A52f in-roster withdrawn HOLD + roster clear proceeds (A16b unchanged)"
F=$(fixture "$(note 627 2026-11-24T10:00:00Z maya.phanes '## HOLD
Durable: yes
Superseded: HOLD retired')")
gate_refuses "$(gate "$REVIEWED_SHA" "$F")" 'REFUSE verdict 627 maya HOLD' \
  "A52f in-roster durable HOLD ignores the superseded marker (A18 unchanged)"
# A52f: a withdrawn out-of-roster verdict is never consent — only the roster
# clearing verdict satisfies the absence check (#209 preserved).
F=$(fixture "$(note 628 2026-11-24T10:00:00Z sophia.phanes '## PASS
Superseded: PASS retired, out-of-roster statement')")
gate_refuses "$(gate "$REVIEWED_SHA" "$F")" "REFUSE verdict_absent $REVIEWED_SHA" \
  "A52f withdrawn out-of-roster PASS supplies no consent (verdict_absent)"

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
    */repository/files/.gitlab-ci.yml/raw*)
      # #265: the security-path classifier fetches the NEW CI file at the
      # reviewed head. Served from $ci_new_fixture (empty => non-200, so the
      # classifier fires conservatively).
      if [[ -n "${ci_new_fixture:-}" && -f "$ci_new_fixture" ]]; then
        _API_STATUS=200
        _API_RESPONSE="$(<"$ci_new_fixture")"
      else
        _API_STATUS=404
        _API_RESPONSE='{"message":"404 file not found"}'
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

# B2 (#209): an EMPTY verdict slate refuses before the PUT — consent is absent.
notes_fixture="$TMPROOT/none.json"
notes_page2=""; notes_full=0
merge_run emma --sha "$REVIEWED_SHA"
merge_calls="$(awk '{printf "%s%s", (NR>1?" ":""), $0} END{print ""}' "$MERGE_CALL_LOG")"
if [[ $RC -ne 0 && "$OUT" == *'NO recognised clearing verdict at the reviewed SHA '"$REVIEWED_SHA"* && "$OUT" == *'verdict_absent'* ]] &&
   [[ "$merge_calls" == "GET:/projects/oelite%2Ftest%2Fproject/merge_requests/999 GET:/projects/oelite%2Ftest%2Fproject/merge_requests/999/approvals GET:/projects/oelite%2Ftest%2Fproject/merge_requests/999/changes GET:/projects/oelite%2Ftest%2Fproject/merge_requests/999/notes?per_page=100&page=1&sort=asc&order_by=created_at" ]] &&
   [[ "$merge_calls" != *'PUT:'* ]]; then
  pass "B2 empty verdict slate refuses verdict_absent before the merge PUT (#209)"
else
  fail "B2 empty slate got rc=$RC calls=$merge_calls out=$OUT"
fi

# B2a (#209): a clear verdict slate is still evaluated and proceeds.
notes_fixture=$(fixture "$(note 96 2026-11-24T10:00:00Z grace.phanes '## PASS')")
notes_page2=""; notes_full=0
merge_run emma --sha "$REVIEWED_SHA"
if [[ $RC -eq 0 && "$OUT" == *'[OK] MR !999 merged by emma'* ]] && grep -q 'PUT:' "$MERGE_CALL_LOG" && grep -q 'notes?per_page=100&page=1' "$MERGE_CALL_LOG"; then
  pass "B2a unflagged clear verdict slate is evaluated and proceeds"
else
  fail "B2a unflagged clear slate got rc=$RC out=$OUT"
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
# invocation evaluates the notes and proceeds to the merge PUT (consent supplied
# by a roster clear at the exact head, per #209). This proves the block is bound
# to the exact head, not merely to flag omission.
notes_fixture=$(fixture \
  "$(note 94 2026-11-24T10:00:00Z marcus.phanes "## HOLD at $OLD_SHA")" \
  "$(note 95 2026-11-24T11:00:00Z grace.phanes '## PASS')")
notes_page2=""; notes_full=0
merge_run emma --sha "$REVIEWED_SHA"
if [[ $RC -eq 0 && "$OUT" == *'[OK] MR !999 merged by emma'* ]] &&
   grep -q 'notes?per_page=100&page=1' "$MERGE_CALL_LOG" &&
   grep -q 'PUT:/projects/oelite%2Ftest%2Fproject/merge_requests/999/merge' "$MERGE_CALL_LOG"; then
  pass "B2c unflagged older-head HOLD does not bind: evaluation ran, merge proceeds"
else
  fail "B2c got rc=$RC out=$OUT calls=$(cat "$MERGE_CALL_LOG")"
fi

# B2d (#209): the older-head HOLD alone leaves the head without consent — the
# unflagged invocation still refuses verdict_absent (evaluation ran, no PUT).
notes_fixture=$(fixture "$(note 94 2026-11-24T10:00:00Z marcus.phanes "## HOLD at $OLD_SHA")")
notes_page2=""; notes_full=0
merge_run emma --sha "$REVIEWED_SHA"
if [[ $RC -ne 0 && "$OUT" == *'NO recognised clearing verdict'* ]] && ! grep -q 'PUT:' "$MERGE_CALL_LOG"; then
  pass "B2d unflagged older-head HOLD alone refuses verdict_absent (no PUT)"
else
  fail "B2d got rc=$RC out=$OUT calls=$(cat "$MERGE_CALL_LOG")"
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
notes_fixture=$(fixture "$(note 99 2026-11-24T10:00:00Z grace.phanes '## PASS')")
notes_page2=""; notes_full=0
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

# B9b (#194 decision 8): the bound hit is UNKNOWN evidence, never a partial
# decision — exactly 10 pages are read (the cap), the gate refuses fail-closed
# naming the bound, and the merge PUT is never sent.
notes_fixture="$TMPROOT/none.json"; notes_page2=""
notes_full=1
merge_run emma --sha "$REVIEWED_SHA" --verdict-gate
notes_full=0
if [[ $RC -ne 0 && "$OUT" == *'cannot be evaluated (fail closed)'* ]] &&
   [[ "$(grep -c 'notes?per_page=100&page=' "$MERGE_CALL_LOG")" -eq 10 ]] &&
   ! grep -qE 'notes\?per_page=100&page=11' "$MERGE_CALL_LOG" &&
   ! grep -q 'PUT:' "$MERGE_CALL_LOG"; then
  pass "B9b (#194 d8) overflow at the gate = unknown evidence: 10-page cap honoured, fail-closed, no PUT"
else
  fail "B9b got rc=$RC pages=$(grep -c 'notes?per_page=100&page=' "$MERGE_CALL_LOG") out=$OUT"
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

# B18b (#233): a WITHDRAWN out-of-roster verdict no longer refuses end-to-end —
# the verdict is inert, the roster clear carries consent, and the merge PUT is
# sent (latest-state precedes the provenance refusal). The default notes slate
# (api_get) carries the roster grace PASS at the reviewed head.
notes_fixture=$(fixture \
  "$(note 162 2026-11-25T01:10:00Z sophia.phanes '## HOLD
Superseded: HOLD retired, out-of-roster statement')" \
  "$(note 163 2026-11-25T01:20:00Z grace.phanes "Verdict: PASS at $REVIEWED_SHA")")
notes_page2=""; notes_full=0
merge_run emma --sha "$REVIEWED_SHA"
if [[ $RC -eq 0 && "$OUT" == *'[OK] MR !999 merged by emma'* ]] &&
   grep -q 'PUT:/projects/oelite%2Ftest%2Fproject/merge_requests/999/merge' "$MERGE_CALL_LOG"; then
  pass "B18b withdrawn out-of-roster verdict does not block the merge PUT"
else
  fail "B18b got rc=$RC out=$OUT"
fi

# B18c (#219): the orion !307 shape end-to-end — a NON-roster, non-MR-author
# technical note whose ONLY verdict property is withheld-phrase prose ("No
# approval, merge, or state change performed.") creates no verdict record, so
# the roster PASS carries consent and the merge PUT is sent. Pre-fix this
# refused verdict_unknown_reviewer before any PUT.
notes_fixture=$(fixture \
  "$(note 1712 2026-11-25T01:00:00Z victor.phanes 'Rebased, re-ran the suite. No approval, merge, or state change performed.')" \
  "$(note 1713 2026-11-25T01:20:00Z grace.phanes "Verdict: PASS at $REVIEWED_SHA")")
notes_page2=""; notes_full=0
merge_run emma --sha "$REVIEWED_SHA"
if [[ $RC -eq 0 && "$OUT" == *'[OK] MR !999 merged by emma'* ]] &&
   grep -q 'PUT:/projects/oelite%2Ftest%2Fproject/merge_requests/999/merge' "$MERGE_CALL_LOG"; then
  pass "B18c (#219) non-roster non-author withheld-phrase prose does not block the merge PUT"
else
  fail "B18c got rc=$RC out=$OUT"
fi

# B18d (#219): a non-roster non-author's EXPLICIT verdict still refuses
# end-to-end (the exemption is prose-only; mirrors B17 with the label form).
notes_fixture=$(fixture "$(note 1714 2026-11-25T01:00:00Z victor.phanes 'Verdict: BLOCKED')")
notes_page2=""; notes_full=0
merge_run emma --sha "$REVIEWED_SHA"
if [[ $RC -ne 0 && "$OUT" == *'outside the reviewer roster (note 1714, author victor)'* ]] && ! grep -q 'PUT:' "$MERGE_CALL_LOG"; then
  pass "B18d non-roster non-author 'Verdict: BLOCKED' still refuses before the merge PUT"
else
  fail "B18d got rc=$RC out=$OUT"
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

print "\nPart B3b — #209: verdict-absence at the command level (stubbed transport)"

# B21: two independent roster clears at the exact head → merge PUT sent.
notes_fixture=$(fixture \
  "$(note 220 2026-11-24T10:00:00Z grace.phanes "Verdict: APPROVED at $REVIEWED_SHA")" \
  "$(note 221 2026-11-24T10:10:00Z maya.phanes "## PASS at $REVIEWED_SHA")")
notes_page2=""; notes_full=0
merge_run emma --sha "$REVIEWED_SHA"
if [[ $RC -eq 0 && "$OUT" == *'[OK] MR !999 merged by emma'* ]] &&
   grep -q 'PUT:/projects/oelite%2Ftest%2Fproject/merge_requests/999/merge' "$MERGE_CALL_LOG"; then
  pass "B21 two roster clears at the exact head merge end-to-end"
else
  fail "B21 got rc=$RC out=$OUT calls=$(cat "$MERGE_CALL_LOG")"
fi

# B22: only-author status notes (MR author daniel, #188-exempt prose) →
# verdict_absent before the PUT: the exemption creates no consent record.
notes_fixture=$(fixture "$(note 222 2026-11-24T10:00:00Z daniel.phanes "Verification at exact head $REVIEWED_SHA: pipeline success. No approval or merge action taken.")")
notes_page2=""; notes_full=0
merge_run emma --sha "$REVIEWED_SHA"
if [[ $RC -ne 0 && "$OUT" == *"NO recognised clearing verdict at the reviewed SHA $REVIEWED_SHA"* ]] &&
   ! grep -q 'PUT:' "$MERGE_CALL_LOG"; then
  pass "B22 only-author status notes refuse verdict_absent before the merge PUT"
else
  fail "B22 got rc=$RC out=$OUT calls=$(cat "$MERGE_CALL_LOG")"
fi

# B23: a clearing verdict scoped to a DIFFERENT head is not consent here.
notes_fixture=$(fixture "$(note 223 2026-11-24T10:00:00Z grace.phanes "Verdict: APPROVED at $OLD_SHA")")
notes_page2=""; notes_full=0
merge_run emma --sha "$REVIEWED_SHA"
if [[ $RC -ne 0 && "$OUT" == *'NO recognised clearing verdict'* ]] && ! grep -q 'PUT:' "$MERGE_CALL_LOG"; then
  pass "B23 foreign-SHA scoped clear alone refuses verdict_absent (no PUT)"
else
  fail "B23 got rc=$RC out=$OUT calls=$(cat "$MERGE_CALL_LOG")"
fi

# B24: --verdict-gate cannot bypass the absence refusal (compatibility no-op).
notes_fixture="$TMPROOT/none.json"; notes_page2=""; notes_full=0
merge_run emma --sha "$REVIEWED_SHA" --verdict-gate
if [[ $RC -ne 0 && "$OUT" == *'NO recognised clearing verdict'* ]] && ! grep -q 'PUT:' "$MERGE_CALL_LOG"; then
  pass "B24 --verdict-gate (no-op flag) cannot bypass the absence refusal"
else
  fail "B24 got rc=$RC out=$OUT calls=$(cat "$MERGE_CALL_LOG")"
fi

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
gate_refuses "$(gate "$REVIEWED_SHA" "$F")" 'REFUSE verdict_prose_only_withhold 222 grace' \
  "B26 #190b lead withhold phrase unchanged (withholds; #222 names prose-only cause)"

# B29 (#253): WITHHELD_PHRASE must be a CONSENT phrase, not the bare descriptive
# participle. Ordinary re-review prose ("Delta from the withheld head <sha>")
# used to open a HOLD record (verdict_prose_only_withhold) and made the note
# verdict_ambiguous alongside a real PASS line — two lost re-review rounds
# (Maya note 140878, Olivia note 140782). It must now create NO record.
F=$(fixture "$(note 2531 2026-12-04T10:00:00Z grace.phanes 'Delta from the withheld head 82d6e1d8 is mechanical only.')")
gate_refuses "$(gate "$REVIEWED_SHA" "$F")" "REFUSE verdict_absent $REVIEWED_SHA" \
  "B29 #253 descriptive 'withheld' creates no withhold record (absence, not HOLD)"
# ... and the AC5 shape: descriptive 'withheld' in the body plus a final bare,
# scoped PASS line must classify PASS, never verdict_ambiguous.
F=$(fixture "$(note 2532 2026-12-04T10:01:00Z grace.phanes "## Re-review round 2

Delta from the withheld head 82d6e1d8 evaluated; the delta is mechanical only.

Verdict: PASS at $REVIEWED_SHA")")
OUT29B=$(gate "$REVIEWED_SHA" "$F")
if [[ "$OUT29B" == PROCEED*CLEARING*PASS* ]]; then
  pass "B29b #253 descriptive 'withheld' + final scoped PASS classifies PASS (not ambiguous)"
else
  fail "B29b #253 got: $OUT29B"
fi
# Fail-closed guards: a GENUINE consent-withholding phrase still withholds.
F=$(fixture "$(note 2533 2026-12-04T10:02:00Z grace.phanes "Approval withheld at $REVIEWED_SHA")")
gate_refuses "$(gate "$REVIEWED_SHA" "$F")" 'REFUSE verdict_prose_only_withhold 2533 grace' \
  "B29c #253 'Approval withheld at <sha>' still withholds"
F=$(fixture "$(note 2534 2026-12-04T10:03:00Z grace.phanes 'verdict is withheld')")
gate_refuses "$(gate "$REVIEWED_SHA" "$F")" 'REFUSE verdict_prose_only_withhold 2534 grace' \
  "B29d #253 'verdict is withheld' still withholds"
# The negated forms are unchanged (#253 scope is 'withheld' only).
for neg_form in 'No approval cast at this head.' 'This head is not approved.' 'Merging without approval is not sanctioned.'; do
  F=$(fixture "$(note 2535 2026-12-04T10:04:00Z grace.phanes "$neg_form")")
  gate_refuses "$(gate "$REVIEWED_SHA" "$F")" 'REFUSE verdict_prose_only_withhold 2535 grace' \
    "B29e #253 negated form [$neg_form] still withholds"
done

# B32 (#291, BUG-253-FU): the #253 narrowing OVERSHOT. It required the consent
# noun IMMEDIATELY before "withheld" (only optional is/was), so genuine
# retractions that interpose an adverb, auxiliary, progressive, active voice or
# a colon/comma stopped matching. In isolation they merely fell through to
# verdict_absent (still fail-closed); the live defect is the PAIRED case — with
# a clearing record already in force, an inert retraction does NOT displace it,
# so a reviewer's withdrawn consent is silently ignored and the merge PROCEEDS.
# EVERY case below therefore PAIRS the retraction with a prior scoped clear from
# the same reviewer at the same head: the assertion is that the withhold record
# displaces the clear (REFUSE), which is only observable in the paired shape.
#
# Falsifiability control FIRST (B32-pair-control): a paired note carrying NO
# verdict vocabulary is inert and must NOT displace the clear, so a suite that
# reported REFUSE for everything could not pass this case.
F=$(fixture \
  "$(note 2910 2026-12-04T10:00:00Z grace.phanes "Verdict: PASS at $REVIEWED_SHA")" \
  "$(note 2911 2026-12-04T11:00:00Z grace.phanes 'Rebased onto develop and re-ran the suite; no code change.')")
gate_allows "$(gate "$REVIEWED_SHA" "$F")" \
  "B32-pair-control #291 inert paired note does not displace the prior clear (pairing is observable)"

# AC1-AC7 + AC10: each retraction shape, PAIRED with a prior clear in force,
# must produce a withhold record that displaces that clear.
B32_PAIRS=(
  "approval remains withheld|AC1 adverb/copula 'remains'"
  "approval has been withheld|AC2 auxiliary perfect 'has been'"
  "approval is being withheld|AC3 progressive 'is being'"
  "I withheld approval|AC4 active voice with pronominal subject"
  "withheld: approval|AC5 colon label form"
  "consent remains withheld|AC6 retention adverb on the consent object"
  "approval withheld at $REVIEWED_SHA|AC10 'approval withheld at <sha>'"
)
b32_id=2920
for b32_pair in "${B32_PAIRS[@]}"; do
  b32_form="${b32_pair%%|*}"
  b32_label="${b32_pair#*|}"
  b32_id=$((b32_id + 2))
  F=$(fixture \
    "$(note $((b32_id - 1)) 2026-12-04T10:00:00Z grace.phanes "Verdict: PASS at $REVIEWED_SHA")" \
    "$(note $b32_id 2026-12-04T11:00:00Z grace.phanes "$b32_form")")
  gate_refuses "$(gate "$REVIEWED_SHA" "$F")" \
    "REFUSE verdict_prose_only_withhold $b32_id grace" \
    "B32 #291 [$b32_form] displaces the prior clear ($b32_label)"
done

# B32-standalone (#291 AC7, Emma ruling): a bare retention-adverb statement
# ("still withheld") carries no consent object, so the co-occurrence rule alone
# leaves it inert. AC7 requires it to WITHDRAW when a prior scoped clear is in
# force, so WITHHELD_PHRASE carries a THIRD, statement-anchored alternative that
# matches the adverb + "withheld" only when it starts (^) and ends ($) the line.
# PAIRED: it must displace the earlier clear. Alone: it must withhold (fail closed).
F=$(fixture \
  "$(note 2960 2026-12-04T10:00:00Z grace.phanes "Verdict: PASS at $REVIEWED_SHA")" \
  "$(note 2961 2026-12-04T11:00:00Z grace.phanes 'still withheld')")
gate_refuses "$(gate "$REVIEWED_SHA" "$F")" 'REFUSE verdict_prose_only_withhold 2961 grace' \
  "B32-standalone #291 AC7 bare 'still withheld' displaces the prior clear"
F=$(fixture "$(note 2962 2026-12-04T11:00:00Z grace.phanes 'still withheld')")
gate_refuses "$(gate "$REVIEWED_SHA" "$F")" 'REFUSE verdict_prose_only_withhold 2962 grace' \
  "B32-standalone-alone #291 AC7 bare 'still withheld' alone withholds (fail closed)"

# B32-preserve (#253 guard, PAIRED): the descriptive participle in ordinary
# re-review prose must still create NO record — so it must NOT displace the
# prior clear either. This is the regression the narrowing was introduced for.
F=$(fixture \
  "$(note 2950 2026-12-04T10:00:00Z grace.phanes "Verdict: PASS at $REVIEWED_SHA")" \
  "$(note 2951 2026-12-04T11:00:00Z grace.phanes 'Delta from the withheld head 82d6e1d8 is mechanical only.')")
gate_allows "$(gate "$REVIEWED_SHA" "$F")" \
  "B32-preserve #253 paired descriptive 'withheld head' creates no record (clear survives)"
F=$(fixture \
  "$(note 2952 2026-12-04T10:00:00Z grace.phanes "Verdict: PASS at $REVIEWED_SHA")" \
  "$(note 2953 2026-12-04T11:00:00Z grace.phanes 'The withheld approval (note 11) is still the governing state; the diff at the head is unchanged.')")
gate_refuses "$(gate "$REVIEWED_SHA" "$F")" 'REFUSE verdict_prose_only_withhold 2953 grace' \
  "B32-preserve-b #291 'the withheld approval' now matches (consent object + withhold word) and displaces the clear"
# The same prose WITH a final bare scoped clear re-establishes consent (clear survives).
F=$(fixture \
  "$(note 2954 2026-12-04T10:00:00Z grace.phanes "Verdict: PASS at $REVIEWED_SHA")" \
  "$(note 2955 2026-12-04T11:00:00Z grace.phanes "The withheld approval (note 11) is still the governing state; the diff at the head is unchanged.

Verdict: PASS at $REVIEWED_SHA")")
gate_allows "$(gate "$REVIEWED_SHA" "$F")" \
  "B32-preserve-b-clear #291 'the withheld approval' prose + final bare scoped PASS (clear survives)"

# B32-closing (AC9, PAIRED): "Fixes #123" is closing-keyword vocabulary, not
# consent vocabulary — it creates no withhold record and leaves the clear in
# force. The closing-keyword gate itself is unaffected (test_scan_closing_keywords.py).
F=$(fixture \
  "$(note 2954 2026-12-04T10:00:00Z grace.phanes "Verdict: PASS at $REVIEWED_SHA")" \
  "$(note 2955 2026-12-04T11:00:00Z grace.phanes 'Fixes #123')")
gate_allows "$(gate "$REVIEWED_SHA" "$F")" \
  "B32-closing #291 paired 'Fixes #123' is not withheld prose (clear survives; scanner unaffected)"

# B32-alone: the retraction shapes still withhold with NO prior clear — the
# isolation shape stays fail-closed (it must not depend on a paired clear).
F=$(fixture "$(note 2960 2026-12-04T10:00:00Z grace.phanes 'consent remains withheld')")
gate_refuses "$(gate "$REVIEWED_SHA" "$F")" 'REFUSE verdict_prose_only_withhold 2960 grace' \
  "B32-alone #291 retraction withholds with no prior clear (fail-closed)"

# B47 (Defect 1, Maya !291 note 160562, PAIRED): the merged #253 set and the
# first #291 set both omitted common retention verbs, so genuine retractions
# using stands/stayed/continues were INERT — paired with an earlier scoped clear
# at the same head they classified PROCEED (a real retraction silently ignored,
# merge allowed). Each is PAIRED with the prior clear so the fail-open defect is
# observable: the withhold must displace the clear.
B47_PAIRS=(
  "approval stands withheld|stands"
  "approval stood withheld|stood"
  "approval stayed withheld|stayed"
  "approval stays withheld|stays"
  "approval continues to be withheld|continues to be"
  "approval continued to be withheld|continued to be"
  "approval keeps being withheld|keeps being"
  "approval kept being withheld|kept being"
  "consent persists withheld|persists"
)
b47_id=2980
for b47_pair in "${B47_PAIRS[@]}"; do
  b47_form="${b47_pair%%|*}"
  b47_label="${b47_pair#*|}"
  b47_id=$((b47_id + 2))
  F=$(fixture \
    "$(note $((b47_id - 1)) 2026-12-04T10:00:00Z grace.phanes "Verdict: PASS at $REVIEWED_SHA")" \
    "$(note $b47_id 2026-12-04T11:00:00Z grace.phanes "$b47_form")")
  gate_refuses "$(gate "$REVIEWED_SHA" "$F")" \
    "REFUSE verdict_prose_only_withhold $b47_id grace" \
    "B47 D1 #291 [$b47_form] displaces the prior clear (retention verb: $b47_label)"
done

# B48 (Defect 2, Maya !291 note 160562, PAIRED): shape 4 used to be the only
# shape with no consent-object anchor, guarded by a fixed noun blocklist. Any
# descriptive object outside that list matched, so a reviewer note that merely
# referenced material retained from an earlier round PLUS a final scoped clear
# line classified verdict_ambiguous and was REFUSED — the lost-review-round
# symptom #253 fixed. These cases pair the descriptive sentence with a real
# scoped clear and require PROCEED (the clear survives). Each noun below was
# chosen to sit OUTSIDE the old blocklist (from/under/report/embargo/round).
B48_PROSE=(
  "Evidence still withheld from the previous review round is not re-examined here."
  "The artifacts still withheld under the embargo are out of scope for this round."
  "Screenshots currently withheld from the public report are tracked separately."
  "Still withheld from the previous round are the evidence bundles."
  "Retainers still withheld for the next audit cycle."
)
b48_id=3010
for b48_prose in "${B48_PROSE[@]}"; do
  b48_id=$((b48_id + 2))
  F=$(fixture \
    "$(note $((b48_id - 1)) 2026-12-04T10:00:00Z grace.phanes "Verdict: PASS at $REVIEWED_SHA")" \
    "$(note $b48_id 2026-12-04T11:00:00Z grace.phanes "$b48_prose

Verdict: PASS at $REVIEWED_SHA")")
  gate_allows "$(gate "$REVIEWED_SHA" "$F")" \
    "B48 D2 #291 descriptive-retention prose stays inert (clear survives) [$b48_prose]"
done
# B48-inert-alone: the same descriptive sentences with NO clear must be
# verdict_absent, never a withhold record (shape 4 must not match prose at all).
F=$(fixture "$(note 3030 2026-12-04T10:00:00Z grace.phanes 'Evidence still withheld from the previous review round is not re-examined here.')")
gate_refuses "$(gate "$REVIEWED_SHA" "$F")" "REFUSE verdict_absent $REVIEWED_SHA" \
  "B48-inert-alone #291 descriptive-retention prose creates no withhold record"
# B48-standalone (#291 AC7, Emma ruling — supersedes the iteration-4 form): the
# statement-anchored third alternative in WITHHELD_PHRASE makes a bare
# retention-adverb statement a retraction in its own right, even though it names
# no consent object. Alone it WITHHOLDS (fail closed); paired with a prior scoped
# clear it DISPLACES it. The anchoring is what keeps the #253 over-match out —
# see B50-guard, where the same words mid-sentence stay inert.
F=$(fixture "$(note 3031 2026-12-04T10:00:00Z grace.phanes 'Still withheld.')")
gate_refuses "$(gate "$REVIEWED_SHA" "$F")" 'REFUSE verdict_prose_only_withhold 3031 grace' \
  "B48-standalone #291 AC7 'Still withheld.' withholds alone"
F=$(fixture "$(note 3032 2026-12-04T10:00:00Z grace.phanes 'still withheld pending the security addendum')")
gate_refuses "$(gate "$REVIEWED_SHA" "$F")" 'REFUSE verdict_prose_only_withhold 3032 grace' \
  "B48-standalone-b #291 AC7 'still withheld pending …' withholds alone (anchor + pending tail)"
F=$(fixture \
  "$(note 3033 2026-12-04T10:00:00Z grace.phanes "Verdict: PASS at $REVIEWED_SHA")" \
  "$(note 3034 2026-12-04T11:00:00Z grace.phanes 'Still withheld.')")
gate_refuses "$(gate "$REVIEWED_SHA" "$F")" 'REFUSE verdict_prose_only_withhold 3034 grace' \
  "B48-standalone-paired #291 AC7 'Still withheld.' displaces the prior clear"

# B50 (#291 AC7, Emma ruling): every retention-adverb form, PAIRED with a prior
# scoped clear at the same head. Withdrawal must be observable — the clear must
# NOT survive. These are the forms the statement-anchored third alternative is
# specifically responsible for, since none of them names a consent object.
B50_BARE=(
  'still withheld'
  'Still withheld.'
  "still withheld at $REVIEWED_SHA"
  'currently withheld'
  'now withheld'
  'presently withheld'
)
b50_id=3200
for b50 in "${B50_BARE[@]}"; do
  b50_id=$((b50_id + 2))
  F=$(fixture \
    "$(note $((b50_id - 1)) 2026-12-04T10:00:00Z grace.phanes "Verdict: PASS at $REVIEWED_SHA")" \
    "$(note $b50_id 2026-12-04T11:00:00Z grace.phanes "$b50")")
  gate_refuses "$(gate "$REVIEWED_SHA" "$F")" \
    "REFUSE verdict_prose_only_withhold $b50_id grace" \
    "B50 AC7 bare [$b50] displaces the prior clear"
done
# B50-guard (#253 over-match guard): the same words mid-sentence are descriptive
# prose, not a statement — the line starts with "Material", not the adverb — and
# there is no consent anchor. No record; a final bare scoped clear survives.
F=$(fixture \
  "$(note 3240 2026-12-04T10:00:00Z grace.phanes "Verdict: PASS at $REVIEWED_SHA")" \
  "$(note 3241 2026-12-04T11:00:00Z grace.phanes "Material from the earlier round is still withheld pending archive.

Verdict: PASS at $REVIEWED_SHA")")
gate_allows "$(gate "$REVIEWED_SHA" "$F")" \
  "B50-guard mid-sentence 'still withheld' is not a statement; clear survives"
# B50-guard-alone: the same mid-sentence prose with NO clear creates no record
# (it must not become a withhold merely because the words appear).
F=$(fixture "$(note 3242 2026-12-04T11:00:00Z grace.phanes 'Material from the earlier round is still withheld pending archive.')")
gate_refuses "$(gate "$REVIEWED_SHA" "$F")" "REFUSE verdict_absent $REVIEWED_SHA" \
  "B50-guard-alone mid-sentence 'still withheld' creates no withhold record"
# B50-253: the documented #253 originals stay inert even with the anchor active.
F=$(fixture \
  "$(note 3250 2026-12-04T10:00:00Z grace.phanes "Verdict: PASS at $REVIEWED_SHA")" \
  "$(note 3251 2026-12-04T11:00:00Z grace.phanes 'Delta from the withheld head 82d6e1d8 is mechanical only.')")
gate_allows "$(gate "$REVIEWED_SHA" "$F")" \
  "B50-253 'Delta from the withheld head' creates no record; clear survives"
F=$(fixture \
  "$(note 3252 2026-12-04T10:00:00Z grace.phanes "Verdict: PASS at $REVIEWED_SHA")" \
  "$(note 3253 2026-12-04T11:00:00Z grace.phanes 'the diff was withheld pending archive review.')")
gate_allows "$(gate "$REVIEWED_SHA" "$F")" \
  "B50-253b 'the diff was withheld' creates no record; clear survives"

# B49 (iteration-4 structural rule, Marcus !291 ruling): PAIRED matrix. Every
# retraction below is paired with a PRIOR scoped clear by the same reviewer at
# the same head, so the fail-open defect is observable: withdrawn consent must
# displace the clear (REFUSE). The co-occurrence rule requires BOTH a consent
# object and a withhold word on one non-fenced line; the final-line bare scoped
# clear is the SOLE re-establishment of consent.
#
# Part 1 — Maya's 15 fail-open probes from note 160640, verbatim. Each MUST
# REFUSE and displace the prior clear (15/15 required).
B49_PROBES=(
  "approval shall remain withheld"
  "approval will stay withheld"
  "approval must remain withheld"
  "approval is retained as withheld"
  "approval explicitly withheld"
  "approval remains formally withheld"
  "the approval hereby stands withheld"
  "I continue to withhold approval"
  "we are withholding approval"
  "approval is deliberately withheld"
  "approval has not been lifted but is withheld"
  "approval is both formally and explicitly withheld"
  "consent must be withheld"
  "the verdict is intentionally being withheld"
  "sign-off is hereby withheld"
)
b49_id=3050
for b49_probe in "${B49_PROBES[@]}"; do
  b49_id=$((b49_id + 2))
  F=$(fixture \
    "$(note $((b49_id - 1)) 2026-12-04T10:00:00Z grace.phanes "Verdict: PASS at $REVIEWED_SHA")" \
    "$(note $b49_id 2026-12-04T11:00:00Z grace.phanes "$b49_probe")")
  gate_refuses "$(gate "$REVIEWED_SHA" "$F")" \
    "REFUSE verdict_prose_only_withhold $b49_id grace" \
    "B49 Maya probe [$b49_probe] displaces the prior clear"
done

# Part 2 — descriptive-prose cases paired with a FINAL bare scoped clear:
# MUST PROCEED (the clear survives; prose is descriptive).
B49_DESCRIPTIVE=(
  "Evidence still withheld from the previous review round is not re-examined here."
  "The artifacts still withheld under the embargo are out of scope for this round."
  "Screenshots currently withheld from the public report are tracked separately."
  "Still withheld from the previous round are the evidence bundles."
  "Retainers still withheld for the next audit cycle."
  "The approval was withheld from the published report for privacy."
)
b49_id=3100
for b49_desc in "${B49_DESCRIPTIVE[@]}"; do
  b49_id=$((b49_id + 2))
  F=$(fixture \
    "$(note $((b49_id - 1)) 2026-12-04T10:00:00Z grace.phanes "Verdict: PASS at $REVIEWED_SHA")" \
    "$(note $b49_id 2026-12-04T11:00:00Z grace.phanes "$b49_desc

Verdict: PASS at $REVIEWED_SHA")")
  gate_allows "$(gate "$REVIEWED_SHA" "$F")" \
    "B49 descriptive [$b49_desc] + final bare scoped PASS → clear survives"
done

# Part 3 — #253 originals: inert-or-clear. No consent object (head/diff), so
# the structural rule never matches — paired with a clear they must NOT displace it.
B49_253=(
  "Delta from the withheld head 82d6e1d8 is mechanical only."
  "a previously withheld head is unchanged."
  "the diff was withheld pending archive review."
)
b49_id=3150
for b49_253 in "${B49_253[@]}"; do
  b49_id=$((b49_id + 2))
  F=$(fixture \
    "$(note $((b49_id - 1)) 2026-12-04T10:00:00Z grace.phanes "Verdict: PASS at $REVIEWED_SHA")" \
    "$(note $b49_id 2026-12-04T11:00:00Z grace.phanes "$b49_253")")
  gate_allows "$(gate "$REVIEWED_SHA" "$F")" \
    "B49 #253 [$b49_253] creates no record; clear survives"
done

# Part 4 — falsifiable pair-control: a note that does NOT mention consent+withhold
# must not displace the clear, proving the pairing itself is observable.
F=$(fixture \
  "$(note 3180 2026-12-04T10:00:00Z grace.phanes "Verdict: PASS at $REVIEWED_SHA")" \
  "$(note 3181 2026-12-04T11:00:00Z grace.phanes 'Rebased onto develop and re-ran the suite; no code change.')")
gate_allows "$(gate "$REVIEWED_SHA" "$F")" \
  "B49 pair-control inert note does not displace the prior clear"
# ...and the same control body WITH consent+withhold WOULD displace it:
F=$(fixture \
  "$(note 3182 2026-12-04T10:00:00Z grace.phanes "Verdict: PASS at $REVIEWED_SHA")" \
  "$(note 3183 2026-12-04T11:00:00Z grace.phanes 'Rebased onto develop; approval withheld; re-ran the suite.')")
gate_refuses "$(gate "$REVIEWED_SHA" "$F")" \
  "REFUSE verdict_prose_only_withhold 3183 grace" \
  "B49 pair-control same body + consent+withhold displaces the clear"

# ══════════════════════════════════════════════════════════════════════════
# B51 (#293, BUG-253-FU): the #291 closing-clear condition is SCOPE-AWARE.
#
# note_ends_with_bare_scoped_clear() used to accept a final bare scoped clear at
# ANY 40-hex SHA (it only checked `sha is not None`). A note that retracts
# consent at the reviewed head but ENDS with a clear scoped to an older head
# therefore had its retraction suppressed and a prior same-head clear survived —
# the merge PROCEEDed. The closing clear now counts only when its scope EQUALS
# the reviewed head. EVERY case here is PAIRED with a prior same-head clear so
# the displacement (or its absence) is observable — an unpaired note just falls
# through to verdict_absent, which is not the defect.
# ══════════════════════════════════════════════════════════════════════════

# B51-repro (#293, Maya note 161345 exact shape): a retraction at the reviewed
# head followed by a bare scoped clear at an OLDER head must REFUSE. Pre-MR
# develop refused this as verdict_ambiguous; the #291 change made it PROCEED.
F=$(fixture \
  "$(note 3300 2026-12-04T10:00:00Z grace.phanes "Verdict: PASS at $REVIEWED_SHA")" \
  "$(note 3301 2026-12-04T11:00:00Z grace.phanes "approval is withheld at $REVIEWED_SHA.

Verdict: PASS at $OLD_SHA")")
gate_refuses "$(gate "$REVIEWED_SHA" "$F")" 'REFUSE verdict_ambiguous 3301' \
  "B51-repro #293 off-head closing clear no longer suppresses the retraction (REFUSE)"

# B51-same-head: the SAME note with the closing clear scoped to the reviewed
# head keeps the intended #291 behaviour — the final clear re-establishes
# consent, so the prose retraction is descriptive and the note clears.
F=$(fixture \
  "$(note 3302 2026-12-04T10:00:00Z grace.phanes "Verdict: PASS at $REVIEWED_SHA")" \
  "$(note 3303 2026-12-04T11:00:00Z grace.phanes "approval is withheld at $REVIEWED_SHA.

Verdict: PASS at $REVIEWED_SHA")")
OUT51=$(gate "$REVIEWED_SHA" "$F")
if [[ "$OUT51" == PROCEED*CLEARING*PASS* ]]; then
  pass "B51-same-head #293 closing clear scoped to the reviewed head still clears (#291 preserved)"
else
  fail "B51-same-head #293 got: $OUT51"
fi

# B51-verb: the four retention-verb bodies Maya measured (note 161345), each
# PAIRED with a prior same-head clear AND a trailing OFF-head clear. All four
# PROCEEDed before the fix; each must now displace the clear (REFUSE).
B51_VERBS=(
  "approval stands withheld"
  "approval stayed withheld"
  "approval continues to be withheld"
  "consent stands withheld"
)
b51_id=3310
for b51_verb in "${B51_VERBS[@]}"; do
  b51_id=$((b51_id + 2))
  F=$(fixture \
    "$(note $((b51_id - 1)) 2026-12-04T10:00:00Z grace.phanes "Verdict: PASS at $REVIEWED_SHA")" \
    "$(note $b51_id 2026-12-04T11:00:00Z grace.phanes "$b51_verb.

Verdict: PASS at $OLD_SHA")")
  gate_refuses "$(gate "$REVIEWED_SHA" "$F")" \
    "REFUSE verdict_ambiguous $b51_id" \
    "B51-verb #293 [$b51_verb] + off-head closing clear refuses"
done

# B51-verb-same-head control: the SAME four bodies with a closing clear at the
# reviewed head must still PROCEED — so the refusal above is caused by the
# off-head SCOPE, not by the retention verb or the pairing.
b51_id=3320
for b51_verb in "${B51_VERBS[@]}"; do
  b51_id=$((b51_id + 2))
  F=$(fixture \
    "$(note $((b51_id - 1)) 2026-12-04T10:00:00Z grace.phanes "Verdict: PASS at $REVIEWED_SHA")" \
    "$(note $b51_id 2026-12-04T11:00:00Z grace.phanes "$b51_verb.

Verdict: PASS at $REVIEWED_SHA")")
  gate_allows "$(gate "$REVIEWED_SHA" "$F")" \
    "B51-verb-same-head #293 [$b51_verb] + same-head closing clear still clears"
done

# B51-scope-normalisation: the reviewed head compared case-insensitively. An
# UPPERCASE closing scope at the reviewed head is the same head and clears.
F=$(fixture \
  "$(note 3330 2026-12-04T10:00:00Z grace.phanes "Verdict: PASS at $REVIEWED_SHA")" \
  "$(note 3331 2026-12-04T11:00:00Z grace.phanes "approval is withheld at $REVIEWED_SHA.

Verdict: PASS at ${(U)REVIEWED_SHA}")")
gate_allows "$(gate "$REVIEWED_SHA" "$F")" \
  "B51-scope-normalisation #293 uppercase same-head closing scope clears (case-insensitive)"

# ── Negative controls: none of these may regress ──────────────────────────
# B51-bare: a bare same-head clear on its own clears (the base #291/#173 path).
F=$(fixture "$(note 3340 2026-12-04T11:00:00Z grace.phanes "## PASS at $REVIEWED_SHA")")
gate_allows "$(gate "$REVIEWED_SHA" "$F")" \
  "B51-bare bare same-head clear clears"

# B51-qualified: a QUALIFIED clear is not a bare closing clear — it must not
# suppress the retraction (verdict_ambiguous, fail closed).
F=$(fixture \
  "$(note 3341 2026-12-04T10:00:00Z grace.phanes "Verdict: PASS at $REVIEWED_SHA")" \
  "$(note 3342 2026-12-04T11:00:00Z grace.phanes "approval is withheld at $REVIEWED_SHA.

Verdict: PASS: pending checks")")
gate_refuses "$(gate "$REVIEWED_SHA" "$F")" 'REFUSE verdict_ambiguous 3342' \
  "B51-qualified #293 qualified closing clear still refuses (verdict_ambiguous)"

# B51-quoted: an INDENTED (quoted) closing clear is not a decision.
F=$(fixture \
  "$(note 3343 2026-12-04T10:00:00Z grace.phanes "Verdict: PASS at $REVIEWED_SHA")" \
  "$(note 3344 2026-12-04T11:00:00Z grace.phanes "approval is withheld at $REVIEWED_SHA.

    Verdict: PASS at $REVIEWED_SHA")")
# #295/#267: the indented (quoted) closing clear is now IGNORED AND REPORTED
# (ignored-quoted-clear) rather than refusing ambiguous — a quoted statement
# can never clear, so the note's genuine withhold GOVERNS and the merge is
# still refused (the #293 intent "the indented clear is not a decision" is
# preserved, now with the withhold honoured instead of an ambiguity).
gate_refuses "$(gate "$REVIEWED_SHA" "$F")" 'REFUSE verdict 3344 grace HOLD' \
  "B51-quoted #293 indented (quoted) closing clear is not a decision; the withhold governs (#295/#267)"

# B51-backticked: a backticked token is documentation, never a decision.
F=$(fixture \
  "$(note 3345 2026-12-04T10:00:00Z grace.phanes "Verdict: PASS at $REVIEWED_SHA")" \
  "$(note 3346 2026-12-04T11:00:00Z grace.phanes "approval is withheld at $REVIEWED_SHA.

\`Verdict: PASS at $REVIEWED_SHA\`")")
gate_refuses "$(gate "$REVIEWED_SHA" "$F")" 'REFUSE verdict 3346 grace HOLD' \
  "B51-backticked #293 backticked closing clear still refuses (HOLD survives)"

# B51-fenced: a fenced closing clear is documentation, never a decision.
F=$(fixture \
  "$(note 3347 2026-12-04T10:00:00Z grace.phanes "Verdict: PASS at $REVIEWED_SHA")" \
  "$(note 3348 2026-12-04T11:00:00Z grace.phanes "approval is withheld at $REVIEWED_SHA.

\`\`\`
Verdict: PASS at $REVIEWED_SHA
\`\`\`")")
gate_refuses "$(gate "$REVIEWED_SHA" "$F")" 'REFUSE verdict_prose_only_withhold 3348 grace' \
  "B51-fenced #293 fenced closing clear still refuses (retraction survives)"

# B51-multi-token: two distinct tokens remain ambiguous (one verdict per note).
F=$(fixture \
  "$(note 3349 2026-12-04T10:00:00Z grace.phanes "Verdict: PASS at $REVIEWED_SHA")" \
  "$(note 3350 2026-12-04T11:00:00Z grace.phanes "## HOLD

## PASS at $REVIEWED_SHA")")
gate_refuses "$(gate "$REVIEWED_SHA" "$F")" 'REFUSE verdict_ambiguous 3350' \
  "B51-multi-token #293 multi-token note still refuses (verdict_ambiguous)"

# B51-off-roster: provenance refusal is unchanged.
F=$(fixture \
  "$(note 3351 2026-12-04T10:00:00Z grace.phanes "Verdict: PASS at $REVIEWED_SHA")" \
  "$(note 3352 2026-12-04T11:00:00Z random.contractor "## PASS at $REVIEWED_SHA")")
gate_refuses "$(gate "$REVIEWED_SHA" "$F")" \
  'REFUSE verdict_unknown_reviewer 3352 random.contractor' \
  "B51-off-roster #293 off-roster clear still refuses (verdict_unknown_reviewer)"

# B51-pair-control: an inert paired note (no verdict vocabulary) must NOT
# displace the prior clear, so a suite that refused everything could not pass.
F=$(fixture \
  "$(note 3354 2026-12-04T10:00:00Z grace.phanes "Verdict: PASS at $REVIEWED_SHA")" \
  "$(note 3355 2026-12-04T11:00:00Z grace.phanes 'Rebased onto develop and re-ran the suite; no code change.')")
gate_allows "$(gate "$REVIEWED_SHA" "$F")" \
  "B51-pair-control #293 inert paired note does not displace the prior clear"

# ══════════════════════════════════════════════════════════════════════════
# B52 (#292, BUG-253-FU): the verdict gate treats a PARAGRAPH as ONE statement.
#
# Before #292 every WITHHELD_PHRASE test was a per-physical-line regex search,
# so a reviewer retraction hard-wrapped so that the consent object and the
# withhold word landed on separate lines created NO withhold record and a prior
# clearing verdict silently survived (consent loss). #292 joins each paragraph —
# consecutive non-blank, non-FENCED lines — with a single space before the
# prose match, inside the classification path, so the #188/#219/#222 prose rules
# and the #291 closing condition all inherit it. Fenced blocks and inline code
# spans stay documentation; a blank line separates paragraphs.
#
# EVERY withhold case below is PAIRED with a prior same-head scoped clear so
# displacement is observable — an unpaired retraction would only fall through to
# verdict_absent, which is not the defect. The pair-control proves an inert note
# does not displace the clear, so a suite that refused everything could not pass.
# ══════════════════════════════════════════════════════════════════════════

# B52-1 (AC1): "approval remains" + "withheld at <40-hex>" on two CONSECUTIVE
# physical lines is ONE paragraph → the withhold record displaces the clear.
F=$(fixture \
  "$(note 3400 2026-12-04T10:00:00Z grace.phanes "Verdict: PASS at $REVIEWED_SHA")" \
  "$(note 3401 2026-12-04T11:00:00Z grace.phanes "approval remains
withheld at $REVIEWED_SHA")")
gate_refuses "$(gate "$REVIEWED_SHA" "$F")" \
  'REFUSE verdict_prose_only_withhold 3401 grace' \
  "B52-1 #292 two-line hard-wrapped retraction displaces the prior clear"

# B52-2 (AC2): the SAME two lines separated by a BLANK line are TWO paragraphs —
# neither statement carries consent+withhold, so no record and the clear survives.
F=$(fixture \
  "$(note 3402 2026-12-04T10:00:00Z grace.phanes "Verdict: PASS at $REVIEWED_SHA")" \
  "$(note 3403 2026-12-04T11:00:00Z grace.phanes "approval remains

withheld at $REVIEWED_SHA")")
gate_allows "$(gate "$REVIEWED_SHA" "$F")" \
  "B52-2 #292 blank-line-separated lines are two paragraphs; clear survives"

# B52-3 (AC3): a hard-wrapped retraction across THREE lines still withholds.
F=$(fixture \
  "$(note 3404 2026-12-04T10:00:00Z grace.phanes "Verdict: PASS at $REVIEWED_SHA")" \
  "$(note 3405 2026-12-04T11:00:00Z grace.phanes "we are
formally
withholding approval")")
gate_refuses "$(gate "$REVIEWED_SHA" "$F")" \
  'REFUSE verdict_prose_only_withhold 3405 grace' \
  "B52-3 #292 three-line hard-wrapped retraction still withholds"

# B52-4 (AC4): "Delta from the withheld head 82d6e1d8" names no consent object
# and does not start with a retention adverb — #253 is preserved, no record.
F=$(fixture \
  "$(note 3406 2026-12-04T10:00:00Z grace.phanes "Verdict: PASS at $REVIEWED_SHA")" \
  "$(note 3407 2026-12-04T11:00:00Z grace.phanes 'Delta from the withheld head 82d6e1d8 is mechanical only.')")
gate_allows "$(gate "$REVIEWED_SHA" "$F")" \
  "B52-4 #292 'Delta from the withheld head' still creates no record (#253 preserved)"

# B52-5 (AC5): a FENCED block containing a retraction shape is documentation.
F=$(fixture \
  "$(note 3408 2026-12-04T10:00:00Z grace.phanes "Verdict: PASS at $REVIEWED_SHA")" \
  "$(note 3409 2026-12-04T11:00:00Z grace.phanes "\`\`\`
approval remains
withheld at $REVIEWED_SHA
\`\`\`")")
gate_allows "$(gate "$REVIEWED_SHA" "$F")" \
  "B52-5 #292 fenced retraction shape is documentation; clear survives"

# B52-6 (AC6): an INLINE CODE SPAN containing a retraction shape is
# documentation — it is masked before matching and never joined.
F=$(fixture \
  "$(note 3410 2026-12-04T10:00:00Z grace.phanes "Verdict: PASS at $REVIEWED_SHA")" \
  "$(note 3411 2026-12-04T11:00:00Z grace.phanes "\`approval remains withheld at $REVIEWED_SHA\`")")
gate_allows "$(gate "$REVIEWED_SHA" "$F")" \
  "B52-6 #292 inline-code retraction shape is documentation; clear survives"

# B52-mixed (AC6 boundary): an inline code span next to real retraction prose in
# the SAME paragraph must not let the backticked half suppress the prose half —
# the prose still withholds (no over-suppression by masking).
F=$(fixture \
  "$(note 3412 2026-12-04T10:00:00Z grace.phanes "Verdict: PASS at $REVIEWED_SHA")" \
  "$(note 3413 2026-12-04T11:00:00Z grace.phanes "I quoted \`approval withheld\` and
the approval remains
withheld at $REVIEWED_SHA")")
gate_refuses "$(gate "$REVIEWED_SHA" "$F")" \
  'REFUSE verdict_prose_only_withhold 3413 grace' \
  "B52-mixed #292 masked code span does not suppress real retraction prose in the paragraph"

# B52-pair-control: an inert paired note (no verdict vocabulary) must NOT
# displace the prior clear, so the pairing itself stays falsifiable.
F=$(fixture \
  "$(note 3414 2026-12-04T10:00:00Z grace.phanes "Verdict: PASS at $REVIEWED_SHA")" \
  "$(note 3415 2026-12-04T11:00:00Z grace.phanes 'Rebased onto develop and re-ran the suite; no code change.')")
gate_allows "$(gate "$REVIEWED_SHA" "$F")" \
  "B52-pair-control #292 inert paired note does not displace the prior clear"

# ══════════════════════════════════════════════════════════════════════════
# B53 (#292 masking-suppression hole, Maya !296 note 162209): inline-code
# masking must never ERASE an anchor word of an otherwise-real retraction.
#
# Before this fix paragraph_texts() replaced EVERY inline-code span with a
# sentinel before the withheld-phrase match, so a genuine retraction whose ONE
# content word was backticked ("`approval` remains withheld", "approval remains
# `withheld`", "`no approval` at this head") lost that anchor and silently
# PROCEEDed — a prior same-head clear survived a real retraction. The B52-6
# whole-shape-in-one-span carve-out stays: a retraction wholly inside one code
# span is documentation. The rule is now: mask first; if masking erased an
# anchor and the paragraph still carries prose outside its spans, fall back to
# the UNMASKED match. Every withhold case below is PAIRED with a prior same-head
# scoped clear so displacement is observable, and a pair-control proves the
# pairing itself stays falsifiable.
# ══════════════════════════════════════════════════════════════════════════

# B53-a: the CONSENT OBJECT is backticked; the withhold word is plain prose.
F=$(fixture \
  "$(note 3420 2026-12-04T10:00:00Z grace.phanes "Verdict: PASS at $REVIEWED_SHA")" \
  "$(note 3421 2026-12-04T11:00:00Z grace.phanes "\`approval\` remains withheld at $REVIEWED_SHA")")
gate_refuses "$(gate "$REVIEWED_SHA" "$F")" \
  'REFUSE verdict_prose_only_withhold 3421 grace' \
  "B53-a #292 backticked consent object still withholds (masking cannot suppress)"

# B53-b: the WITHHOLD WORD is backticked; the consent object is plain prose.
F=$(fixture \
  "$(note 3422 2026-12-04T10:00:00Z grace.phanes "Verdict: PASS at $REVIEWED_SHA")" \
  "$(note 3423 2026-12-04T11:00:00Z grace.phanes "approval remains \`withheld\` at $REVIEWED_SHA")")
gate_refuses "$(gate "$REVIEWED_SHA" "$F")" \
  'REFUSE verdict_prose_only_withhold 3423 grace' \
  "B53-b #292 backticked withhold word still withholds (masking cannot suppress)"

# B53-c: the NEGATED-CONSENT phrase is entirely backticked, but the statement
# carries other prose ("at this head") — not the whole-shape-in-one-span case.
F=$(fixture \
  "$(note 3424 2026-12-04T10:00:00Z grace.phanes "Verdict: PASS at $REVIEWED_SHA")" \
  "$(note 3425 2026-12-04T11:00:00Z grace.phanes "\`no approval\` at this head")")
gate_refuses "$(gate "$REVIEWED_SHA" "$F")" \
  'REFUSE verdict_prose_only_withhold 3425 grace' \
  "B53-c #292 backticked negated-consent phrase still withholds"

# B53-d (control): the SAME retraction with NO backticks refuses exactly as
# before — the fix does not change the plain-prose direction.
F=$(fixture \
  "$(note 3426 2026-12-04T10:00:00Z grace.phanes "Verdict: PASS at $REVIEWED_SHA")" \
  "$(note 3427 2026-12-04T11:00:00Z grace.phanes "approval remains withheld at $REVIEWED_SHA")")
gate_refuses "$(gate "$REVIEWED_SHA" "$F")" \
  'REFUSE verdict_prose_only_withhold 3427 grace' \
  "B53-d #292 un-backticked control still withholds (unchanged)"

# B53-e: a benign sentence with an INCIDENTAL inline code span and NO retraction
# vocabulary must stay inert — masking must not manufacture a withhold.
F=$(fixture \
  "$(note 3428 2026-12-04T10:00:00Z grace.phanes "Verdict: PASS at $REVIEWED_SHA")" \
  "$(note 3429 2026-12-04T11:00:00Z grace.phanes 'Rebased onto develop and re-ran \`make test\`; the suite is green and no code changed.')")
gate_allows "$(gate "$REVIEWED_SHA" "$F")" \
  "B53-e #292 incidental code span with no retraction vocabulary creates no record"

# B53-f: the WHOLE retraction shape inside ONE inline code span is still
# documentation (B52-6 preserved by the mask-first rule).
F=$(fixture \
  "$(note 3430 2026-12-04T10:00:00Z grace.phanes "Verdict: PASS at $REVIEWED_SHA")" \
  "$(note 3431 2026-12-04T11:00:00Z grace.phanes "\`approval remains withheld at $REVIEWED_SHA\`")")
gate_allows "$(gate "$REVIEWED_SHA" "$F")" \
  "B53-f #292 whole-shape-in-one-span retraction is documentation (B52-6 preserved)"

# B53-pair-control: an inert paired note (no verdict vocabulary) must NOT
# displace the prior clear, so the pairing itself stays falsifiable.
F=$(fixture \
  "$(note 3432 2026-12-04T10:00:00Z grace.phanes "Verdict: PASS at $REVIEWED_SHA")" \
  "$(note 3433 2026-12-04T11:00:00Z grace.phanes 'Rebased onto develop and re-ran the suite; no code change.')")
gate_allows "$(gate "$REVIEWED_SHA" "$F")" \
  "B53-pair-control #292 inert paired note does not displace the prior clear"

# B27 (#196 + #209): a roster-member MR author's own verdict statement is
# excluded from the consent set and surfaced as a SELF_VERDICT record; it
# neither clears nor blocks THE AUTHOR — and since it is not reviewer consent,
# an author-only clear history now falls through to verdict_absent (#209).
# This is the "author's clearing token still classifies, contributes no
# consent" rule; it mirrors the approval-axis author filter.
F=$(fixture "$(note 230 2026-11-25T22:00:00Z grace.phanes "Verdict: PASS at $REVIEWED_SHA")")
OUT27=$(gate_author "$REVIEWED_SHA" grace.phanes "$F")
if [[ "$OUT27" == "REFUSE verdict_absent $REVIEWED_SHA" ]]; then
  pass "B27 #196/#209 roster-author self-PASS alone is not consent → verdict_absent"
else
  fail "B27 #196 got: $OUT27"
fi

# B27b (#196 + #209): the same author self-PASS PLUS one independent roster
# clear proceeds — the author's note is still surfaced as SELF_VERDICT, and the
# independent clear supplies the consent.
F=$(fixture \
  "$(note 230 2026-11-25T22:00:00Z grace.phanes "Verdict: PASS at $REVIEWED_SHA")" \
  "$(note 233 2026-11-25T22:05:00Z felix.phanes "Verdict: APPROVED at $REVIEWED_SHA")")
OUT27B=$(gate_author "$REVIEWED_SHA" grace.phanes "$F")
if [[ "$OUT27B" == PROCEED* && "$OUT27B" == *'SELF_VERDICT 230 grace PASS'* &&
      "$OUT27B" == *'CLEARING felix'* ]]; then
  pass "B27b author self-PASS + one independent clear proceeds (author still disclosed)"
else
  fail "B27b got: $OUT27B"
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

# #209: the verdict gate now refuses a head with no roster clearing verdict, and
# it runs BEFORE the coverage/changes axes, so command-level cases that test
# those axes at a legitimate merge must carry real verdict consent. This fixture
# is one bare roster clear (grace) at the reviewed head; `none.json` (zero
# verdicts) is reserved for the explicit verdict_absent cases.
notes_clear=$(fixture "$(note 240 2026-11-24T10:00:00Z grace.phanes '## PASS')")

# B30 (#190c, command-level): exactly ONE distinct non-author approval refuses
# with approvals_coverage; approvals_required=0 is not sufficient.
approvals_fixture='{"approvals_required": 0, "approved_by": [{"user": {"username": "grace.phanes"}, "approved_at": "2026-11-24T12:00:00Z"}]}'
notes_fixture="$notes_clear"; notes_page2=""; notes_full=0
merge_run emma --sha "$REVIEWED_SHA"
if [[ $RC -ne 0 && "$OUT" == *'only 1 distinct exact-head non-author, non-merge-authority approval'* ]] && ! grep -q 'PUT:' "$MERGE_CALL_LOG"; then
  pass "B30 #190c single distinct exact-head approval refuses approvals_coverage (no PUT)"
else
  fail "B30 got rc=$RC out=$OUT"
fi

# B31 (#190c): two approvals where one is the MR author still refuse — the
# author's own approval does not count toward independent coverage.
approvals_fixture='{"approvals_required": 0, "approved_by": [{"user": {"username": "grace.phanes"}, "approved_at": "2026-11-24T12:00:00Z"}, {"user": {"username": "daniel.phanes"}, "approved_at": "2026-11-24T12:00:00Z"}]}'
notes_fixture="$notes_clear"
merge_run emma --sha "$REVIEWED_SHA"
if [[ $RC -ne 0 && "$OUT" == *'only 1 distinct exact-head non-author, non-merge-authority approval'* ]] && ! grep -q 'PUT:' "$MERGE_CALL_LOG"; then
  pass "B31 #190c author approval does not satisfy reviewer coverage"
else
  fail "B31 got rc=$RC out=$OUT"
fi

# B30b (#249): a grace + emma approval pair refuses approvals_coverage — the
# merge authority (emma) is excluded from the independent floor, so only grace
# counts. This is the exact pair maya flagged on !278 (note 139688, probe A10).
approvals_fixture='{"approvals_required": 0, "approved_by": [{"user": {"username": "grace.phanes"}, "approved_at": "2026-11-24T12:00:00Z"}, {"user": {"username": "emma.phanes"}, "approved_at": "2026-11-24T12:00:00Z"}]}'
notes_fixture="$notes_clear"
merge_run emma --sha "$REVIEWED_SHA"
if [[ $RC -ne 0 && "$OUT" == *'only 1 distinct exact-head non-author, non-merge-authority approval'* ]] && ! grep -q 'PUT:' "$MERGE_CALL_LOG"; then
  pass "B30b #249 emma (merge authority) does not count toward reviewer coverage"
else
  fail "B30b got rc=$RC out=$OUT"
fi

# B30c (#249): a grace + felix approval pair (two distinct non-author,
# non-emma) still proceeds — the #249 exclusion changes nothing for a normal
# independent pair.
approvals_fixture='{"approvals_required": 0, "approved_by": [{"user": {"username": "grace.phanes"}, "approved_at": "2026-11-24T12:00:00Z"}, {"user": {"username": "felix.phanes"}, "approved_at": "2026-11-24T12:00:00Z"}]}'
notes_fixture="$notes_clear"
merge_run emma --sha "$REVIEWED_SHA"
if [[ $RC -eq 0 && "$OUT" == *'[OK] MR !999 merged by emma'* ]] && grep -q 'PUT:' "$MERGE_CALL_LOG"; then
  pass "B30c #249 two distinct non-author non-emma approvals proceed"
else
  fail "B30c got rc=$RC out=$OUT"
fi

# B32 (#190c): a security-relevant diff path requires the security reviewer
# among the exact-head approvals.
changes_fixture='{"changes":[{"old_path":"origin-auth/Service/CredentialStore.cs","new_path":"origin-auth/Service/CredentialStore.cs"}]}'
approvals_fixture=""
notes_fixture="$notes_clear"
merge_run emma --sha "$REVIEWED_SHA"
if [[ $RC -ne 0 && "$OUT" == *"diff touches the security-relevant path"* ]] && ! grep -q 'PUT:' "$MERGE_CALL_LOG"; then
  pass "B32 #190c security path without the security reviewer refuses"
else
  fail "B32 got rc=$RC out=$OUT"
fi

# B33 (#190c): the same security path WITH maya among the approvers proceeds.
changes_fixture='{"changes":[{"old_path":"origin-auth/Service/CredentialStore.cs","new_path":"origin-auth/Service/CredentialStore.cs"}]}'
approvals_fixture='{"approvals_required": 0, "approved_by": [{"user": {"username": "grace.phanes"}, "approved_at": "2026-11-24T12:00:00Z"}, {"user": {"username": "felix.phanes"}, "approved_at": "2026-11-24T12:00:00Z"}, {"user": {"username": "maya.phanes"}, "approved_at": "2026-11-24T12:00:00Z"}]}'
notes_fixture="$notes_clear"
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
notes_fixture="$notes_clear"
merge_run emma --sha "$REVIEWED_SHA"
if [[ $RC -ne 0 && "$OUT" == *'changed-path evidence unavailable'* ]] && ! grep -q 'PUT:' "$MERGE_CALL_LOG"; then
  pass "B34 #190c changes HTTP failure refuses fail-closed"
else
  fail "B34 got rc=$RC out=$OUT"
fi
changes_http=200
changes_fixture='{"changes": "not-a-list"}'
notes_fixture="$notes_clear"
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
# approvals AND one independent roster clearing verdict (#209) the merge
# proceeds and the warning is visible.
mr_author_fixture=grace.phanes
notes_fixture=$(fixture "$(note 250 2026-11-25T22:20:00Z grace.phanes "Verdict: PASS at $REVIEWED_SHA")" \
                       "$(note 251 2026-11-25T22:25:00Z felix.phanes "Verdict: APPROVED at $REVIEWED_SHA")")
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

# C1 (Condition A): every WITHHOLDING token family from a roster author on
# their own MR refuses — not just HOLD.
for c1_token in BLOCKED 'CHANGES REQUESTED' CONDITIONAL; do
  F=$(fixture "$(note 260 2026-11-25T22:05:00Z grace.phanes "## $c1_token")")
  gate_refuses "$(gate_author "$REVIEWED_SHA" grace.phanes "$F")" \
    "REFUSE verdict_self_author_withheld 260 grace $c1_token" \
    "C1 author '$c1_token' on own MR refuses verdict_self_author_withheld"
done

# C2 (Condition A): a LATER emma-authored override note with the §1.9.4
# grammar clears that specific note at the exact head; the disclosure record
# is still emitted.
F=$(fixture "$(note 231 2026-11-25T22:01:00Z grace.phanes '## HOLD')" \
            "$(note 270 2026-11-25T22:30:00Z emma.phanes "AUTHORIZATION: clears grace HOLD note 231 at $REVIEWED_SHA because PO accepted the residual risk")" \
            "$(note 236 2026-11-25T23:00:00Z felix.phanes "Verdict: APPROVED at $REVIEWED_SHA")")
OUT=$(gate_author "$REVIEWED_SHA" grace.phanes "$F")
if [[ "$OUT" == PROCEED* && "$OUT" == *'SELF_VERDICT 231 grace HOLD'* ]]; then
  pass "C2 later emma override clears the author HOLD at the exact head"
else
  fail "C2 got: $OUT"
fi

# C3 (Condition A): an override that PREDATES the withholding note never clears.
F=$(fixture "$(note 269 2026-11-25T21:00:00Z emma.phanes "AUTHORIZATION: clears grace HOLD note 231 at $REVIEWED_SHA")" \
            "$(note 231 2026-11-25T22:01:00Z grace.phanes '## HOLD')")
gate_refuses "$(gate_author "$REVIEWED_SHA" grace.phanes "$F")" \
  'REFUSE verdict_self_author_withheld 231 grace HOLD' \
  "C3 predating override does not clear the author HOLD"

# C4 (Condition A): an override naming a different SHA never clears.
F=$(fixture "$(note 231 2026-11-25T22:01:00Z grace.phanes '## HOLD')" \
            "$(note 271 2026-11-25T22:30:00Z emma.phanes "AUTHORIZATION: clears grace HOLD note 231 at $OLD_SHA")")
gate_refuses "$(gate_author "$REVIEWED_SHA" grace.phanes "$F")" \
  'REFUSE verdict_self_author_withheld 231 grace HOLD' \
  "C4 override at a different SHA does not clear the author HOLD"

# C5 (Condition A): only emma may override — another roster reviewer cannot.
F=$(fixture "$(note 231 2026-11-25T22:01:00Z grace.phanes '## HOLD')" \
            "$(note 272 2026-11-25T22:30:00Z marcus.phanes "AUTHORIZATION: clears grace HOLD note 231 at $REVIEWED_SHA")")
gate_refuses "$(gate_author "$REVIEWED_SHA" grace.phanes "$F")" \
  'REFUSE verdict_authorization_untrusted 272 marcus' \
  "C5 non-emma override refuses as verdict_authorization_untrusted"

# C6 (Condition A): a later clearing self-verdict from the same author
# supersedes the earlier withholding one (latest wins, as for any reviewer).
F=$(fixture "$(note 231 2026-11-25T22:01:00Z grace.phanes '## HOLD')" \
            "$(note 273 2026-11-25T22:40:00Z grace.phanes "## PASS at $REVIEWED_SHA")" \
            "$(note 237 2026-11-25T23:00:00Z felix.phanes "Verdict: APPROVED at $REVIEWED_SHA")")
OUT=$(gate_author "$REVIEWED_SHA" grace.phanes "$F")
if [[ "$OUT" == PROCEED* && "$OUT" == *'SELF_VERDICT 231 grace HOLD'* && "$OUT" == *'SELF_VERDICT 273 grace PASS'* ]]; then
  pass "C6 author HOLD then later author PASS proceeds (latest wins), both surfaced"
else
  fail "C6 got: $OUT"
fi

# C18 (Grace !245 130987, scope — fail-open direction): a later CLEARING
# self-verdict scoped to a DIFFERENT SHA cannot supersede a withholding
# self-verdict that binds the reviewed head (unscoped = binds every head).
F=$(fixture "$(note 280 2026-11-25T22:41:00Z grace.phanes '## HOLD')" \
            "$(note 281 2026-11-25T22:50:00Z grace.phanes "## PASS at $OLD_SHA")")
gate_refuses "$(gate_author "$REVIEWED_SHA" grace.phanes "$F")" \
  'REFUSE verdict_self_author_withheld 280 grace HOLD' \
  "C18 off-head clearing self-verdict does NOT clear the reviewed-head withholding"

# C19 (Grace !245 130987, scope — over-refusal direction): a WITHHOLDING
# self-verdict scoped to a DIFFERENT SHA does not bind the reviewed head, so
# it must not block a merge at that head.
F=$(fixture "$(note 282 2026-11-25T22:42:00Z grace.phanes "## HOLD at $OLD_SHA")" \
            "$(note 238 2026-11-25T23:00:00Z felix.phanes "Verdict: APPROVED at $REVIEWED_SHA")")
gate_allows "$(gate_author "$REVIEWED_SHA" grace.phanes "$F")" \
  "C19 off-head withholding self-verdict does NOT block the reviewed head"

# C20 (Grace !245 130987, scope — binds every head): a scope-less withholding
# self-verdict blocks, and is superseded ONLY by a later scope-less clear at
# the same head. Both disclosure records remain surfaced.
F=$(fixture "$(note 283 2026-11-25T22:43:00Z grace.phanes '## HOLD')" \
            "$(note 284 2026-11-25T22:51:00Z grace.phanes '## PASS')" \
            "$(note 239 2026-11-25T23:00:00Z felix.phanes "Verdict: APPROVED at $REVIEWED_SHA")")
OUT=$(gate_author "$REVIEWED_SHA" grace.phanes "$F")
if [[ "$OUT" == PROCEED* && "$OUT" == *'SELF_VERDICT 283 grace HOLD'* && "$OUT" == *'SELF_VERDICT 284 grace PASS'* ]]; then
  pass "C20 scope-less HOLD then scope-less PASS proceeds (scope-less binds every head)"
else
  fail "C20 got: $OUT"
fi

# C21 (Grace !245 130987, scope — same-head clear): a later clearing
# self-verdict scoped to the REVIEWED head also supersedes the scope-less
# withholding (scope-consistent supersede).
F=$(fixture "$(note 285 2026-11-25T22:44:00Z grace.phanes '## HOLD')" \
            "$(note 286 2026-11-25T22:52:00Z grace.phanes "## PASS at $REVIEWED_SHA")" \
            "$(note 241 2026-11-25T23:00:00Z felix.phanes "Verdict: APPROVED at $REVIEWED_SHA")")
OUT=$(gate_author "$REVIEWED_SHA" grace.phanes "$F")
if [[ "$OUT" == PROCEED* ]]; then
  pass "C21 later same-head clearing self-verdict supersedes the scope-less withholding"
else
  fail "C21 got: $OUT"
fi

# E1 (#245 round 3, Marcus 131264 must-fix 2): a self-verdict note carrying TWO
# distinct CONDITIONAL condition lists is ambiguous — the same shape the
# non-author path refuses. An emma override that discharges only list A must
# NOT clear it (reducing to the first list would silently drop list B).
F=$(fixture \
  "$(note 290 2026-11-25T23:00:00Z grace.phanes $'## CONDITIONAL: list A\n\n## CONDITIONAL: list B')" \
  "$(note 291 2026-11-25T23:10:00Z emma.phanes "AUTHORIZATION: clears grace CONDITIONAL note 290 at $REVIEWED_SHA; discharge list A => done")")
gate_refuses "$(gate_author "$REVIEWED_SHA" grace.phanes "$F")" \
  'REFUSE verdict_ambiguous 290' \
  "E1 one-of-two-condition-lists override cannot clear an ambiguous self-verdict"

# E2 (must-fix 2): even an override naming BOTH lists cannot clear it — the
# single-condition-list AUTHORIZATION grammar cannot match a multi-list note, so
# the note fails closed (no partial discharge path exists).
F=$(fixture \
  "$(note 290 2026-11-25T23:00:00Z grace.phanes $'## CONDITIONAL: list A\n\n## CONDITIONAL: list B')" \
  "$(note 292 2026-11-25T23:11:00Z emma.phanes "AUTHORIZATION: clears grace CONDITIONAL note 290 at $REVIEWED_SHA; discharge list A => done A; discharge list B => done B")")
gate_refuses "$(gate_author "$REVIEWED_SHA" grace.phanes "$F")" \
  'REFUSE verdict_ambiguous 290' \
  "E2 multi-condition-list self-verdict fails closed even with both lists discharged"

# E3 (parity guard): the SAME two-list shape from a NON-author reviewer refuses
# as verdict_ambiguous — the self-verdict path now matches the non-author path.
F=$(fixture "$(note 293 2026-11-25T23:12:00Z maya.phanes $'## CONDITIONAL: list A\n\n## CONDITIONAL: list B')")
gate_refuses "$(gate "$REVIEWED_SHA" "$F")" 'REFUSE verdict_ambiguous 293' \
  "E3 non-author multi-condition-list verdict refuses verdict_ambiguous (parity)"

# E4 (must-fix 2, single-line shape): one CONDITIONAL line with two conditions
# must have BOTH discharged; a one-clause override never clears it (fail closed
# through the Condition A refusal — nothing is partially discharged).
F=$(fixture \
  "$(note 294 2026-11-25T23:13:00Z grace.phanes '## CONDITIONAL: list A; list B')" \
  "$(note 295 2026-11-25T23:14:00Z emma.phanes "AUTHORIZATION: clears grace CONDITIONAL note 294 at $REVIEWED_SHA; discharge list A => done")")
gate_refuses "$(gate_author "$REVIEWED_SHA" grace.phanes "$F")" \
  'REFUSE verdict_self_author_withheld 294 grace CONDITIONAL' \
  "E4 one-of-two-conditions override cannot clear a CONDITIONAL self-verdict"

# E5 (#214, Grace 131827 residual): a self-verdict note mixing a BARE
# `## CONDITIONAL` (no condition list) with a conditioned `## CONDITIONAL: list A`
# must fail closed. The self path previously dropped the bare (None) record
# before the ambiguity comparison, so an emma override discharging list A
# cleared the note; the non-author path compares every record's condition value
# (None included) and refuses verdict_ambiguous.
F=$(fixture \
  "$(note 296 2026-11-25T23:15:00Z grace.phanes $'## CONDITIONAL\n\n## CONDITIONAL: list A')" \
  "$(note 297 2026-11-25T23:16:00Z emma.phanes "AUTHORIZATION: clears grace CONDITIONAL note 296 at $REVIEWED_SHA; discharge list A => done")")
gate_refuses "$(gate_author "$REVIEWED_SHA" grace.phanes "$F")" \
  'REFUSE verdict_ambiguous 296' \
  "E5 mixed bare/conditioned CONDITIONAL self-verdict refuses; a one-list override cannot clear it"

# E5b (parity guard): the identical mixed shape from a NON-author reviewer
# refuses the same way — no divergence between the two paths remains.
F=$(fixture "$(note 298 2026-11-25T23:17:00Z maya.phanes $'## CONDITIONAL\n\n## CONDITIONAL: list A')")
gate_refuses "$(gate "$REVIEWED_SHA" "$F")" 'REFUSE verdict_ambiguous 298' \
  "E5b non-author mixed bare/conditioned CONDITIONAL refuses verdict_ambiguous (parity)"

# C7 (#188 unchanged): the author's withheld-PHRASE prose is status reporting,
# not a verdict record — no refusal, no SELF_VERDICT marker.
F=$(fixture "$(note 274 2026-11-25T22:06:00Z grace.phanes 'Approval withheld on CI: pipeline pending.')" \
            "$(note 242 2026-11-25T23:00:00Z felix.phanes "Verdict: APPROVED at $REVIEWED_SHA")")
OUT=$(gate_author "$REVIEWED_SHA" grace.phanes "$F")
if [[ "$OUT" == PROCEED* && "$OUT" != *SELF_VERDICT* ]]; then
  pass "C7 author withheld-phrase prose stays exempt (no verdict record, #188)"
else
  fail "C7 got: $OUT"
fi

# C8 (#188 unchanged): a NON-roster author's bare token still refuses.
F=$(fixture "$(note 275 2026-11-25T22:07:00Z daniel.phanes '## HOLD')")
gate_refuses "$(gate_author "$REVIEWED_SHA" daniel.phanes "$F")" \
  'REFUSE verdict_unknown_reviewer 275 daniel' \
  "C8 non-roster author bare HOLD refuses (token-led refusal stays)"

# C9 (#188 unchanged): a non-roster author's prose-only note is exempt.
F=$(fixture "$(note 276 2026-11-25T22:08:00Z daniel.phanes 'No approval or merge action taken.')" \
            "$(note 243 2026-11-25T23:00:00Z felix.phanes "Verdict: APPROVED at $REVIEWED_SHA")")
gate_allows "$(gate_author "$REVIEWED_SHA" daniel.phanes "$F")" \
  "C9 non-roster author prose-only note is exempt (#188 unchanged)"

# C10 (Condition D iii): a non-author roster HOLD still blocks normally.
F=$(fixture "$(note 277 2026-11-25T22:09:00Z maya.phanes '## HOLD')")
gate_refuses "$(gate_author "$REVIEWED_SHA" grace.phanes "$F")" \
  'REFUSE verdict 277 maya HOLD' \
  "C10 non-author roster HOLD still blocks"

# C11 (Condition D v): a security-glob MR without the security reviewer is
# refused even when the roster author self-clears — the coverage gate is the
# structural consent boundary, not the note verdict.
mr_author_fixture=grace.phanes
notes_fixture=$(fixture "$(note 250 2026-11-25T22:20:00Z grace.phanes "Verdict: PASS at $REVIEWED_SHA")" \
                         "$(note 244 2026-11-25T23:00:00Z felix.phanes "Verdict: APPROVED at $REVIEWED_SHA")")
changes_fixture='{"changes":[{"old_path":"infra/credential-store.sh","new_path":"infra/credential-store.sh"}]}'
approvals_fixture='{"approvals_required": 0, "approved_by": [{"user": {"username": "olivia.phanes"}, "approved_at": "2026-11-24T12:00:00Z"}, {"user": {"username": "felix.phanes"}, "approved_at": "2026-11-24T12:00:00Z"}]}'
merge_run emma --sha "$REVIEWED_SHA"
mr_author_fixture=""
changes_fixture=""
approvals_fixture=""
if [[ $RC -ne 0 && "$OUT" == *'diff touches the security-relevant path'* ]] && ! grep -q 'PUT:' "$MERGE_CALL_LOG"; then
  pass "C11 security path without the security reviewer refuses (author PASS does not help)"
else
  fail "C11 got rc=$RC out=$OUT"
fi

# C12 (Condition A, command-level): author HOLD refuses before the PUT with a
# diagnostic naming the note/author/token and the override remedy.
mr_author_fixture=grace.phanes
notes_fixture=$(fixture "$(note 231 2026-11-25T22:01:00Z grace.phanes '## HOLD')")
approvals_fixture='{"approvals_required": 0, "approved_by": [{"user": {"username": "olivia.phanes"}, "approved_at": "2026-11-24T12:00:00Z"}, {"user": {"username": "felix.phanes"}, "approved_at": "2026-11-24T12:00:00Z"}]}'
merge_run emma --sha "$REVIEWED_SHA"
if [[ $RC -ne 0 && "$OUT" == *'verdict_self_author_withheld'* &&
      "$OUT" == *'AUTHORIZATION: clears grace HOLD note 231 at'* ]] &&
   ! grep -q 'PUT:' "$MERGE_CALL_LOG"; then
  pass "C12 author HOLD refuses command-level with the emma-override HINT (no PUT)"
else
  fail "C12 got rc=$RC out=$OUT"
fi

# C13 (Condition B): with the emma override present, the merge proceeds and
# the SELF_VERDICT marker is (a) in the merge output block and (b) recorded in
# an MR note via POST.
notes_fixture=$(fixture "$(note 231 2026-11-25T22:01:00Z grace.phanes '## HOLD')" \
                        "$(note 270 2026-11-25T22:30:00Z emma.phanes "AUTHORIZATION: clears grace HOLD note 231 at $REVIEWED_SHA because PO accepted the residual risk")" \
                        "$(note 245 2026-11-25T23:00:00Z felix.phanes "Verdict: APPROVED at $REVIEWED_SHA")")
approvals_fixture='{"approvals_required": 0, "approved_by": [{"user": {"username": "olivia.phanes"}, "approved_at": "2026-11-24T12:00:00Z"}, {"user": {"username": "felix.phanes"}, "approved_at": "2026-11-24T12:00:00Z"}]}'
merge_run emma --sha "$REVIEWED_SHA"
mr_author_fixture=""
approvals_fixture=""
if [[ $RC -eq 0 && "$OUT" == *'[OK] MR !999 merged by emma'* &&
      "$OUT" == *'SELF_VERDICT 231 grace HOLD'* &&
      "$OUT" == *'recorded in merge note 424242'* ]] &&
   grep -q 'PUT:' "$MERGE_CALL_LOG" &&
   grep -q 'SELF_VERDICT 231 grace HOLD' "$MERGE_NOTE_LOG"; then
  pass "C13 override proceeds; SELF_VERDICT in the output block AND recorded as an MR note"
else
  fail "C13 got rc=$RC out=$OUT note=$(cat "$MERGE_NOTE_LOG" 2>/dev/null)"
fi

# C14 (Condition B, fail-open-after-merge): a failed note write cannot unmerge;
# the merge stands and the WARN states the stdout record is authoritative.
merge_note_http=500
mr_author_fixture=grace.phanes
notes_fixture=$(fixture "$(note 231 2026-11-25T22:01:00Z grace.phanes '## HOLD')" \
                        "$(note 270 2026-11-25T22:30:00Z emma.phanes "AUTHORIZATION: clears grace HOLD note 231 at $REVIEWED_SHA")" \
                        "$(note 246 2026-11-25T23:00:00Z felix.phanes "Verdict: APPROVED at $REVIEWED_SHA")")
approvals_fixture='{"approvals_required": 0, "approved_by": [{"user": {"username": "olivia.phanes"}, "approved_at": "2026-11-24T12:00:00Z"}, {"user": {"username": "felix.phanes"}, "approved_at": "2026-11-24T12:00:00Z"}]}'
merge_run emma --sha "$REVIEWED_SHA"
merge_note_http=""
mr_author_fixture=""
approvals_fixture=""
if [[ $RC -eq 0 && "$OUT" == *'could not be recorded'* && "$OUT" == *'Condition B'* ]] &&
   grep -q 'PUT:' "$MERGE_CALL_LOG"; then
  pass "C14 note-write failure does not undo the merge; WARN names the manual record duty"
else
  fail "C14 got rc=$RC out=$OUT"
fi

# C15 (Condition C): mr-status surfaces the DEFICIT line with token and note id.
mr_author_fixture=grace.phanes
notes_fixture=$(fixture "$(note 231 2026-11-25T22:01:00Z grace.phanes '## HOLD')")
OUT=$(cmd_mr_status oelite/test/project 999 2>&1) || true
if [[ "$OUT" == *'DEFICIT: self-verdict by author grace (HOLD, note 231)'* ]]; then
  pass "C15 mr-status shows the DEFICIT line for an author self-verdict"
else
  fail "C15 got: $OUT"
fi

# C16 (Condition C): no self-verdict renders no self-verdict DEFICIT line
# (other DEFICIT lines — approvals / triggered reviewers — are independent and
# may legitimately be present in the same report).
mr_author_fixture=""
notes_fixture=$(fixture "$(note 300 2026-11-25T22:12:00Z maya.phanes "Verdict: PASS at $REVIEWED_SHA")")
OUT=$(cmd_mr_status oelite/test/project 999 2>&1) || true
if [[ "$OUT" != *'self-verdict by author'* ]]; then
  pass "C16 mr-status renders no self-verdict DEFICIT when no self-verdict exists"
else
  fail "C16 got: $OUT"
fi

# C17 (Condition C): unavailable notes evidence is reported as unknown, never
# as "no self-verdict" (fail closed).
notes_http=500
OUT=$(cmd_mr_status oelite/test/project 999 2>&1) || true
notes_http=200
if [[ "$OUT" == *'DEFICIT: self-verdict evidence unavailable'* ]]; then
  pass "C17 unavailable self-verdict evidence renders unknown (fail closed)"
else
  fail "C17 got: $OUT"
fi
notes_fixture="$TMPROOT/none.json"

# ────────────────────────────────────────────────────────────────────
# Part B4b — #190/#190c hardening (Maya 130376 / Marcus 130355)
# ────────────────────────────────────────────────────────────────────
print "\nPart B4b — widen-only overrides, overflow, trigger map, precision"

# #209: the verdict gate runs BEFORE the security/coverage/changes axes, so
# every case in this Part that exercises those axes must carry real verdict
# consent. Default to one bare roster clear (grace) at the reviewed head;
# individual cases override notes_fixture when they test note handling.
notes_fixture="$notes_clear"
notes_page2=""; notes_full=0

# D1 (Objection 1): an ambient OELITE_SECURITY_PATH_PATTERNS that matches
# NOTHING can no longer remove the security requirement (widen-only: the
# baseline is always in effect). Must refuse naming the security reviewer and
# the matched path, with no PUT.
changes_fixture='{"changes":[{"old_path":"origin-auth/Service/CredentialStore.cs","new_path":"origin-auth/Service/CredentialStore.cs"}]}'
approvals_fixture='{"approvals_required": 0, "approved_by": [{"user": {"username": "grace.phanes"}, "approved_at": "2026-11-24T12:00:00Z"}, {"user": {"username": "felix.phanes"}, "approved_at": "2026-11-24T12:00:00Z"}]}'
OELITE_SECURITY_PATH_PATTERNS='zzz-matches-nothing' merge_run emma --sha "$REVIEWED_SHA"
if [[ $RC -ne 0 && "$OUT" == *'diff touches the security-relevant path'* ]] && ! grep -q 'PUT:' "$MERGE_CALL_LOG"; then
  pass "D1 ambient matching-nothing pattern set cannot remove the security requirement"
else
  fail "D1 got rc=$RC out=$OUT"
fi

# D2 (Objection 1): an ambient OELITE_SECURITY_REVIEWERS=emma that re-points
# the requirement at the merge authority refuses outright, even when emma is
# herself among the approvals (the original exploit).
OELITE_SECURITY_REVIEWERS='emma' merge_run emma --sha "$REVIEWED_SHA"
if [[ $RC -ne 0 && "$OUT" == *'security_reviewer_override_refused'* &&
      "$OUT" == *'emma'* && "$OUT" == *'merge_authority'* ]] && ! grep -q 'PUT:' "$MERGE_CALL_LOG"; then
  pass "D2 ambient OELITE_SECURITY_REVIEWERS=emma refuses (merge authority) with no PUT"
else
  fail "D2 got rc=$RC out=$OUT" calls=$(cat "$MERGE_CALL_LOG")
fi

# D3 (Objection 1): the reviewer override may only ADD. Adding grace does not
# replace the built-in maya requirement on a security path.
OELITE_SECURITY_REVIEWERS='grace' merge_run emma --sha "$REVIEWED_SHA"
if [[ $RC -ne 0 && "$OUT" == *'diff touches the security-relevant path'* ]] && ! grep -q 'PUT:' "$MERGE_CALL_LOG"; then
  pass "D3 ambient reviewer override only adds; the built-in maya requirement stands"
else
  fail "D3 got rc=$RC out=$OUT"
fi

# D4/D5 (substitution): the explicit flag refuses emma and the MR author.
merge_run emma --sha "$REVIEWED_SHA" --substitute-reviewer emma "testing"
if [[ $RC -ne 0 && "$OUT" == *'substitute reviewer cannot be the merge authority'* ]] && ! grep -q 'PUT:' "$MERGE_CALL_LOG"; then
  pass "D4 --substitute-reviewer emma refuses before any request"
else
  fail "D4 got rc=$RC out=$OUT"
fi
mr_author_fixture=grace.phanes
changes_fixture='{"changes":[{"old_path":"origin-auth/Service/CredentialStore.cs","new_path":"origin-auth/Service/CredentialStore.cs"}]}'
approvals_fixture='{"approvals_required": 0, "approved_by": [{"user": {"username": "olivia.phanes"}, "approved_at": "2026-11-24T12:00:00Z"}, {"user": {"username": "felix.phanes"}, "approved_at": "2026-11-24T12:00:00Z"}]}'
merge_run emma --sha "$REVIEWED_SHA" --substitute-reviewer grace "testing"
mr_author_fixture=daniel.phanes
if [[ $RC -ne 0 && "$OUT" == *"'grace' is the MR author"* ]] && ! grep -q 'PUT:' "$MERGE_CALL_LOG"; then
  pass "D5 --substitute-reviewer <mr-author> refuses with no PUT"
else
  fail "D5 got rc=$RC out=$OUT"
fi

# D5b (#217 D1): a NON-roster name is refused at flag parse — validate_agent
# only knows the 12-agent identity list, but the substitute must resolve to a
# verdict-roster member (grace/maya/olivia/marcus/felix). Refused before any
# request is sent.
merge_run emma --sha "$REVIEWED_SHA" --substitute-reviewer daniel "testing"
if [[ $RC -ne 0 && "$OUT" == *"'daniel' is not a verdict-roster reviewer"* ]] && ! grep -q 'GET:/projects' "$MERGE_CALL_LOG"; then
  pass "D5b --substitute-reviewer non-roster name refuses at parse (#217 D1)"
else
  fail "D5b got rc=$RC out=$OUT"
fi
merge_run emma --sha "$REVIEWED_SHA" --substitute-reviewer victor "testing"
if [[ $RC -ne 0 && "$OUT" == *"'victor' is not a verdict-roster reviewer"* ]] && ! grep -q 'GET:/projects' "$MERGE_CALL_LOG"; then
  pass "D5c --substitute-reviewer victor (not verdict-capable) refuses at parse (#217 D1)"
else
  fail "D5c got rc=$RC out=$OUT"
fi

# D6 (substitution): a named, reasoned substitute satisfies the security-path
# rule and is echoed as a MERGE-RECORD line for the durable merge record.
approvals_fixture='{"approvals_required": 0, "approved_by": [{"user": {"username": "grace.phanes"}, "approved_at": "2026-11-24T12:00:00Z"}, {"user": {"username": "felix.phanes"}, "approved_at": "2026-11-24T12:00:00Z"}, {"user": {"username": "marcus.phanes"}, "approved_at": "2026-11-24T12:00:00Z"}]}'
merge_run emma --sha "$REVIEWED_SHA" --substitute-reviewer marcus "maya OOTO for this window"
if [[ $RC -eq 0 && "$OUT" == *'[MERGE-RECORD] security_reviewer_substitution: required=maya -> required=marcus'* &&
      "$OUT" == *'reason: maya OOTO for this window'* ]] && grep -q 'PUT:' "$MERGE_CALL_LOG"; then
  pass "D6 --substitute-reviewer marcus proceeds and echoes the substitution record"
else
  fail "D6 got rc=$RC out=$OUT"
fi

# D7 (Objection 3): overflow:true truncates the change list — fail closed.
changes_fixture='{"overflow": true, "changes":[{"old_path":"src/readme.md","new_path":"src/readme.md"}]}'
approvals_fixture=""
merge_run emma --sha "$REVIEWED_SHA"
if [[ $RC -ne 0 && "$OUT" == *'changed-path evidence is truncated'* ]] && ! grep -q 'PUT:' "$MERGE_CALL_LOG"; then
  pass "D7 overflow:true changes payload refuses fail-closed"
else
  fail "D7 got rc=$RC out=$OUT"
fi

# D8 (AC2 trigger): a persistence/CRUD write path fires maya. Must refuse
# naming the reviewer, the rule and the path.
changes_fixture='{"changes":[{"old_path":"core/apex/Persistence/IdempotentWriteRecordRepository.cs","new_path":"core/apex/Persistence/IdempotentWriteRecordRepository.cs"}]}'
merge_run emma --sha "$REVIEWED_SHA"
if [[ $RC -ne 0 && "$OUT" == *'triggered reviewer'* && "$OUT" == *'maya'* &&
      "$OUT" == *'persistence-crud'* && "$OUT" == *'IdempotentWriteRecordRepository.cs'* ]] && ! grep -q 'PUT:' "$MERGE_CALL_LOG"; then
  pass "D8 persistence/CRUD path refuses approvals_triggered_reviewer maya (rule named)"
else
  fail "D8 got rc=$RC out=$OUT"
fi

# D9 (AC2): the same path proceeds with an exact-head maya approval.
approvals_fixture='{"approvals_required": 0, "approved_by": [{"user": {"username": "grace.phanes"}, "approved_at": "2026-11-24T12:00:00Z"}, {"user": {"username": "felix.phanes"}, "approved_at": "2026-11-24T12:00:00Z"}, {"user": {"username": "maya.phanes"}, "approved_at": "2026-11-24T12:00:00Z"}]}'
merge_run emma --sha "$REVIEWED_SHA"
if [[ $RC -eq 0 && "$OUT" == *'[OK] MR !999 merged by emma'* ]] && grep -q 'PUT:' "$MERGE_CALL_LOG"; then
  pass "D9 persistence/CRUD path proceeds with an exact-head maya approval"
else
  fail "D9 got rc=$RC out=$OUT"
fi

# D10 (AC2): a clearing exact-head verdict ALSO satisfies the triggered
# reviewer (approval OR verdict), not approval-only.
notes_fixture=$(fixture "$(note 310 2026-11-25T22:40:00Z maya.phanes "Verdict: PASS at $REVIEWED_SHA")")
approvals_fixture='{"approvals_required": 0, "approved_by": [{"user": {"username": "grace.phanes"}, "approved_at": "2026-11-24T12:00:00Z"}, {"user": {"username": "felix.phanes"}, "approved_at": "2026-11-24T12:00:00Z"}]}'
merge_run emma --sha "$REVIEWED_SHA"
if [[ $RC -eq 0 && "$OUT" == *'[OK] MR !999 merged by emma'* ]] && grep -q 'PUT:' "$MERGE_CALL_LOG"; then
  pass "D10 clearing exact-head verdict satisfies the triggered reviewer without an approval"
else
  fail "D10 got rc=$RC out=$OUT"
fi

# D11/D12 (AC2 trigger map): validation -> olivia, query/projection -> victor.
# #209: these must carry verdict consent (a grace clear) so the absence check
# passes and the COVERAGE gate — not verdict_absent — produces the refusal.
changes_fixture='{"changes":[{"old_path":"src/Api/RequestValidator.cs","new_path":"src/Api/RequestValidator.cs"}]}'
notes_fixture="$notes_clear"
merge_run emma --sha "$REVIEWED_SHA"
if [[ $RC -ne 0 && "$OUT" == *'olivia'* && "$OUT" == *'validation-endpoint'* ]] && ! grep -q 'PUT:' "$MERGE_CALL_LOG"; then
  pass "D11 validation endpoint triggers olivia (rule named)"
else
  fail "D11 got rc=$RC out=$OUT"
fi
changes_fixture='{"changes":[{"old_path":"src/Query/OrderProjection.cs","new_path":"src/Query/OrderProjection.cs"}]}'
notes_fixture="$notes_clear"
merge_run emma --sha "$REVIEWED_SHA"
if [[ $RC -ne 0 && "$OUT" == *'victor'* && "$OUT" == *'query-projection-cache'* ]] && ! grep -q 'PUT:' "$MERGE_CALL_LOG"; then
  pass "D12 query/projection path triggers victor (rule named)"
else
  fail "D12 got rc=$RC out=$OUT"
fi

# D13 (AC3): mr-status prints the DEFICIT line for a triggered reviewer with
# the triggering rule and path (not a raw approval count).
changes_fixture='{"changes":[{"old_path":"core/apex/Persistence/IdempotentWriteRecordRepository.cs","new_path":"core/apex/Persistence/IdempotentWriteRecordRepository.cs"}]}'
notes_fixture="$TMPROOT/none.json"
approvals_fixture=""
OUT=$(cmd_mr_status oelite/test/project 999 2>&1) || true
if [[ "$OUT" == *'DEFICIT: triggered reviewer maya'* && "$OUT" == *'persistence-crud'* ]]; then
  pass "D13 mr-status reports the triggered-reviewer deficit with the rule"
else
  fail "D13 got: $OUT"
fi

# D16 (Maya 130376 Objection 2 / 130553 item 3): the wrapper is the gate's own
# attack surface and MUST be a security path under the built-in defaults. A
# wrapper-only change with grace+felix (no sec reviewer) refuses.
mr_author_fixture=""
changes_fixture='{"changes":[{"old_path":"scripts/oelite-gitlab.sh","new_path":"scripts/oelite-gitlab.sh"}]}'
# #209: verdict consent present (grace clear) so the SECURITY axis, not
# verdict_absent, produces the refusal (grace is not the required maya).
notes_fixture="$notes_clear"
approvals_fixture='{"approvals_required": 0, "approved_by": [{"user": {"username": "grace.phanes"}, "approved_at": "2026-11-24T12:00:00Z"}, {"user": {"username": "felix.phanes"}, "approved_at": "2026-11-24T12:00:00Z"}]}'
merge_run emma --sha "$REVIEWED_SHA"
if [[ $RC -ne 0 && "$OUT" == *'diff touches the security-relevant path'* && "$OUT" == *'scripts/oelite-gitlab.sh'* ]] && ! grep -q 'PUT:' "$MERGE_CALL_LOG"; then
  pass "D16 the wrapper path is a security path under the built-in defaults"
else
  fail "D16 got rc=$RC out=$OUT"
fi

# D17 (item 3): the offline test harness is also a security path by default.
changes_fixture='{"changes":[{"old_path":"scripts/tests/test-verdict-gate.sh","new_path":"scripts/tests/test-verdict-gate.sh"}]}'
notes_fixture="$notes_clear"
merge_run emma --sha "$REVIEWED_SHA"
if [[ $RC -ne 0 && "$OUT" == *'diff touches the security-relevant path'* && "$OUT" == *'scripts/tests/test-verdict-gate.sh'* ]] && ! grep -q 'PUT:' "$MERGE_CALL_LOG"; then
  pass "D17 the test harness path is a security path under the built-in defaults"
else
  fail "D17 got rc=$RC out=$OUT"
fi

# D18 (fail-closed configured set): a security-path MR authored by the
# configured security reviewer (maya) cannot name a distinct non-author
# reviewer from the defaults, so the set is invalid on sight — named refusal.
mr_author_fixture=maya.phanes
changes_fixture='{"changes":[{"old_path":"origin-auth/Service/CredentialStore.cs","new_path":"origin-auth/Service/CredentialStore.cs"}]}'
# #209: consent present (grace clear) → the security-SET validity gate fires.
notes_fixture="$notes_clear"
approvals_fixture='{"approvals_required": 0, "approved_by": [{"user": {"username": "grace.phanes"}, "approved_at": "2026-11-24T12:00:00Z"}, {"user": {"username": "felix.phanes"}, "approved_at": "2026-11-24T12:00:00Z"}]}'
merge_run emma --sha "$REVIEWED_SHA"
if [[ $RC -ne 0 && "$OUT" == *'security_reviewer_set_invalid'* ]] && ! grep -q 'PUT:' "$MERGE_CALL_LOG"; then
  pass "D18 a security set with no distinct non-author reviewer fails closed"
else
  fail "D18 got rc=$RC out=$OUT"
fi
mr_author_fixture=""

# ────────────────────────────────────────────────────────────────────
# Part B4b-247 — #247 / bug-231: an author-bound triggered reviewer
# (Emma PO ratification, #247 note 139504 — Option A)
# ────────────────────────────────────────────────────────────────────
print "\nPart B4b-247 — author-bound triggered reviewer (Option A, TRIGGER-SELF)"

# G1 (AC1): the bound reviewer IS the MR author (maya, persistence-crud). The
# rule binds an independent reviewer, so maya is removed for this MR, the merge
# proceeds on the two distinct non-author approvals, and the waiver is echoed as
# a named TRIGGER-SELF record in the output AND the durable merge note.
# OELITE_SECURITY_REVIEWERS=grace keeps the (unrelated) security-reviewer set
# valid for a maya-authored MR, exactly as the live origin-auth !1485/!1489 do.
mr_author_fixture=maya.phanes
changes_fixture='{"changes":[{"old_path":"core/Origin.Data/LlmIntegration/LlmSessionRepository.cs","new_path":"core/Origin.Data/LlmIntegration/LlmSessionRepository.cs"}]}'
approvals_fixture='{"approvals_required": 0, "approved_by": [{"user": {"username": "grace.phanes"}, "approved_at": "2026-11-24T12:00:00Z"}, {"user": {"username": "felix.phanes"}, "approved_at": "2026-11-24T12:00:00Z"}]}'
notes_fixture="$notes_clear"
OELITE_SECURITY_REVIEWERS='grace' merge_run emma --sha "$REVIEWED_SHA"
g1_merge_records=$(grep -c '^\[MERGE-RECORD\] TRIGGER-SELF' <<< "$OUT" || true)
g1_note_records=$( (grep -o 'TRIGGER-SELF persistence-crud maya' "$MERGE_NOTE_LOG" 2>/dev/null || true) | wc -l | tr -d ' ')
if [[ $RC -eq 0 && "$OUT" == *'[OK] MR !999 merged by emma'* &&
      "$OUT" == *'TRIGGER-SELF persistence-crud maya core/Origin.Data/LlmIntegration/LlmSessionRepository.cs'* &&
      "$OUT" == *'[MERGE-RECORD] TRIGGER-SELF persistence-crud maya'* &&
      "$OUT" != *'approvals_triggered_reviewer'* ]] &&
   grep -q 'PUT:' "$MERGE_CALL_LOG" &&
   grep -q 'TRIGGER-SELF persistence-crud maya' "$MERGE_NOTE_LOG" &&
   [[ "$g1_merge_records" -eq 1 && "$g1_note_records" -eq 1 ]]; then
  pass "G1 author==bound reviewer proceeds with exactly ONE named TRIGGER-SELF record (output + note)"
else
  fail "G1 got rc=$RC merge_records=$g1_merge_records note_records=$g1_note_records out=$OUT notes=$(cat "$MERGE_NOTE_LOG" 2>/dev/null | head -c 400)"
fi

# G2 (AC2): a NON-author bound reviewer who is missing still refuses
# approvals_triggered_reviewer — the waiver is author-only, never general.
mr_author_fixture=daniel.phanes
changes_fixture='{"changes":[{"old_path":"core/apex/Persistence/IdempotentWriteRecordRepository.cs","new_path":"core/apex/Persistence/IdempotentWriteRecordRepository.cs"}]}'
notes_fixture="$notes_clear"
merge_run emma --sha "$REVIEWED_SHA"
if [[ $RC -ne 0 && "$OUT" == *'triggered reviewer'* && "$OUT" == *'maya'* &&
      "$OUT" == *'persistence-crud'* && "$OUT" != *'[MERGE-RECORD] TRIGGER-SELF'* ]] &&
   ! grep -q 'PUT:' "$MERGE_CALL_LOG"; then
  pass "G2 non-author bound reviewer missing still refuses approvals_triggered_reviewer (no waiver)"
else
  fail "G2 got rc=$RC out=$OUT"
fi

# G3 (AC3, merge path): the author is the ONLY security-path reviewer. Dropping
# the author would leave an EMPTY security requirement, so the merge path
# refuses loudly (security_reviewer_set_invalid) — never a silent empty security
# set. NOTE (review round, Grace note 139703): this refusal comes from the
# pre-existing up-front security_reviewers() validation, so G3 does NOT pin the
# effective() security-path guard. That guard is load-bearing on the STATUS path
# and is pinned by G5 (which goes red when the guard is disabled).
mr_author_fixture=maya.phanes
changes_fixture='{"changes":[{"old_path":"scripts/oelite-gitlab.sh","new_path":"scripts/oelite-gitlab.sh"}]}'
merge_run emma --sha "$REVIEWED_SHA"
if [[ $RC -ne 0 && "$OUT" == *'security_reviewer_set_invalid'* ]] &&
   ! grep -q 'PUT:' "$MERGE_CALL_LOG"; then
  pass "G3 author==only security-path reviewer: merge path refuses security_reviewer_set_invalid"
else
  fail "G3 got rc=$RC out=$OUT"
fi

# G3b (security-path reasoning): with a DISTINCT non-author security reviewer
# configured, the author is dropped from security-path like any other rule and
# the remaining independent reviewer satisfies it — recorded as TRIGGER-SELF.
mr_author_fixture=maya.phanes
approvals_fixture='{"approvals_required": 0, "approved_by": [{"user": {"username": "grace.phanes"}, "approved_at": "2026-11-24T12:00:00Z"}, {"user": {"username": "felix.phanes"}, "approved_at": "2026-11-24T12:00:00Z"}]}'
OELITE_SECURITY_REVIEWERS='grace' merge_run emma --sha "$REVIEWED_SHA"
if [[ $RC -eq 0 && "$OUT" == *'[OK] MR !999 merged by emma'* &&
      "$OUT" == *'TRIGGER-SELF security-path maya scripts/oelite-gitlab.sh'* ]] &&
   grep -q 'PUT:' "$MERGE_CALL_LOG"; then
  pass "G3b distinct non-author security reviewer remains; author dropped with TRIGGER-SELF"
else
  fail "G3b got rc=$RC out=$OUT"
fi

# G4 (AC4): mr-status reports the SAME waiver (no deficit for the author-bound
# rule) and still reports every other deficit (olivia on the validation path).
mr_author_fixture=maya.phanes
changes_fixture='{"changes":[{"old_path":"core/Origin.Data/LlmIntegration/LlmSessionRepository.cs","new_path":"core/Origin.Data/LlmIntegration/LlmSessionRepository.cs"},{"old_path":"src/Api/RequestValidator.cs","new_path":"src/Api/RequestValidator.cs"}]}'
approvals_fixture='{"approvals_required": 0, "approved_by": [{"user": {"username": "grace.phanes"}, "approved_at": "2026-11-24T12:00:00Z"}, {"user": {"username": "felix.phanes"}, "approved_at": "2026-11-24T12:00:00Z"}]}'
notes_fixture="$notes_clear"
OUT=$(OELITE_SECURITY_REVIEWERS='grace' cmd_mr_status oelite/test/project 999 2>&1) || true
if [[ "$OUT" == *'WAIVED: triggered reviewer maya'* && "$OUT" == *'persistence-crud'* &&
      "$OUT" == *'DEFICIT: triggered reviewer olivia'* && "$OUT" == *'validation-endpoint'* &&
      "$OUT" != *'DEFICIT: triggered reviewer maya'* ]]; then
  pass "G4 mr-status reports the author-bound waiver and still reports other deficits"
else
  fail "G4 got: $OUT"
fi
mr_author_fixture=""
changes_fixture='{"changes":[{"old_path":"src/readme.md","new_path":"src/readme.md"}]}'
approvals_fixture='{"approvals_required": 0, "approved_by": [{"user": {"username": "grace.phanes"}, "approved_at": "2026-11-24T12:00:00Z"}, {"user": {"username": "felix.phanes"}, "approved_at": "2026-11-24T12:00:00Z"}]}'
notes_fixture="$notes_clear"

# G5 (Finding 1, Grace note 139703) — THE guard pin. Author == the only
# security-path reviewer, exercised on the STATUS path. `mr-status` must report
# the requirement it will NOT waive (`DEFICIT: triggered reviewer maya` naming
# security-path) and must NOT emit a `WAIVED: triggered reviewer maya` line.
# This is the branch effective()'s `security-path` never-empty guard protects;
# with the guard disabled the status path emits TRIGGER-SELF (a waiver) while
# the merge path still refuses security_reviewer_set_invalid — the divergence
# this change exists to prevent. Mutation-confirmed red without the guard.
mr_author_fixture=maya.phanes
changes_fixture='{"changes":[{"old_path":"scripts/oelite-gitlab.sh","new_path":"scripts/oelite-gitlab.sh"}]}'
OUT=$(cmd_mr_status oelite/test/project 999 2>&1) || true
if [[ "$OUT" == *'DEFICIT: triggered reviewer maya'* && "$OUT" == *'security-path'* &&
      "$OUT" != *'WAIVED: triggered reviewer maya'* ]]; then
  pass "G5 mr-status reports the author-only security requirement as a DEFICIT, never a waiver"
else
  fail "G5 got: $OUT"
fi

# G5b (no status/merge divergence for that shape): the merge path for the SAME
# evidence refuses security_reviewer_set_invalid. Status and merge agree that the
# security requirement is unmet; neither waives it.
merge_run emma --sha "$REVIEWED_SHA"
if [[ $RC -ne 0 && "$OUT" == *'security_reviewer_set_invalid'* ]] &&
   ! grep -q 'PUT:' "$MERGE_CALL_LOG"; then
  pass "G5b same shape: merge refuses security_reviewer_set_invalid (no divergence, no PUT)"
else
  fail "G5b got rc=$RC out=$OUT"
fi

# G6 (Finding 2, Grace note 139703): a RENAME touches two genuinely different
# matching paths, so it must produce one TRIGGER-SELF record PER PATH (not one
# deduped away, and not silently collapsed to a single path).
mr_author_fixture=maya.phanes
changes_fixture='{"changes":[{"old_path":"core/Apex/Persistence/OldRepository.cs","new_path":"core/Apex/Persistence/NewRepository.cs"}]}'
approvals_fixture='{"approvals_required": 0, "approved_by": [{"user": {"username": "grace.phanes"}, "approved_at": "2026-11-24T12:00:00Z"}, {"user": {"username": "felix.phanes"}, "approved_at": "2026-11-24T12:00:00Z"}]}'
OELITE_SECURITY_REVIEWERS='grace' merge_run emma --sha "$REVIEWED_SHA"
g6_merge_records=$(grep -c '^\[MERGE-RECORD\] TRIGGER-SELF' <<< "$OUT" || true)
if [[ $RC -eq 0 && "$OUT" == *'[OK] MR !999 merged by emma'* &&
      "$OUT" == *'TRIGGER-SELF persistence-crud maya core/Apex/Persistence/OldRepository.cs'* &&
      "$OUT" == *'TRIGGER-SELF persistence-crud maya core/Apex/Persistence/NewRepository.cs'* &&
      "$g6_merge_records" -eq 2 ]] &&
   grep -q 'TRIGGER-SELF persistence-crud maya core/Apex/Persistence/OldRepository.cs' "$MERGE_NOTE_LOG" &&
   grep -q 'TRIGGER-SELF persistence-crud maya core/Apex/Persistence/NewRepository.cs' "$MERGE_NOTE_LOG"; then
  pass "G6 rename: two distinct matching paths yield TWO per-path TRIGGER-SELF records"
else
  fail "G6 got rc=$RC records=$g6_merge_records out=$OUT"
fi

# ────────────────────────────────────────────────────────────────────
# Part B4b-251 — #251 / BUG-234: the security-reviewer SET is validated only
# when a changed path actually matches security_patterns()
# ────────────────────────────────────────────────────────────────────
print "\nPart B4b-251 — security reviewer set scoped to security-touching diffs"
# The gap #247 left: auth/maya + a diff that touches NO security path. Before
# #251 the set guard ran at the top of triggered_rules(), so every maya-authored
# MR was refused security_reviewer_set_invalid while mr-status called it clean.
# Z1/Z2 pin the non-security shape (proceed + clean), Z3/Z4 the security shape
# (refuse + deficit, unchanged), Z5 the distinct-reviewer path (proceed), and Z6
# the non-maya control. OELITE_SECURITY_REVIEWERS is unset for Z1-Z4/Z6.
notes_fixture="$notes_clear"

# Z1 (AC1): author maya, diff matches persistence-crud only (NOT security-path),
# two distinct non-author exact-head approvals -> PROCEED, no set refusal.
mr_author_fixture=maya.phanes
changes_fixture='{"changes":[{"old_path":"core/Origin.Data/LlmIntegration/LlmOneTimePageRepository.cs","new_path":"core/Origin.Data/LlmIntegration/LlmOneTimePageRepository.cs"}]}'
approvals_fixture='{"approvals_required": 0, "approved_by": [{"user": {"username": "grace.phanes"}, "approved_at": "2026-11-24T12:00:00Z"}, {"user": {"username": "felix.phanes"}, "approved_at": "2026-11-24T12:00:00Z"}]}'
merge_run emma --sha "$REVIEWED_SHA"
z_merge_out=$(<"$MERGE_CALL_LOG")
if [[ $RC -eq 0 && "$OUT" == *'[OK] MR !999 merged by emma'* &&
      "$OUT" != *'security_reviewer_set_invalid'* ]] &&
   grep -q 'PUT:' "$MERGE_CALL_LOG"; then
  pass "Z1 author==maya, diff touches NO security path: mr-merge proceeds (no set refusal, PUT sent)"
else
  fail "Z1 got rc=$RC out=$OUT calls=$z_merge_out"
fi

# Z2 (AC3, status side): the SAME evidence through mr-status is clean — no
# security deficit and no set refusal. This is the other half of Z1.
OUT=$(cmd_mr_status oelite/test/project 999 2>&1) || true
if [[ "$OUT" != *'security_reviewer_set_invalid'* && "$OUT" != *'DEFICIT: triggered reviewer maya'* &&
      "$OUT" != *'DEFICIT_EVIDENCE security'* ]]; then
  pass "Z2 mr-status agrees: same non-security shape reports no security deficit"
else
  fail "Z2 got: $OUT"
fi

# Z3 (AC2, merge side): author maya, diff DOES touch a security path, and no
# distinct non-author security reviewer exists -> unchanged refusal, no PUT.
mr_author_fixture=maya.phanes
changes_fixture='{"changes":[{"old_path":"scripts/oelite-gitlab.sh","new_path":"scripts/oelite-gitlab.sh"}]}'
merge_run emma --sha "$REVIEWED_SHA"
if [[ $RC -ne 0 && "$OUT" == *'security_reviewer_set_invalid'* ]] &&
   ! grep -q 'PUT:' "$MERGE_CALL_LOG"; then
  pass "Z3 author==maya, diff touches a security path: still refuses security_reviewer_set_invalid (no PUT)"
else
  fail "Z3 got rc=$RC out=$OUT"
fi

# Z4 (AC3, status side): the SAME security-path evidence is a DEFICIT for
# mr-status — status and merge agree that the security requirement is unmet.
OUT=$(cmd_mr_status oelite/test/project 999 2>&1) || true
if [[ "$OUT" == *'DEFICIT: triggered reviewer maya'* && "$OUT" == *'security-path'* &&
      "$OUT" != *'WAIVED: triggered reviewer maya'* ]]; then
  pass "Z4 mr-status agrees: security-path shape reports the maya deficit (never a waiver)"
else
  fail "Z4 got: $OUT"
fi

# Z5 (AC2 cont.): a distinct non-author security reviewer (grace) is configured
# and consents -> PROCEED, exactly as before the scoping change.
mr_author_fixture=maya.phanes
approvals_fixture='{"approvals_required": 0, "approved_by": [{"user": {"username": "grace.phanes"}, "approved_at": "2026-11-24T12:00:00Z"}, {"user": {"username": "felix.phanes"}, "approved_at": "2026-11-24T12:00:00Z"}]}'
OELITE_SECURITY_REVIEWERS='grace' merge_run emma --sha "$REVIEWED_SHA"
if [[ $RC -eq 0 && "$OUT" == *'[OK] MR !999 merged by emma'* &&
      "$OUT" != *'security_reviewer_set_invalid'* ]] &&
   grep -q 'PUT:' "$MERGE_CALL_LOG"; then
  pass "Z5 security path + distinct reviewer grace consenting: proceeds (unchanged)"
else
  fail "Z5 got rc=$RC out=$OUT"
fi

# Z6 (control, AC1 cont.): a NON-maya author on the same non-security diff is
# unchanged — the scoping change must not alter any pre-existing decision. Here
# maya is an ordinary independent reviewer (she authored neither), so her
# exact-head approval satisfies persistence-crud and the merge proceeds.
mr_author_fixture=daniel.phanes
changes_fixture='{"changes":[{"old_path":"core/Origin.Data/LlmIntegration/LlmOneTimePageRepository.cs","new_path":"core/Origin.Data/LlmIntegration/LlmOneTimePageRepository.cs"}]}'
approvals_fixture='{"approvals_required": 0, "approved_by": [{"user": {"username": "grace.phanes"}, "approved_at": "2026-11-24T12:00:00Z"}, {"user": {"username": "maya.phanes"}, "approved_at": "2026-11-24T12:00:00Z"}]}'
merge_run emma --sha "$REVIEWED_SHA"
if [[ $RC -eq 0 && "$OUT" == *'[OK] MR !999 merged by emma'* &&
      "$OUT" != *'security_reviewer_set_invalid'* ]] &&
   grep -q 'PUT:' "$MERGE_CALL_LOG"; then
  pass "Z6 non-maya author, same non-security diff: proceeds (unchanged)"
else
  fail "Z6 got rc=$RC out=$OUT"
fi
mr_author_fixture=""
changes_fixture='{"changes":[{"old_path":"src/readme.md","new_path":"src/readme.md"}]}'
approvals_fixture='{"approvals_required": 0, "approved_by": [{"user": {"username": "grace.phanes"}, "approved_at": "2026-11-24T12:00:00Z"}, {"user": {"username": "felix.phanes"}, "approved_at": "2026-11-24T12:00:00Z"}]}'
notes_fixture="$notes_clear"

# D14 (#190b precision): an incidental red-pipeline mention in a DIFFERENT
# sentence does not scope a withhold for an unrelated reason.
F=$(fixture "$(note 320 2026-11-25T22:45:00Z maya.phanes "Verdict: PASS at $REVIEWED_SHA

Approval withheld until the security addendum lands; pipeline is not green.")")
OUT=$(gate "$REVIEWED_SHA" "$F")
if [[ "$OUT" == REFUSE* ]]; then
  pass "D14 withhold citing an unrelated reason + separate pipeline mention still refuses"
else
  fail "D14 got: $OUT"
fi

# D15 (#190b precision): the withhold and the pipeline qualifier in ONE
# sentence stay suppressed (apex !648 shape, unchanged behaviour).
F=$(fixture "$(note 321 2026-11-25T22:46:00Z maya.phanes "Verdict: PASS at $REVIEWED_SHA

Head pipeline 19999 remains failed at this SHA, so approval withheld at this head.")")
gate_allows "$(gate "$REVIEWED_SHA" "$F")" \
  "D15 same-sentence pipeline-scoped withhold stays CI commentary"

# ────────────────────────────────────────────────────────────────────
print "\nPart B4c — #190 AC4 reviewer exception (Emma #190 note 132808)"

# The exception waives a SINGLE triggered reviewer's UNAVAILABILITY for <= 24h,
# emma-only, recorded durably, and bound to the reviewed SHA. It never weakens
# the verdict gate, the two-distinct-approval coverage floor, the security-path
# rule, or a recorded withhold. Cases run against the Part B transport stubs.
changes_fixture='{"changes":[{"old_path":"src/Query/OrderProjection.cs","new_path":"src/Query/OrderProjection.cs"}]}'
approvals_fixture='{"approvals_required": 0, "approved_by": [{"user": {"username": "grace.phanes"}, "approved_at": "2026-11-24T12:00:00Z"}, {"user": {"username": "felix.phanes"}, "approved_at": "2026-11-24T12:00:00Z"}]}'
notes_fixture="$notes_clear"
notes_page2=""; notes_full=0; notes_http=200; changes_http=200
mr_author_fixture=""

# E1 (refusal 1): a non-emma caller is refused BEFORE any request.
merge_run ethan --sha "$REVIEWED_SHA" --reviewer-exception victor 12 "victor OOTO"
if [[ $RC -ne 0 && "$OUT" == *"'ethan' cannot merge"* ]] && [[ ! -s "$MERGE_CALL_LOG" ]]; then
  pass "E1 non-emma caller refuses with zero API requests"
else
  fail "E1 got rc=$RC calls=$(cat "$MERGE_CALL_LOG") out=$OUT"
fi

# E2 (refusal 2): absent or empty compensating-control text refuses.
merge_run emma --sha "$REVIEWED_SHA" --reviewer-exception victor 12
if [[ $RC -ne 0 && "$OUT" == *'requires non-empty compensating-control text'* ]] && [[ ! -s "$MERGE_CALL_LOG" ]]; then
  pass "E2 absent compensating control refuses before any request"
else
  fail "E2a got rc=$RC out=$OUT"
fi
merge_run emma --sha "$REVIEWED_SHA" --reviewer-exception victor 12 ""
if [[ $RC -ne 0 && "$OUT" == *'requires non-empty compensating-control text'* ]] && [[ ! -s "$MERGE_CALL_LOG" ]]; then
  pass "E2b empty compensating control refuses before any request"
else
  fail "E2b got rc=$RC out=$OUT"
fi

# E3 (refusal 3): an absent, non-integer, non-positive, or >24h window refuses.
merge_run emma --sha "$REVIEWED_SHA" --reviewer-exception victor abc "control"
if [[ $RC -ne 0 && "$OUT" == *'must be a positive integer number of hours'* ]] && [[ ! -s "$MERGE_CALL_LOG" ]]; then
  pass "E3a non-integer window refuses before any request"
else
  fail "E3a got rc=$RC out=$OUT"
fi
merge_run emma --sha "$REVIEWED_SHA" --reviewer-exception victor 0 "control"
if [[ $RC -ne 0 && "$OUT" == *'must be a positive integer number of hours'* ]] && [[ ! -s "$MERGE_CALL_LOG" ]]; then
  pass "E3b non-positive window refuses before any request"
else
  fail "E3b got rc=$RC out=$OUT"
fi
merge_run emma --sha "$REVIEWED_SHA" --reviewer-exception victor 25 "control"
if [[ $RC -ne 0 && "$OUT" == *'exceeds the 24h maximum'* ]] && [[ ! -s "$MERGE_CALL_LOG" ]]; then
  pass "E3c window greater than 24h refuses before any request"
else
  fail "E3c got rc=$RC out=$OUT"
fi
merge_run emma --sha "$REVIEWED_SHA" --reviewer-exception victor
if [[ $RC -ne 0 && "$OUT" == *'must be a positive integer number of hours'* ]] && [[ ! -s "$MERGE_CALL_LOG" ]]; then
  pass "E3d absent window refuses before any request"
else
  fail "E3d got rc=$RC out=$OUT"
fi

# E4: the merge authority (emma) can never be the waived reviewer.
merge_run emma --sha "$REVIEWED_SHA" --reviewer-exception emma 12 "control"
if [[ $RC -ne 0 && "$OUT" == *'cannot be the waived reviewer'* ]] && [[ ! -s "$MERGE_CALL_LOG" ]]; then
  pass "E4 --reviewer-exception emma refuses (merge authority)"
else
  fail "E4 got rc=$RC out=$OUT"
fi

# E5 (refusal 4): a recorded WITHHOLDING verdict at the reviewed head is never
# overridden by an exception — HOLD and undischarged CONDITIONAL both refuse.
changes_fixture='{"changes":[{"old_path":"src/Api/RequestValidator.cs","new_path":"src/Api/RequestValidator.cs"}]}'
notes_fixture=$(fixture \
  "$(note 401 2026-11-26T10:00:00Z grace.phanes '## PASS')" \
  "$(note 402 2026-11-26T10:05:00Z olivia.phanes '## HOLD: release checklist open')")
merge_run emma --sha "$REVIEWED_SHA" --reviewer-exception olivia 4 "checklist tracked in issue 190"
if [[ $RC -ne 0 && "$OUT" == *'cannot override a recorded withhold'* && "$OUT" == *'active HOLD verdict from olivia'* ]] && ! grep -q 'PUT:' "$MERGE_CALL_LOG"; then
  pass "E5a exception never overrides the named reviewer's recorded HOLD (no PUT)"
else
  fail "E5a got rc=$RC out=$OUT"
fi
notes_fixture=$(fixture \
  "$(note 403 2026-11-26T10:00:00Z grace.phanes '## PASS')" \
  "$(note 404 2026-11-26T10:05:00Z olivia.phanes '## CONDITIONAL: E2E evidence attached')")
merge_run emma --sha "$REVIEWED_SHA" --reviewer-exception olivia 4 "checklist tracked in issue 190"
if [[ $RC -ne 0 && "$OUT" == *'cannot override a recorded withhold'* && "$OUT" == *'undischarged CONDITIONAL verdict'* ]] && ! grep -q 'PUT:' "$MERGE_CALL_LOG"; then
  pass "E5b exception never overrides the named reviewer's undischarged CONDITIONAL (no PUT)"
else
  fail "E5b got rc=$RC out=$OUT"
fi

# E6 (refusal 5): NO security exception — maya on a security-triggered path
# refuses even when maya has already recorded a clearing verdict at the head.
changes_fixture='{"changes":[{"old_path":"origin-auth/Service/CredentialStore.cs","new_path":"origin-auth/Service/CredentialStore.cs"}]}'
notes_fixture=$(fixture "$(note 405 2026-11-26T10:00:00Z maya.phanes "Verdict: PASS at $REVIEWED_SHA")")
merge_run emma --sha "$REVIEWED_SHA" --reviewer-exception maya 6 "backup security reviewer on call"
if [[ $RC -ne 0 && "$OUT" == *'There is NO security exception'* && "$OUT" == *'maya'* ]] && ! grep -q 'PUT:' "$MERGE_CALL_LOG"; then
  pass "E6 maya on a security-triggered path refuses (no security exception, no PUT)"
else
  fail "E6 got rc=$RC out=$OUT"
fi

# E7 (positive control): a valid exception waives ONE unavailable triggered
# reviewer (victor, query path) and the merge proceeds with every other gate
# satisfied. The record line is echoed in the exact ratified shape and the SAME
# line is appended to the MR as a durable note.
changes_fixture='{"changes":[{"old_path":"src/Query/OrderProjection.cs","new_path":"src/Query/OrderProjection.cs"}]}'
notes_fixture=$(fixture "$(note 406 2026-11-26T10:00:00Z grace.phanes '## PASS')")
merge_run emma --sha "$REVIEWED_SHA" --reviewer-exception victor 12 "victor OOTO; no approval cast before leave"
if [[ $RC -eq 0 && "$OUT" == *'[OK] MR !999 merged by emma'* ]] &&
   print -r -- "$OUT" | grep -Eq '^\[MERGE-RECORD\] EXCEPTION reviewer=victor until=[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z control=victor OOTO; no approval cast before leave$' &&
   grep -q 'EXCEPTION reviewer=victor until=' "$MERGE_NOTE_LOG" &&
   [[ "$OUT" == *'EXCEPTION:      recorded in merge note'* ]] &&
   grep -q 'PUT:' "$MERGE_CALL_LOG"; then
  pass "E7 exception recorded in the ratified line shape and appended to the MR, merge proceeds"
else
  fail "E7 got rc=$RC out=$OUT note=$(cat "$MERGE_NOTE_LOG" 2>/dev/null)"
fi

# E9: the durable exception note is fenced, so caller-supplied control text
# (here containing "no approval") is never verdict evidence. Replaying the
# captured note body as an emma note must not create a HOLD.
if [[ -s "$MERGE_NOTE_LOG" ]]; then
  exc_note_body=$(python3 -c 'import json,sys
try:
    print(json.load(open(sys.argv[1]))["body"])
except Exception:
    sys.exit(1)' "$MERGE_NOTE_LOG") || exc_note_body=""
fi
F=$(fixture \
  "$(note 407 2026-11-26T12:00:00Z emma.phanes "$exc_note_body")" \
  "$(note 408 2026-11-26T12:01:00Z grace.phanes '## PASS')")
gate_allows "$(gate "$REVIEWED_SHA" "$F")" \
  "E9 the durable exception note is fenced and never verdict evidence"

# E7b: the flag is recorded even when the named reviewer turns out to be
# already satisfied by a clearing exact-head verdict (the waiver is unused).
changes_fixture='{"changes":[{"old_path":"src/Api/RequestValidator.cs","new_path":"src/Api/RequestValidator.cs"}]}'
notes_fixture=$(fixture \
  "$(note 409 2026-11-26T10:00:00Z grace.phanes '## PASS')" \
  "$(note 410 2026-11-26T10:01:00Z olivia.phanes "Verdict: PASS at $REVIEWED_SHA")")
merge_run emma --sha "$REVIEWED_SHA" --reviewer-exception olivia 4 "olivia on leave; verdict already recorded"
if [[ $RC -eq 0 && "$OUT" == *'[OK] MR !999 merged by emma'* ]] &&
   print -r -- "$OUT" | grep -Eq '^\[MERGE-RECORD\] EXCEPTION reviewer=olivia until=[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z control=olivia on leave; verdict already recorded$'; then
  pass "E7b exception recorded when the named reviewer is already satisfied (merge proceeds)"
else
  fail "E7b got rc=$RC out=$OUT"
fi

# E10: exactly ONE reviewer is waived. Two triggered rules fire (victor waive,
# olivia still missing) — the exception must not cover the second reviewer.
changes_fixture='{"changes":[{"old_path":"src/Api/RequestValidator.cs","new_path":"src/Api/RequestValidator.cs"},{"old_path":"src/Query/OrderProjection.cs","new_path":"src/Query/OrderProjection.cs"}]}'
notes_fixture="$notes_clear"
merge_run emma --sha "$REVIEWED_SHA" --reviewer-exception victor 12 "victor OOTO"
if [[ $RC -ne 0 && "$OUT" == *'olivia'* && "$OUT" == *'validation-endpoint'* ]] && ! grep -q 'PUT:' "$MERGE_CALL_LOG"; then
  pass "E10 exception waives only the named reviewer; a second missing trigger still refuses (no PUT)"
else
  fail "E10 got rc=$RC out=$OUT"
fi

# E11: the exception never lowers the two-distinct-approval coverage floor.
changes_fixture='{"changes":[{"old_path":"src/Query/OrderProjection.cs","new_path":"src/Query/OrderProjection.cs"}]}'
notes_fixture="$notes_clear"
approvals_fixture='{"approvals_required": 0, "approved_by": [{"user": {"username": "grace.phanes"}, "approved_at": "2026-11-24T12:00:00Z"}]}'
merge_run emma --sha "$REVIEWED_SHA" --reviewer-exception victor 12 "victor OOTO"
if [[ $RC -ne 0 && "$OUT" == *'merge gate requires >= 2 distinct non-author, non-merge-authority approvals'* ]] && ! grep -q 'PUT:' "$MERGE_CALL_LOG"; then
  pass "E11 exception never lowers the two-distinct-approval coverage floor (no PUT)"
else
  fail "E11 got rc=$RC out=$OUT"
fi
approvals_fixture='{"approvals_required": 0, "approved_by": [{"user": {"username": "grace.phanes"}, "approved_at": "2026-11-24T12:00:00Z"}, {"user": {"username": "felix.phanes"}, "approved_at": "2026-11-24T12:00:00Z"}]}'

# E8 (refusal 6): the exception is bound to the reviewed SHA. The transport
# stub returns a MOVED head on the re-read that follows exception recording, so
# the merge refuses with no PUT. E8b is the positive control under the SAME
# stub (head unchanged → merge proceeds), proving the refusal is the head move.
exc_moved_sha='abcdef0123456789abcdef0123456789abcdef01'
exc_mr_gets=0
exc_move_after_record=0
api_get() {
  if [[ "$1" == "/user" ]]; then
    print -r -- "GET:/user" >> "$MERGE_IDENTITY_LOG"
    _API_STATUS=200
    _API_RESPONSE='{"username":"emma.phanes","id":7}'
    return 0
  fi
  print -r -- "GET:$1" >> "$MERGE_CALL_LOG"
  case "$1" in
    */merge_requests/999)
      exc_mr_gets=$((exc_mr_gets + 1))
      local returned_sha="$server_sha"
      if (( exc_move_after_record == 1 && exc_mr_gets >= 2 )); then
        returned_sha="$exc_moved_sha"
      fi
      _API_STATUS=200
      _API_RESPONSE="{\"sha\": \"$returned_sha\", \"head_pipeline\": {\"status\": \"$pipeline_status\", \"sha\": \"$pipeline_sha\", \"created_at\": \"2026-11-24T12:00:00Z\"}, \"author\": {\"username\": \"${mr_author_fixture:-daniel.phanes}\"}, \"diff_refs\": {\"head_sha\": \"$returned_sha\"}}"
      return 0 ;;
    */approvals)
      _API_STATUS=200
      _API_RESPONSE="$approvals_fixture"
      return 0 ;;
    */changes)
      _API_STATUS="${changes_http:-200}"
      _API_RESPONSE="$changes_fixture"
      return 0 ;;
    */notes*)
      notes_page=$((notes_page + 1))
      _API_STATUS="$notes_http"
      _API_RESPONSE="$(<"$notes_fixture")"
      return 0 ;;
    *)
      _API_STATUS=200
      _API_RESPONSE='{}'
      return 0 ;;
  esac
}

changes_fixture='{"changes":[{"old_path":"src/Query/OrderProjection.cs","new_path":"src/Query/OrderProjection.cs"}]}'
notes_fixture=$(fixture "$(note 411 2026-11-26T10:00:00Z grace.phanes '## PASS')")
exc_mr_gets=0
exc_move_after_record=1
merge_run emma --sha "$REVIEWED_SHA" --reviewer-exception victor 12 "victor OOTO"
exc_move_after_record=0
if [[ $RC -ne 0 && "$OUT" == *'moved after the reviewer exception was recorded'* ]] &&
   [[ "$(grep -c 'GET:/projects/oelite%2Ftest%2Fproject/merge_requests/999$' "$MERGE_CALL_LOG")" -ge 2 ]] &&
   ! grep -q 'PUT:' "$MERGE_CALL_LOG"; then
  pass "E8 head move after the exception is recorded refuses the merge (no PUT)"
else
  fail "E8 got rc=$RC out=$OUT calls=$(cat "$MERGE_CALL_LOG")"
fi

exc_mr_gets=0
exc_move_after_record=0
merge_run emma --sha "$REVIEWED_SHA" --reviewer-exception victor 12 "victor OOTO"
if [[ $RC -eq 0 && "$OUT" == *'[OK] MR !999 merged by emma'* ]] && grep -q 'PUT:' "$MERGE_CALL_LOG"; then
  pass "E8b positive control: unchanged head under the same stub merges (re-read count > 1)"
else
  fail "E8b got rc=$RC out=$OUT"
fi

# ────────────────────────────────────────────────────────────────────
# B38 (#197): mr-undraft clears the draft flag by rewriting the TITLE (this
# GitLab drives draft from the "Draft: " prefix and rejects a bare `draft`
# field with HTTP 400 — evidence 132294). The PUT body must carry an ACCEPTED
# parameter (`title`) and NO `draft` key; the response readback confirms
# draft=false at the same SHA with the prefix stripped.
# LIVE-PATH MANUAL VERIFICATION (documented; no network in this suite): after
# merge, run `oelite-gitlab.sh mr-undraft <project> <iid> emma --expect-sha
# <head>` against a real "Draft: "-prefixed MR and confirm GitLab returns 200
# with the title prefix removed — the exact shape asserted offline below.
undraft_mr='{"iid":"888","state":"opened","draft":true,"title":"Draft: wrapper verdict gate bundle","sha":"'"$REVIEWED_SHA"'","author":{"username":"ethan.phanes"},"head_pipeline":{"id":9,"status":"success","sha":"'"$REVIEWED_SHA"'","created_at":"2026-11-24T12:00:00Z"},"diff_refs":{"head_sha":"'"$REVIEWED_SHA"'"}}'
undraft_undrafted='{"iid":"888","state":"opened","draft":false,"title":"wrapper verdict gate bundle","sha":"'"$REVIEWED_SHA"'","author":{"username":"ethan.phanes"},"head_pipeline":{"id":9,"status":"success","sha":"'"$REVIEWED_SHA"'","created_at":"2026-11-24T12:00:00Z"},"diff_refs":{"head_sha":"'"$REVIEWED_SHA"'"}}'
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
    _API_RESPONSE="${UNDRAFT_PUT_RESPONSE:-$undraft_undrafted}"
    return 0
  fi
  _API_STATUS=500; _API_RESPONSE='{}'; return 0
}
UNDRAFT_MR_STATE="$undraft_mr"
UNDRAFT_PUT_RESPONSE="$undraft_undrafted"
RC=0
OUT=$(cmd_mr_undraft oelite/test/project 888 emma --expect-sha "$REVIEWED_SHA" 2>&1) || RC=$?
if [[ $RC -eq 0 && "$OUT" == *'draft flag cleared'* ]] &&
   python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); sys.exit(0 if d.get("title") == "wrapper verdict gate bundle" and "draft" not in d else 1)' "$undraft_undraft_log" 2>/dev/null; then
  pass "B38 #197 mr-undraft sends a title-only accepted-parameter PUT (no bare draft field) and confirms the readback"
else
  fail "B38 got rc=$RC out=$OUT payload=$(cat "$undraft_undraft_log" 2>/dev/null)"
fi

# B39 (#197): already un-drafted is an idempotent no-op success with NO write.
UNDRAFT_MR_STATE="$undraft_undrafted"
: > "$undraft_undraft_log"
RC=0
OUT=$(cmd_mr_undraft oelite/test/project 888 emma 2>&1) || RC=$?
if [[ $RC -eq 0 && "$OUT" == *'already un-drafted'* ]] && [[ ! -s "$undraft_undraft_log" ]]; then
  pass "B39 #197 already un-drafted is an idempotent success with no PUT"
else
  fail "B39 got rc=$RC out=$OUT"
fi

# B40 (#197): a merged MR refuses naming the state; no PUT.
UNDRAFT_MR_STATE="$undraft_merged"
RC=0
: > "$undraft_undraft_log"
OUT=$(cmd_mr_undraft oelite/test/project 888 emma 2>&1) || RC=$?
if [[ $RC -ne 0 && "$OUT" == *'is merged; the draft flag cannot be cleared'* ]] && [[ ! -s "$undraft_undraft_log" ]]; then
  pass "B40 #197 merged MR refuses"
else
  fail "B40 got rc=$RC out=$OUT"
fi

# B41 (#197): head-SHA mismatch refuses fail-closed.
UNDRAFT_MR_STATE="$undraft_mr"
RC=0
: > "$undraft_undraft_log"
OUT=$(cmd_mr_undraft oelite/test/project 888 emma --expect-sha "$OLD_SHA" 2>&1) || RC=$?
if [[ $RC -ne 0 && "$OUT" == *'head SHA mismatch'* ]] && [[ ! -s "$undraft_undraft_log" ]]; then
  pass "B41 #197 expect-sha mismatch refuses with no change sent"
else
  fail "B41 got rc=$RC out=$OUT"
fi

# B42 (#197): a caller that is neither the author nor an authorized role
# refuses before any write.
RC=0
: > "$undraft_undraft_log"
OUT=$(cmd_mr_undraft oelite/test/project 888 felix --expect-sha "$REVIEWED_SHA" 2>&1) || RC=$?
if [[ $RC -ne 0 && "$OUT" == *'neither the MR author'* ]] && [[ ! -s "$undraft_undraft_log" ]]; then
  pass "B42 #197 unauthorized caller refuses"
else
  fail "B42 got rc=$RC out=$OUT"
fi

# B40-PC (#197 positive control, ported from the parked #196 lane — test only):
# the same predicate and command with the write log deliberately poisoned. The
# refusal clauses must still hold and the `[[ ! -s ]]` guard must now report
# non-empty; if this case passes, the B40-B42 no-write assertions are not
# vacuous.
UNDRAFT_MR_STATE="$undraft_merged"
RC=0
: > "$undraft_undraft_log"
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
   python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); sys.exit(0 if d.get("title","").startswith("wrapper verdict") and "draft" not in d else 1)' "$undraft_undraft_log" 2>/dev/null; then
  pass "B44 #197 --normalize-title strips the Draft: prefix in the same title-only PUT"
else
  fail "B44 got rc=$RC out=$OUT payload=$(cat "$undraft_undraft_log" 2>/dev/null)"
fi

# B45 (#197): draft reported true but the title carries NO recognized prefix —
# the verb cannot clear the draft via a title rewrite, so it refuses
# fail-closed rather than reporting a false idempotent success.
undraft_noprefix='{"iid":"888","state":"opened","draft":true,"title":"wrapper verdict gate bundle","sha":"'"$REVIEWED_SHA"'","author":{"username":"ethan.phanes"},"head_pipeline":{"id":9,"status":"success","sha":"'"$REVIEWED_SHA"'","created_at":"2026-11-24T12:00:00Z"},"diff_refs":{"head_sha":"'"$REVIEWED_SHA"'"}}'
UNDRAFT_MR_STATE="$undraft_noprefix"
: > "$undraft_undraft_log"
RC=0
OUT=$(cmd_mr_undraft oelite/test/project 888 emma 2>&1) || RC=$?
if [[ $RC -ne 0 && "$OUT" == *"no recognized 'Draft:' prefix"* ]] && [[ ! -s "$undraft_undraft_log" ]]; then
  pass "B45 #197 draft=true with no title prefix refuses fail-closed with no PUT"
else
  fail "B45 got rc=$RC out=$OUT payload=$(cat "$undraft_undraft_log" 2>/dev/null)"
fi

# B46 (#197): the title remainder is preserved BYTE-EXACT — irregular
# whitespace after the prefix is stripped with the prefix, and any trailing
# whitespace in the remainder survives untouched.
undraft_spaced='{"iid":"888","state":"opened","draft":true,"title":"  Draft:   spaced title  ","sha":"'"$REVIEWED_SHA"'","author":{"username":"ethan.phanes"},"head_pipeline":{"id":9,"status":"success","sha":"'"$REVIEWED_SHA"'","created_at":"2026-11-24T12:00:00Z"},"diff_refs":{"head_sha":"'"$REVIEWED_SHA"'"}}'
undraft_spaced_done='{"iid":"888","state":"opened","draft":false,"title":"spaced title  ","sha":"'"$REVIEWED_SHA"'","author":{"username":"ethan.phanes"},"head_pipeline":{"id":9,"status":"success","sha":"'"$REVIEWED_SHA"'","created_at":"2026-11-24T12:00:00Z"},"diff_refs":{"head_sha":"'"$REVIEWED_SHA"'"}}'
UNDRAFT_MR_STATE="$undraft_spaced"
UNDRAFT_PUT_RESPONSE="$undraft_spaced_done"
: > "$undraft_undraft_log"
RC=0
OUT=$(cmd_mr_undraft oelite/test/project 888 emma 2>&1) || RC=$?
UNDRAFT_PUT_RESPONSE="$undraft_undrafted"
if [[ $RC -eq 0 && "$OUT" == *'draft flag cleared'* ]] &&
   python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); sys.exit(0 if d.get("title") == "spaced title  " and "draft" not in d else 1)' "$undraft_undraft_log" 2>/dev/null; then
  pass "B46 #197 title remainder preserved byte-exact (prefix-only strip)"
else
  fail "B46 got rc=$RC out=$OUT payload=$(cat "$undraft_undraft_log" 2>/dev/null)"
fi

# D16 (#197 hardening, Maya 130376): a push lands between the GET and the PUT.
# The wrapper detects the head change from the PUT readback, RESTORES the draft
# flag on the new head, and refuses with a diagnostic — the new head is never
# presented as reviewed.
undraft_guard_log="$TMPROOT/undraft-guard.log"
undraft_guard_new_sha='abcdef0123456789abcdef0123456789abcdef01'
undraft_guard_payloads=0
api_get() {
  _API_STATUS=200
  _API_RESPONSE="$undraft_mr"
  return 0
}
api_put() {
  undraft_guard_payloads=$((undraft_guard_payloads + 1))
  print -r -- "$3" >> "$undraft_guard_log"
  _API_STATUS=200
  if [[ $undraft_guard_payloads -eq 1 ]]; then
    _API_RESPONSE=$(print -r -- "$undraft_undrafted" | sed "s/$REVIEWED_SHA/$undraft_guard_new_sha/g")
  else
    _API_RESPONSE=$(print -r -- "$undraft_mr" | sed "s/$REVIEWED_SHA/$undraft_guard_new_sha/g")
  fi
  return 0
}
RC=0
OUT=$(cmd_mr_undraft oelite/test/project 888 emma 2>&1) || RC=$?
if [[ $RC -ne 0 && "$OUT" == *'head moved during the draft clear'* &&
      "$OUT" == *'draft flag was RESTORED'* ]] &&
   [[ "$(grep -c '"title"' "$undraft_guard_log")" -eq 2 ]] &&
   grep -q '"title": "Draft: wrapper verdict gate bundle"' "$undraft_guard_log"; then
  pass "D16 mr-undraft restores the draft state via a re-prefixed TITLE when the head moves during the PUT"
else
  fail "D16 got rc=$RC out=$OUT payloads=$(cat "$undraft_guard_log" 2>/dev/null)"
fi

# ────────────────────────────────────────────────────────────────────
# Part F — #217: verdict-gate consent gaps (D1 ambient substitution ban,
# D2 self-verdict supersession validity, D3 security-glob corrections)
# ────────────────────────────────────────────────────────────────────
print "\nPart F — #217 D1/D2/D3: ambient substitution, self-verdict validity, globs"

# Direct `mr_merge_gate approvals` fixtures (the governed gate, not the
# verdict classifier). A security-path diff makes the security-reviewer rule
# fire, so an ambient substitute would visibly re-point the requirement.
d1_mr="$TMPROOT/d1-mr.json"
print -r -- '{"sha":"'"$REVIEWED_SHA"'","head_pipeline":{"status":"success","sha":"'"$REVIEWED_SHA"'","created_at":"2026-11-24T12:00:00Z"},"author":{"username":"daniel.phanes"},"diff_refs":{"head_sha":"'"$REVIEWED_SHA"'"}}' > "$d1_mr"
d1_appr="$TMPROOT/d1-appr.json"
print -r -- '{"approvals_required":0,"approved_by":[{"user":{"username":"grace.phanes"},"approved_at":"2026-11-24T12:00:00Z"},{"user":{"username":"felix.phanes"},"approved_at":"2026-11-24T12:00:00Z"},{"user":{"username":"olivia.phanes"},"approved_at":"2026-11-24T12:00:00Z"}]}' > "$d1_appr"
d1_appr_marcus="$TMPROOT/d1-appr-marcus.json"
print -r -- '{"approvals_required":0,"approved_by":[{"user":{"username":"grace.phanes"},"approved_at":"2026-11-24T12:00:00Z"},{"user":{"username":"felix.phanes"},"approved_at":"2026-11-24T12:00:00Z"},{"user":{"username":"marcus.phanes"},"approved_at":"2026-11-24T12:00:00Z"}]}' > "$d1_appr_marcus"
d1_changes_sec="$TMPROOT/d1-changes-sec.json"
print -r -- '{"changes":[{"old_path":"scripts/oelite-gitlab.sh","new_path":"scripts/oelite-gitlab.sh"}]}' > "$d1_changes_sec"
d1_clearing="$TMPROOT/d1-clearing.txt"
: > "$d1_clearing"

# F1 (#217 D1, approvals site): the ambient variable set WITHOUT the flag
# refuses with a recorded line — it never re-points the reviewer.
export OELITE_SECURITY_REVIEWER_SUBSTITUTE=olivia
OUT=$(mr_merge_gate approvals "$d1_mr" "$d1_appr" "$d1_changes_sec" "$d1_clearing" "" 2>/dev/null)
unset OELITE_SECURITY_REVIEWER_SUBSTITUTE
if [[ "$OUT" == 'REFUSE substitute_reviewer_ambient olivia' ]]; then
  pass "F1 ambient substitute without flag refuses with a recorded line (approvals gate, #217 D1)"
else
  fail "F1 got: $OUT"
fi

# F2 (#217 D1): an ambient value equal to the explicit flag value IS the
# sanctioned flag-derived channel — the merge proceeds and records it.
export OELITE_SECURITY_REVIEWER_SUBSTITUTE=marcus
OUT=$(mr_merge_gate approvals "$d1_mr" "$d1_appr_marcus" "$d1_changes_sec" "$d1_clearing" "marcus" 2>/dev/null)
unset OELITE_SECURITY_REVIEWER_SUBSTITUTE
if grep -qx 'PROCEED' <<< "$OUT" && [[ "$OUT" == *'SECURITY_SUBSTITUTION marcus'* ]]; then
  pass "F2 ambient==explicit flag value proceeds and records the substitution (sanctioned channel)"
else
  fail "F2 got: $OUT"
fi

# F3 (#217 D1): the explicit flag alone (no ambient) still substitutes.
OUT=$(mr_merge_gate approvals "$d1_mr" "$d1_appr_marcus" "$d1_changes_sec" "$d1_clearing" "marcus" 2>/dev/null)
if grep -qx 'PROCEED' <<< "$OUT" && [[ "$OUT" == *'SECURITY_SUBSTITUTION marcus'* ]]; then
  pass "F3 explicit flag only substitutes and records (valid roster substitute works)"
else
  fail "F3 got: $OUT"
fi

# F4 (#217 D1): an ambient NON-ROSTER name without the flag refuses as ambient
# (never honoured, never re-points the requirement).
export OELITE_SECURITY_REVIEWER_SUBSTITUTE=random.contractor
OUT=$(mr_merge_gate approvals "$d1_mr" "$d1_appr" "$d1_changes_sec" "$d1_clearing" "" 2>/dev/null)
unset OELITE_SECURITY_REVIEWER_SUBSTITUTE
if [[ "$OUT" == 'REFUSE substitute_reviewer_ambient random.contractor' ]]; then
  pass "F4 ambient non-roster substitute refuses (approvals gate, #217 D1)"
else
  fail "F4 got: $OUT"
fi

# F5 (#217 D1): a NON-ROSTER explicit substitute is refused by the gate itself
# (defence-in-depth behind the parse-time check).
OUT=$(mr_merge_gate approvals "$d1_mr" "$d1_appr_marcus" "$d1_changes_sec" "$d1_clearing" "victor" 2>/dev/null)
if [[ "$OUT" == 'REFUSE substitute_reviewer_refused victor not_verdict_roster' ]]; then
  pass "F5 gate-side non-roster substitute refuses (not_verdict_roster, #217 D1)"
else
  fail "F5 got: $OUT"
fi

# F6 (#217 D1, deficits site): ambient poisoning cannot change the coverage
# report — the ambient value is reported and the built-in maya requirement
# stands (the requirement is NOT re-pointed at olivia).
export OELITE_SECURITY_REVIEWER_SUBSTITUTE=olivia
OUT=$(mr_merge_gate deficits "$d1_mr" "$d1_appr" "$d1_changes_sec" "$d1_clearing" "" 2>/dev/null)
unset OELITE_SECURITY_REVIEWER_SUBSTITUTE
if [[ "$OUT" == *'DEFICIT_CONFIG substitute_reviewer_ambient olivia'* &&
      "$OUT" == *'DEFICIT_TRIGGER maya security-path'* &&
      "$OUT" != *'DEFICIT_TRIGGER olivia'* ]]; then
  pass "F6 ambient substitute cannot change the DEFICIT report; maya still required (#217 D1)"
else
  fail "F6 got: $OUT"
fi

# F7 family (#217 D1 / Emma PO ruling (A), !258): the governed merge path
# captures an inherited ambient OELITE_SECURITY_REVIEWER_SUBSTITUTE BEFORE its
# flag-derived export and REFUSES when it is non-empty and differs from the
# explicit --substitute-reviewer value (including when no flag is passed). The
# old "silently neutralised" behaviour is REPLACED by an explicit, recorded
# refusal (inertness is not the property D1 protects, evidence is). The
# export/unset pair stays, and ambient == flag remains the sanctioned channel.
# Part F restores the merge-PUT stub here: the undraft-guard stubs above leave
# a stale api_put definition (state=opened, wrong SHA) that would fail the
# post-merge verification of the F7c/F7d success pins.
api_put() { print -r -- "PUT:$1" >> "$MERGE_CALL_LOG"; print -r -- "$3" > "$MERGE_PAYLOAD_LOG"; _API_STATUS=200; _API_RESPONSE="{\"state\": \"merged\", \"sha\": \"$REVIEWED_SHA\", \"diff_refs\": {\"head_sha\": \"$REVIEWED_SHA\"}}"; return 0; }
# The #197 undraft stub above replaced api_get without a /user branch; define
# the merge-path transport again for this part (MR 999, author daniel).
api_get() {
  if [[ "$1" == "/user" ]]; then
    _API_STATUS=200; _API_RESPONSE='{"username":"emma.phanes","id":7}'; return 0
  fi
  _API_STATUS=200
  case "$1" in
    */merge_requests/999/approvals) _API_RESPONSE="$approvals_fixture" ;;
    */merge_requests/999/changes) _API_RESPONSE="$changes_fixture" ;;
    */repository/files/.gitlab-ci.yml/raw*)
      if [[ -n "${ci_new_fixture:-}" && -f "$ci_new_fixture" ]]; then
        _API_STATUS=200; _API_RESPONSE="$(<"$ci_new_fixture")"
      else
        _API_STATUS=404; _API_RESPONSE='{"message":"404"}'
      fi ;;
    */merge_requests/999/notes*) _API_RESPONSE="$(<"$notes_fixture")" ;;
    */merge_requests/999) _API_RESPONSE="{\"sha\": \"$REVIEWED_SHA\", \"head_pipeline\": {\"status\": \"success\", \"sha\": \"$REVIEWED_SHA\", \"created_at\": \"2026-11-24T12:00:00Z\"}, \"author\": {\"username\": \"${mr_author_fixture:-daniel.phanes}\"}, \"diff_refs\": {\"head_sha\": \"$REVIEWED_SHA\"}}" ;;
    *) _API_RESPONSE='{}' ;;
  esac
  return 0
}
notes_fixture=$(fixture "$(note 496 2026-11-24T10:00:00Z grace.phanes '## PASS')")
notes_page2=""; notes_full=0
changes_fixture='{"changes":[{"old_path":"scripts/oelite-gitlab.sh","new_path":"scripts/oelite-gitlab.sh"}]}'
approvals_fixture='{"approvals_required":0,"approved_by":[{"user":{"username":"grace.phanes"},"approved_at":"2026-11-24T12:00:00Z"},{"user":{"username":"felix.phanes"},"approved_at":"2026-11-24T12:00:00Z"},{"user":{"username":"olivia.phanes"},"approved_at":"2026-11-24T12:00:00Z"}]}'
approvals_fixture_marcus='{"approvals_required":0,"approved_by":[{"user":{"username":"grace.phanes"},"approved_at":"2026-11-24T12:00:00Z"},{"user":{"username":"felix.phanes"},"approved_at":"2026-11-24T12:00:00Z"},{"user":{"username":"marcus.phanes"},"approved_at":"2026-11-24T12:00:00Z"}]}'

# F7 (flip): ambient set, NO flag → refuse with the recorded line and no PUT;
# the built-in maya requirement is never re-pointed (no substitution record).
OELITE_SECURITY_REVIEWER_SUBSTITUTE=olivia merge_run emma --sha "$REVIEWED_SHA"
if [[ $RC -ne 0 &&
      "$OUT" == *"substitute_reviewer_ambient: OELITE_SECURITY_REVIEWER_SUBSTITUTE is set in the environment to 'olivia'"* &&
      "$OUT" == *'No merge sent.'* &&
      "$OUT" != *'security_reviewer_substitution'* ]] && ! grep -q 'PUT:' "$MERGE_CALL_LOG"; then
  pass "F7 governed merge: ambient substitute + no flag REFUSES (recorded line, no PUT; maya requirement unchanged)"
else
  fail "F7 got rc=$RC out=$OUT calls=$(cat "$MERGE_CALL_LOG")"
fi

# F7b: ambient set AND a DIFFERING non-empty flag value → refuse naming the
# ambient value (the flag cannot legitimise a different inherited name).
approvals_fixture="$approvals_fixture_marcus"
OELITE_SECURITY_REVIEWER_SUBSTITUTE=olivia merge_run emma --sha "$REVIEWED_SHA" --substitute-reviewer marcus "maya OOTO for this window"
if [[ $RC -ne 0 &&
      "$OUT" == *"substitute_reviewer_ambient: OELITE_SECURITY_REVIEWER_SUBSTITUTE is set in the environment to 'olivia'"* &&
      "$OUT" == *'No merge sent.'* ]] && ! grep -q 'PUT:' "$MERGE_CALL_LOG"; then
  pass "F7b governed merge: ambient != flag value REFUSES naming the ambient value (no PUT)"
else
  fail "F7b got rc=$RC out=$OUT calls=$(cat "$MERGE_CALL_LOG")"
fi

# F7c: ambient == flag value is the sanctioned overlap → proceeds, and the
# substitution lands in the merge record (F2 parity on the governed path).
OELITE_SECURITY_REVIEWER_SUBSTITUTE=marcus merge_run emma --sha "$REVIEWED_SHA" --substitute-reviewer marcus "maya OOTO for this window"
if [[ $RC -eq 0 && "$OUT" == *'[MERGE-RECORD] security_reviewer_substitution: required=maya -> required=marcus'* ]] &&
   grep -q 'PUT:' "$MERGE_CALL_LOG"; then
  pass "F7c governed merge: ambient == flag value proceeds and records the substitution (F2 parity)"
else
  fail "F7c got rc=$RC out=$OUT calls=$(cat "$MERGE_CALL_LOG")"
fi

# F7d: empty ambient + explicit flag → proceeds normally (no false refusal).
merge_run emma --sha "$REVIEWED_SHA" --substitute-reviewer marcus "maya OOTO for this window"
if [[ $RC -eq 0 && "$OUT" == *'[MERGE-RECORD] security_reviewer_substitution: required=maya -> required=marcus'* &&
      "$OUT" != *'substitute_reviewer_ambient'* ]] && grep -q 'PUT:' "$MERGE_CALL_LOG"; then
  pass "F7d governed merge: empty ambient + explicit flag proceeds without a refusal (no false positive)"
else
  fail "F7d got rc=$RC out=$OUT calls=$(cat "$MERGE_CALL_LOG")"
fi

# F7e: a non-roster ambient name, no flag → refuse echoing the RAW name (not
# roster-mapped, not dropped).
approvals_fixture=""
OELITE_SECURITY_REVIEWER_SUBSTITUTE=random.contractor merge_run emma --sha "$REVIEWED_SHA"
if [[ $RC -ne 0 &&
      "$OUT" == *"substitute_reviewer_ambient: OELITE_SECURITY_REVIEWER_SUBSTITUTE is set in the environment to 'random.contractor'"* &&
      "$OUT" == *'No merge sent.'* ]] && ! grep -q 'PUT:' "$MERGE_CALL_LOG"; then
  pass "F7e governed merge: non-roster ambient name REFUSES echoing the raw name (no roster mapping, no PUT)"
else
  fail "F7e got rc=$RC out=$OUT calls=$(cat "$MERGE_CALL_LOG")"
fi
changes_fixture=""
approvals_fixture=""
notes_fixture="$TMPROOT/none.json"

# ── Olivia's !258 review pins: AC4×D1 composition on the DIRECT gate ──
# The direct `mr_merge_gate approvals` invocation is the site where AC4's
# exception channel and D1's ambient tripwire both live; these pins prove they
# compose without widening either (F8/F9 intentionally skipped — do not reuse).

# F21 (Olivia): AC4's exception channel can never trip D1's tripwire. Direct
# approvals gate with OELITE_REVIEWER_EXCEPTION set to a roster member on a
# NON-security trigger (validation-endpoint → olivia, waived by the exception),
# NO substitute argv, NO ambient substitute → the run proceeds down its normal
# path and NO substitute_reviewer_ambient record appears anywhere.
d1_changes_val="$TMPROOT/d1-changes-validator.json"
print -r -- '{"changes":[{"old_path":"src/FooValidator.cs","new_path":"src/FooValidator.cs"}]}' > "$d1_changes_val"
d1_appr_gf="$TMPROOT/d1-appr-grace-felix.json"
print -r -- '{"approvals_required":0,"approved_by":[{"user":{"username":"grace.phanes"},"approved_at":"2026-11-24T12:00:00Z"},{"user":{"username":"felix.phanes"},"approved_at":"2026-11-24T12:00:00Z"}]}' > "$d1_appr_gf"
f21_err="$TMPROOT/f21-stderr.txt"
export OELITE_REVIEWER_EXCEPTION=olivia
OUT=$(mr_merge_gate approvals "$d1_mr" "$d1_appr_gf" "$d1_changes_val" "$d1_clearing" "" 2>"$f21_err")
unset OELITE_REVIEWER_EXCEPTION
if [[ "$OUT" == PROCEED* && "$OUT" != *'substitute_reviewer_ambient'* &&
      "$(cat "$f21_err")" != *'substitute_reviewer_ambient'* ]]; then
  pass "F21 AC4 exception on a non-security trigger proceeds; no substitute_reviewer_ambient record anywhere (AC4×D1 non-collision)"
else
  fail "F21 got: $OUT err: $(cat "$f21_err")"
fi

# F22 (Olivia): the AC4 security-path refusal survives the D1 merge intact.
# Direct approvals gate: exception naming maya on a security-triggered path
# refuses with the exact E6 shape — no exception is ever a security waiver.
export OELITE_REVIEWER_EXCEPTION=maya
OUT=$(mr_merge_gate approvals "$d1_mr" "$d1_appr" "$d1_changes_sec" "$d1_clearing" "" 2>/dev/null)
unset OELITE_REVIEWER_EXCEPTION
if [[ "$OUT" == 'REFUSE reviewer_exception_security maya scripts/oelite-gitlab.sh' ]]; then
  pass "F22 AC4 security-path refusal intact under D1 (exact reviewer_exception_security shape)"
else
  fail "F22 got: $OUT"
fi

# F23 (Olivia, finding #2): the gate-level author refusal is now pinned. Direct
# approvals gate with the substitute naming the MR author refuses with the
# exact recorded line (the code existed; nothing pinned it).
OUT=$(mr_merge_gate approvals "$d1_mr" "$d1_appr" "$d1_changes_sec" "$d1_clearing" "daniel.phanes" 2>/dev/null)
if [[ "$OUT" == 'REFUSE substitute_reviewer_refused daniel mr_author' ]]; then
  pass "F23 gate-level author refusal: substitute == MR author refuses (mr_author)"
else
  fail "F23 got: $OUT"
fi

# F24 (Olivia): differing ambient and flag values refuse on the DIRECT gate
# path too — the poisoned ambient name is reported, never honoured.
export OELITE_SECURITY_REVIEWER_SUBSTITUTE=olivia
OUT=$(mr_merge_gate approvals "$d1_mr" "$d1_appr" "$d1_changes_sec" "$d1_clearing" "marcus" 2>/dev/null)
unset OELITE_SECURITY_REVIEWER_SUBSTITUTE
if [[ "$OUT" == 'REFUSE substitute_reviewer_ambient olivia' ]]; then
  pass "F24 direct gate: ambient differs from the explicit flag → refuses naming the ambient value"
else
  fail "F24 got: $OUT"
fi

# ── D2: self-verdict supersession uses the strict classifier ─────────
# A roster author's later self-note supersedes their own withholding ONLY if
# that note would itself be a valid clearing verdict (bare, unquoted,
# unconditional, scope-consistent). Every validity defect keeps the original
# refusal and surfaces the defective note on stderr.
d2_err="$TMPROOT/d2-stderr.txt"

# F10: qualified `Verdict: PASS: pending checks` does NOT supersede.
F=$(fixture "$(note 410 2026-11-25T23:20:00Z grace.phanes '## HOLD')" \
            "$(note 411 2026-11-25T23:25:00Z grace.phanes 'Verdict: PASS: pending checks')")
OUT=$(mr_merge_verdict_gate "$REVIEWED_SHA" --mr-author grace.phanes "$F" 2>"$d2_err")
if [[ "$OUT" == 'REFUSE verdict_self_author_withheld 410 grace HOLD' &&
      "$(cat "$d2_err")" == *'SELF_VERDICT_DEFECTIVE 411 grace PASS verdict_ambiguous'* ]]; then
  pass "F10 qualified author clear does NOT supersede; original refusal stands + defect surfaced (#217 D2)"
else
  fail "F10 got: $OUT err: $(cat "$d2_err")"
fi

# F11: `## PASS because CI passed` does NOT supersede.
F=$(fixture "$(note 412 2026-11-25T23:20:00Z grace.phanes '## HOLD')" \
            "$(note 413 2026-11-25T23:25:00Z grace.phanes '## PASS because CI passed')")
OUT=$(mr_merge_verdict_gate "$REVIEWED_SHA" --mr-author grace.phanes "$F" 2>"$d2_err")
if [[ "$OUT" == 'REFUSE verdict_self_author_withheld 412 grace HOLD' &&
      "$(cat "$d2_err")" == *'SELF_VERDICT_DEFECTIVE 413 grace PASS verdict_ambiguous'* ]]; then
  pass "F11 'PASS because ...' author clear does NOT supersede; original refusal stands + defect surfaced"
else
  fail "F11 got: $OUT err: $(cat "$d2_err")"
fi

# F12: quoted `> PASS` does NOT supersede (two-layer: original refusal named,
# defective note surfaced).
F=$(fixture "$(note 414 2026-11-25T23:20:00Z grace.phanes '## HOLD')" \
            "$(note 415 2026-11-25T23:25:00Z grace.phanes '> PASS')")
OUT=$(mr_merge_verdict_gate "$REVIEWED_SHA" --mr-author grace.phanes "$F" 2>"$d2_err")
if [[ "$OUT" == 'REFUSE verdict_self_author_withheld 414 grace HOLD' &&
      "$(cat "$d2_err")" == *'SELF_VERDICT_DEFECTIVE 415 grace PASS verdict_ambiguous'* ]]; then
  pass "F12 quoted '> PASS' author clear does NOT supersede; original refusal stands + defect surfaced"
else
  fail "F12 got: $OUT err: $(cat "$d2_err")"
fi

# F13 (Marcus control + Grace !258 note 133467 defect-1): a backticked `PASS`
# yields no clearing token and does NOT supersede; the token-less defective
# note is now surfaced (SELF_VERDICT_DEFECTIVE) exactly like quoted ones —
# never silently dropped. The classifier yields no token, so the print contract
# renders the token column as `ambiguous`.
F=$(fixture "$(note 416 2026-11-25T23:20:00Z grace.phanes '## HOLD')" \
            "$(note 417 2026-11-25T23:25:00Z grace.phanes '`PASS`')")
OUT=$(mr_merge_verdict_gate "$REVIEWED_SHA" --mr-author grace.phanes "$F" 2>"$d2_err")
if [[ "$OUT" == 'REFUSE verdict_self_author_withheld 416 grace HOLD' &&
      "$(cat "$d2_err")" == *'SELF_VERDICT_DEFECTIVE 417 grace ambiguous verdict_ambiguous'* ]]; then
  pass "F13 backticked 'PASS' does NOT supersede + defect-1 surfaces the token-less note (#217 D2, Grace 133467)"
else
  fail "F13 got: $OUT err: $(cat "$d2_err")"
fi

# F14: a multi-token author note (PASS + HOLD in one note) is ambiguous and
# does NOT supersede (fail-open shape: the old path accepted any CLEARING token).
# Two-layer: the defective note is surfaced with both tokens and the reason.
F=$(fixture "$(note 418 2026-11-25T23:20:00Z grace.phanes '## HOLD')" \
            "$(note 419 2026-11-25T23:25:00Z grace.phanes $'## PASS\n\n## HOLD')")
OUT=$(mr_merge_verdict_gate "$REVIEWED_SHA" --mr-author grace.phanes "$F" 2>"$d2_err")
if [[ "$OUT" == 'REFUSE verdict_self_author_withheld 418 grace HOLD' &&
      "$(cat "$d2_err")" == *'SELF_VERDICT_DEFECTIVE 419 grace HOLD PASS verdict_ambiguous'* ]]; then
  pass "F14 multi-token author note does NOT supersede; original refusal stands + defect surfaced (#217 D2)"
else
  fail "F14 got: $OUT err: $(cat "$d2_err")"
fi

# F15 (positive control): a bare, unquoted, unconditional author clear DOES
# supersede — both disclosure records remain surfaced. #209 also requires an
# INDEPENDENT clearing verdict at the head (author self-verdicts never count as
# consent), so maya supplies that consent while the author's HOLD→PASS pair
# exercises the #217 D2 supersession path.
F=$(fixture "$(note 420 2026-11-25T23:20:00Z grace.phanes '## HOLD')" \
            "$(note 421 2026-11-25T23:25:00Z grace.phanes '## PASS')" \
            "$(note 499 2026-11-25T23:30:00Z maya.phanes '## PASS')")
OUT=$(mr_merge_verdict_gate "$REVIEWED_SHA" --mr-author grace.phanes "$F" 2>/dev/null)
if [[ "$OUT" == PROCEED* && "$OUT" == *'SELF_VERDICT 420 grace HOLD'* &&
      "$OUT" == *'SELF_VERDICT 421 grace PASS'* ]]; then
  pass "F15 bare author clear supersedes the withholding (valid clear, latest wins)"
else
  fail "F15 got: $OUT"
fi

# F16 (parity): the SAME qualified body from a NON-author reviewer refuses
# verdict_ambiguous — no divergence between the author and reviewer paths.
F=$(fixture "$(note 422 2026-11-25T23:20:00Z maya.phanes 'Verdict: PASS: pending checks')")
gate_refuses "$(gate "$REVIEWED_SHA" "$F")" 'REFUSE verdict_ambiguous 422' \
  "F16 non-author qualified clear refuses verdict_ambiguous (strict-classifier parity)"

# F17 (parity, multi-token): a reviewer note mixing PASS and HOLD refuses
# verdict_ambiguous, matching the author path above.
F=$(fixture "$(note 423 2026-11-25T23:20:00Z maya.phanes $'## PASS\n\n## HOLD')")
gate_refuses "$(gate "$REVIEWED_SHA" "$F")" 'REFUSE verdict_ambiguous 423' \
  "F17 non-author multi-token clear refuses verdict_ambiguous (strict-classifier parity)"

# ── D3: security-glob corrections ────────────────────────────────────
# The changed paths are repo-relative; 'helios/kortex/*' can never match a
# kortex repo's own layout (src/...). '*kortex*' matches, and the gate's own
# readiness helper scripts/mr_readiness.py is now covered.
glob_out=$(python3 - "$WRAPPER" <<'PY'
import fnmatch, re, sys
src = open(sys.argv[1]).read()
m = re.search(r"DEFAULT_SECURITY_PATTERNS = (\(.*?\n\))", src, re.S)
pats = eval(m.group(1))
def match(path):
    low = path.lower()
    return any(fnmatch.fnmatch(low, p.lower()) for p in pats)
checks = {
    "kortex_repo_relative": match("src/Kortex/Middleware/AuthMiddleware.cs"),
    "kortex_path": match("helios/kortex/src/x.cs"),
    "mr_readiness": match("scripts/mr_readiness.py"),
    "sec_patterns_doc": match("1_dotNet_coding_standards/SECURITY-PATTERNS.md"),
    "old_prefix_only": fnmatch.fnmatch("src/x.cs", "helios/kortex/*"),
    "has_star_kortex": "*kortex*" in pats,
    "has_mr_readiness": "scripts/mr_readiness.py" in pats,
    "no_old_prefix": "helios/kortex/*" not in pats,
}
for k in ("kortex_repo_relative","kortex_path","mr_readiness","sec_patterns_doc","has_star_kortex","has_mr_readiness","no_old_prefix"):
    print(k, "true" if checks[k] else "false")
print("old_prefix_only", "true" if checks["old_prefix_only"] else "false")
PY
)
for _gc in kortex_repo_relative kortex_path mr_readiness sec_patterns_doc has_star_kortex has_mr_readiness no_old_prefix; do
  if [[ "$glob_out" == *"$_gc true"* ]]; then
    pass "F18 glob proof: $_gc"
  else
    fail "F18 glob proof: $_gc (glob_out: ${glob_out//$'\n'/ | })"
  fi
done
if [[ "$glob_out" == *'old_prefix_only false'* ]]; then
  pass "F18 glob proof: helios/kortex/* cannot match a repo-relative src/... layout"
else
  fail "F18 glob proof: old_prefix_only (glob_out: ${glob_out//$'\n'/ | })"
fi

# F19: the default pattern set is still a strict superset of the documented
# (#190c) hardening globs — the D3 correction removes nothing else.
if grep -q '"scripts/oelite-gitlab.sh"' "$WRAPPER" &&
   grep -q '"scripts/tests/\*"' "$WRAPPER" &&
   grep -q '"\*/security-patterns.md"' "$WRAPPER"; then
  pass "F19 D3 correction preserves the existing wrapper/tests/security-patterns globs"
else
  fail "F19 a documented default glob was dropped"
fi

# F20: the normative doc matches the corrected globs, no longer over-claims
# "latest wins, as for any reviewer" for author self-verdict supersession, and
# §1.9.8 states Emma's binding ruling (A) for the ambient substitute verbatim.
doc="$SCRIPT_DIR/../5_git_workflow_standards/GIT-WORKFLOW-STANDARDS.md"
f20_sentence='An `OELITE_SECURITY_REVIEWER_SUBSTITUTE` inherited from the environment is never honoured: the gate captures it before the governed merge path applies its flag-derived export and, when it is non-empty and differs from the explicit `--substitute-reviewer` value (including when no flag is passed), **refuses** the merge as `substitute_reviewer_ambient <name>` with the named refusal line and no PUT, reports `DEFICIT_CONFIG substitute_reviewer_ambient <name>` on the readiness path with the built-in `maya` requirement unchanged, and refuses identically on a direct gate invocation; the only sanctioned overlap is an ambient value exactly equal to the explicit flag value, which proceeds as an ordinary recorded flag substitution — so no ambient value is ever silently overwritten, ever honours a substitute, or ever re-points a requirement.'
if grep -q '`\*kortex\*`' "$doc" &&
   grep -q '`scripts/mr_readiness.py`' "$doc" &&
   ! grep -q 'A later CLEARING self-verdict from the same author supersedes an earlier withholding one (latest wins, as for any reviewer)' "$doc" &&
   grep -q 'or a multi-token note) does \*\*not\*\* supersede' "$doc" &&
   grep -Fq "$f20_sentence" "$doc"; then
  pass "F20 §1.9.5/#217 D2 + §1.9.8 glob rows + ruling-(A) ambient sentence updated in the normative doc"
else
  fail "F20 doc correction missing or stale"
fi

# ────────────────────────────────────────────────────────────────────────────
print "\nPart H — #194 decision 8: notes-read pagination (display paths, stubbed transport)"

NOTES_CALL_LOG="$TMPROOT/notes-calls.log"
NOTES_PAGE_DIR="$TMPROOT/notes-pages"
mkdir -p "$NOTES_PAGE_DIR"

# notes_page_fixture <path> <count> <id_base> <body_prefix>
notes_page_fixture() {
  python3 - "$1" "$2" "$3" "$4" <<'PY'
import json, sys
path, count, base, prefix = sys.argv[1], int(sys.argv[2]), int(sys.argv[3]), sys.argv[4]
notes = [{"id": base + i, "system": False,
          "created_at": "2026-11-24T10:00:00Z",
          "author": {"username": "grace.phanes"},
          "body": "%s note-%d" % (prefix, base + i)}
         for i in range(count)]
with open(path, "w") as handle:
    json.dump(notes, handle)
PY
}

# Fixtures:
#  follow     — page 1 full (100 notes) + page 2 with one NEWEST marker note.
#  overflow   — every page full (100 notes x 10 pages = the 1000-note bound).
#  single     — page 1 with 3 notes (single-page, must stay byte-identical).
#  explicit   — page 2 holds one marker; used for --page 2.
#  complete10 — 9 FULL pages + a SHORT page 10 (903 notes): a COMPLETE read
#               whose ordering must be page 1→10 (Grace !261 critical fix).
#  overflow10 — all 10 pages full: overflow record AND page 1→10 order.
#  httpfail   — notes GET returns 404; diagnostics must be restored.
notes_page_fixture "$NOTES_PAGE_DIR/follow-1.json" 100 1 "follow"
notes_page_fixture "$NOTES_PAGE_DIR/follow-2.json" 1 5000 "NEWEST-MARKER"
notes_page_fixture "$NOTES_PAGE_DIR/overflow-1.json" 100 1 "overflow"
notes_page_fixture "$NOTES_PAGE_DIR/single-1.json" 3 1 "single"
notes_page_fixture "$NOTES_PAGE_DIR/explicit-2.json" 1 9000 "PAGE2-MARKER"
notes_page_fixture "$NOTES_PAGE_DIR/httpfail.json" 1 1 "unused"
integer _hp_i=0
for (( _hp_i = 1; _hp_i <= 9; _hp_i++ )); do
  notes_page_fixture "$NOTES_PAGE_DIR/complete10-$_hp_i.json" 100 $(( (_hp_i - 1) * 100 )) "PAGE${_hp_i}MARKER"
done
notes_page_fixture "$NOTES_PAGE_DIR/complete10-10.json" 3 900 "PAGE10MARKER"
for (( _hp_i = 1; _hp_i <= 10; _hp_i++ )); do
  notes_page_fixture "$NOTES_PAGE_DIR/overflow10-$_hp_i.json" 100 $(( (_hp_i - 1) * 100 )) "PAGE${_hp_i}MARKER"
done
unset _hp_i

NOTES_SCENARIO=""

api_get() {
  print -r -- "GET:$1" >> "$NOTES_CALL_LOG"
  local page=1
  if [[ "$1" == *"&page="* ]]; then
    page="${${1##*&page=}%%&*}"
  fi
  case "$NOTES_SCENARIO" in
    follow)
      if (( page == 1 )); then _API_RESPONSE="$(<"$NOTES_PAGE_DIR/follow-1.json")"
      elif (( page == 2 )); then _API_RESPONSE="$(<"$NOTES_PAGE_DIR/follow-2.json")"
      else _API_RESPONSE='[]'; fi ;;
    overflow)
      _API_RESPONSE="$(<"$NOTES_PAGE_DIR/overflow-1.json")" ;;
    single)
      if (( page == 1 )); then _API_RESPONSE="$(<"$NOTES_PAGE_DIR/single-1.json")"; else _API_RESPONSE='[]'; fi ;;
    explicit)
      if (( page == 2 )); then _API_RESPONSE="$(<"$NOTES_PAGE_DIR/explicit-2.json")"; else _API_RESPONSE='[]'; fi ;;
    complete10|overflow10)
      if [[ -f "$NOTES_PAGE_DIR/${NOTES_SCENARIO}-$page.json" ]]; then
        _API_RESPONSE="$(<"$NOTES_PAGE_DIR/${NOTES_SCENARIO}-$page.json")"
      else
        _API_RESPONSE='[]'
      fi ;;
    httpfail)
      _API_STATUS=404
      _API_RESPONSE='{"message":"404 notes not found"}'
      return 0 ;;
    pagefail)
      if (( page == 2 )); then
        _API_STATUS=404
        _API_RESPONSE='{"message":"404 notes not found"}'
        return 0
      fi
      _API_RESPONSE='[]' ;;
    midfail)
      if (( page == 1 )); then
        _API_RESPONSE="$(<"$NOTES_PAGE_DIR/follow-1.json")"
      else
        _API_STATUS=404
        _API_RESPONSE='{"message":"404 notes not found"}'
        return 0
      fi ;;
    *) _API_RESPONSE='[]' ;;
  esac
  _API_STATUS=200
  return 0
}
get_pat() { print -r -- 'stub-token'; }

# Marker-order probe: extracts the character offset of each PAGE<i>MARKER body
# prefix and prints "ordered", "out-of-order" or "missing-<page>". Page-marker
# positions increasing strictly = the rendered view is chronological.
notes_marker_order() {
  print -r -- "$1" | python3 -c '
import re, sys
text = sys.stdin.read()
positions = []
for i in range(1, 11):
    match = re.search(r"PAGE%dMARKER" % i, text)
    if match is None:
        print("missing-%d" % i)
        sys.exit(0)
    positions.append(match.start())
ordered = all(positions[k] < positions[k + 1] for k in range(len(positions) - 1))
print("ordered" if ordered else "out-of-order")
'
}

notes_run_mr() { : > "$NOTES_CALL_LOG"; RC=0; OUT=$(cmd_mr_notes "$@" 2>&1) || RC=$?; }
notes_run_issue() { : > "$NOTES_CALL_LOG"; RC=0; OUT=$(cmd_issue_notes "$@" 2>&1) || RC=$?; }

# H1 (a): a full first page is followed to page 2 — the exact transport
# sequence is page 1 (legacy URL, no &page) then page 2 — and the NEWEST note
# is present in the output with a totals footer.
NOTES_SCENARIO=follow
notes_run_mr oelite/test/project 999 emma
h1_seq="$(awk '{printf "%s%s", (NR>1?" ":""), $0} END{print ""}' "$NOTES_CALL_LOG")"
h1_expected="GET:/projects/oelite%2Ftest%2Fproject/merge_requests/999/notes?per_page=100&sort=asc&order_by=created_at GET:/projects/oelite%2Ftest%2Fproject/merge_requests/999/notes?per_page=100&page=2&sort=asc&order_by=created_at"
if [[ $RC -eq 0 && "$OUT" == *'NEWEST-MARKER note-5000'* && "$OUT" == *'Notes total: 101 notes across 2 page(s) (complete)'* ]] &&
   [[ "$h1_seq" == "$h1_expected" ]]; then
  pass "H1 (a) multi-page follow: page 1→2 exact transport, newest note present, totals reported"
else
  fail "H1 got rc=$RC seq=$h1_seq out_tail=${OUT[-200,-1]}"
fi

# H2 (b): a full page at the 10-page bound emits the loud overflow record
# naming the bound, marks the view TRUNCATED, and reads exactly 10 pages.
NOTES_SCENARIO=overflow
notes_run_mr oelite/test/project 998 emma
h2_pages="$(grep -c 'notes?per_page=100' "$NOTES_CALL_LOG")"
if [[ $RC -eq 0 && "$OUT" == *'[NOTES-OVERFLOW]'* && "$OUT" == *'1000 notes / 10 pages'* && "$OUT" == *'TRUNCATED'* && "$OUT" == *'Notes TRUNCATED: read hit the 1000-note / 10-page safety bound (1000 read)'* ]] &&
   [[ "$h2_pages" -eq 10 ]]; then
  pass "H2 (b) bound hit at 1000/10 pages: overflow record emitted, view marked truncated"
else
  fail "H2 got rc=$RC pages=$h2_pages out_tail=${OUT[-300,-1]}"
fi

# H5 (e): no unbounded read — the default paginated read never requests page 11
# and an explicit --page beyond the bound is refused before any request.
if ! grep -qE 'notes\?per_page=100&page=1[1-9]|notes\?per_page=100&page=[2-9][0-9]' "$NOTES_CALL_LOG"; then
  pass "H5 (e) no unbounded read: no page above the 10-page cap was requested"
else
  fail "H5 a page above the cap was requested: $(grep -oE 'page=[0-9]+' "$NOTES_CALL_LOG" | sort -u | tr '\n' ' ')"
fi
NOTES_SCENARIO=single
notes_run_issue oelite/test/project 194 emma --page 11
if [[ $RC -ne 0 && "$OUT" == *'--page must be an integer in 1..10'* && "$OUT" == *'the cap is never raised, no unbounded read'* ]] &&
   [[ ! -s "$NOTES_CALL_LOG" ]]; then
  pass "H5 (e) explicit --page 11 is refused before any request (bound is the ceiling)"
else
  fail "H5 --page 11 got rc=$RC calls=$(cat "$NOTES_CALL_LOG" 2>/dev/null) out=$OUT"
fi

# H4 (d): a single-page (3-note) read is byte-identical to today — no footer,
# no overflow record, exactly one request.
NOTES_SCENARIO=single
notes_run_mr oelite/test/project 997 emma
h4_expected=$'=== Note id=1 | grace.phanes | 2026-11-24T10:00:00Z ===\nsingle note-1\n\n=== Note id=2 | grace.phanes | 2026-11-24T10:00:00Z ===\nsingle note-2\n\n=== Note id=3 | grace.phanes | 2026-11-24T10:00:00Z ===\nsingle note-3'
if [[ $RC -eq 0 && "$OUT" == "$h4_expected" ]] &&
   [[ "$(grep -c 'notes?per_page=100' "$NOTES_CALL_LOG")" -eq 1 ]] &&
   [[ "$OUT" != *'Notes total:'* && "$OUT" != *'[NOTES-OVERFLOW]'* ]]; then
  pass "H4 (d) single-page display read is byte-identical (no footer/overflow, 1 request)"
else
  fail "H4 got rc=$RC calls=$(grep -c 'notes?per_page=100' "$NOTES_CALL_LOG") out=$OUT"
fi

# H6: --page N fetches exactly page N (deterministic single-page request) and
# --all paginates the full (bounded) history.
NOTES_SCENARIO=explicit
notes_run_mr oelite/test/project 999 emma --page 2
h6_seq="$(awk '{printf "%s%s", (NR>1?" ":""), $0} END{print ""}' "$NOTES_CALL_LOG")"
if [[ $RC -eq 0 && "$OUT" == *'PAGE2-MARKER note-9000'* && "$OUT" == *'Notes page 2 (per_page=100; explicit single page)'* ]] &&
   [[ "$h6_seq" == "GET:/projects/oelite%2Ftest%2Fproject/merge_requests/999/notes?per_page=100&page=2&sort=asc&order_by=created_at" ]]; then
  pass "H6 --page 2 fetches exactly page 2 (deterministic transport)"
else
  fail "H6 --page 2 got rc=$RC seq=$h6_seq out_tail=${OUT[-200,-1]}"
fi

NOTES_SCENARIO=follow
notes_run_issue oelite/test/project 194 emma --all
if [[ $RC -eq 0 && "$OUT" == *'NEWEST-MARKER note-5000'* && "$OUT" == *'Notes total: 101 notes across 2 page(s) (complete)'* ]]; then
  pass "H6 --all paginates the full bounded history (issue-notes)"
else
  fail "H6 --all got rc=$RC out_tail=${OUT[-200,-1]}"
fi

# H7: --all on a single-page set keeps the same notes and adds ONLY the totals
# footer (an explicit full-history request is allowed to report totals).
NOTES_SCENARIO=single
notes_run_mr oelite/test/project 996 emma --all
if [[ $RC -eq 0 && "$OUT" == *'single note-1'* && "$OUT" == *'Notes total: 3 notes across 1 page(s) (complete)'* ]] &&
   [[ "$OUT" != *'[NOTES-OVERFLOW]'* ]]; then
  pass "H7 --all on a single page reports totals without an overflow record"
else
  fail "H7 got rc=$RC out=$OUT"
fi

# H8 (Grace !261 critical): a COMPLETE 10-page read (9 full pages + a short
# page 10) must render CHRONOLOGICALLY — page 1→10 marker order — with the
# "(complete)" footer and NO overflow record. A lexicographic page-*.json glob
# would sort page-10 between page-1 and page-2.
NOTES_SCENARIO=complete10
notes_run_mr oelite/test/project 993 emma
h8_order=$(notes_marker_order "$OUT")
if [[ $RC -eq 0 && "$h8_order" == "ordered" ]] &&
   [[ "$OUT" == *'Notes total: 903 notes across 10 page(s) (complete)'* ]] &&
   [[ "$OUT" != *'[NOTES-OVERFLOW]'* && "$OUT" != *'TRUNCATED'* ]] &&
   [[ "$(grep -c 'notes?per_page=100' "$NOTES_CALL_LOG")" -eq 10 ]] &&
   ! grep -qE 'notes\?per_page=100&page=1[1-9]' "$NOTES_CALL_LOG"; then
  pass "H8 complete 10-page read: page 1→10 chronological order, complete footer, no overflow"
else
  fail "H8 got rc=$RC order=$h8_order pages=$(grep -c 'notes?per_page=100' "$NOTES_CALL_LOG") out_tail=${OUT[-300,-1]}"
fi

# H9 (Grace !261 critical): the truncated 10-page read is ALSO ordered — the
# overflow record is loud AND the rendered sequence is still page 1→10.
NOTES_SCENARIO=overflow10
notes_run_mr oelite/test/project 992 emma
h9_order=$(notes_marker_order "$OUT")
if [[ $RC -eq 0 && "$h9_order" == "ordered" ]] &&
   [[ "$OUT" == *'[NOTES-OVERFLOW]'* && "$OUT" == *'TRUNCATED'* ]] &&
   [[ "$(grep -c 'notes?per_page=100' "$NOTES_CALL_LOG")" -eq 10 ]]; then
  pass "H9 truncated 10-page read: overflow record emitted AND page 1→10 order preserved"
else
  fail "H9 got rc=$RC order=$h9_order pages=$(grep -c 'notes?per_page=100' "$NOTES_CALL_LOG") out_tail=${OUT[-300,-1]}"
fi

# H10 (defect 2 / #227 olivia !264 note 134314): --all and --page N together
# are an explicit refusal whose assertion matches the FULL expected line —
# never a substring of a drifted message — and no request is made.
NOTES_SCENARIO=follow
notes_run_mr oelite/test/project 995 emma --all --page 2
h10_expected='[ERROR] --all and --page are mutually exclusive: use --all for the full bounded history or --page N (1..10) for a single explicit page.'
if [[ $RC -ne 0 && "$OUT" == "$h10_expected" ]] &&
   [[ ! -s "$NOTES_CALL_LOG" ]]; then
  pass "H10 --all + --page refusal matches the full expected line, before any request"
else
  fail "H10 got rc=$RC calls=$(cat "$NOTES_CALL_LOG" 2>/dev/null) out=$OUT"
fi

# H11 (defect 3): a notes fetch failure restores the diagnostic context — the
# error line, the api_error_hint for the status, and the raw response echo.
NOTES_SCENARIO=httpfail
notes_run_mr oelite/test/project 994 emma
if [[ $RC -ne 0 && "$OUT" == *'Failed to fetch notes for MR !994 (HTTP 404)'* ]] &&
   [[ "$OUT" == *'[HINT] 404 usually means the resource is private/inaccessible'* ]] &&
   [[ "$OUT" == *'{"message":"404 notes not found"}'* ]]; then
  pass "H11 fetch failure restores status hint + raw response echo (diagnostics)"
else
  fail "H11 got rc=$RC out=$OUT"
fi

# H12 (#227 olivia): an explicit --page N fetch failure carries the dedicated
# diagnostics — the error line naming the failed page read, the status hint,
# and the raw response echo — and renders nothing (no page footer, no notes).
NOTES_SCENARIO=pagefail
notes_run_mr oelite/test/project 990 emma --page 2
if [[ $RC -ne 0 && "$OUT" == *'Failed to fetch notes for MR !990 (HTTP 404)'* ]] &&
   [[ "$OUT" == *'[HINT] 404 usually means the resource is private/inaccessible'* ]] &&
   [[ "$OUT" == *'{"message":"404 notes not found"}'* ]] &&
   [[ "$OUT" != *'Notes page 2'* && "$OUT" != *'PAGE2-MARKER'* ]] &&
   [[ "$(grep -c 'notes?per_page=100' "$NOTES_CALL_LOG")" -eq 1 ]]; then
  pass "H12 --page 2 fetch failure: dedicated diagnostics (error line + hint + raw echo), no render"
else
  fail "H12 got rc=$RC calls=$(cat "$NOTES_CALL_LOG" 2>/dev/null | tr '\n' ' ') out=$OUT"
fi

# H13 (#227 olivia): a page-2 failure MID-READ (page 1 already fetched) fails
# closed — non-zero rc, no partial render (no note bodies, no totals footer,
# no "(no notes)" placeholder), and the restored diagnostics.
NOTES_SCENARIO=midfail
notes_run_mr oelite/test/project 989 emma
if [[ $RC -ne 0 && "$OUT" == *'Failed to fetch notes for MR !989 (HTTP 404)'* ]] &&
   [[ "$OUT" == *'[HINT] 404 usually means the resource is private/inaccessible'* ]] &&
   [[ "$OUT" == *'{"message":"404 notes not found"}'* ]] &&
   [[ "$OUT" != *'follow note-'* && "$OUT" != *'Notes total:'* && "$OUT" != *'(no notes)'* ]] &&
   [[ "$(grep -c 'notes?per_page=100' "$NOTES_CALL_LOG")" -eq 2 ]]; then
  pass "H13 mid-read page-2 failure: fail closed, no partial view, 1→2 transport"
else
  fail "H13 got rc=$RC calls=$(grep -c 'notes?per_page=100' "$NOTES_CALL_LOG") out=$OUT"
fi

# H14 (#227 maya !264 note 134272): a partial ordered index — a pages.txt
# entry whose page-N.json file is absent — fails closed instead of rendering
# a partial ordered set. Simulated by pointing mktemp -d at a staging dir
# pre-seeded with a stale index (entries 1 and 2, no page-2.json).
H14_DIR="$TMPROOT/h14-stale-index"
mkdir -p "$H14_DIR"
print -r -- '1' > "$H14_DIR/pages.txt"
print -r -- '2' >> "$H14_DIR/pages.txt"
mktemp() { print -r -- "$H14_DIR"; }
NOTES_SCENARIO=single
notes_run_mr oelite/test/project 988 emma
unfunction mktemp
if [[ $RC -ne 0 && "$OUT" == *'names page-2.json but the file is absent'* ]] &&
   [[ "$OUT" == *'refusing to render a partial ordered set'* ]] &&
   [[ "$OUT" != *'single note-'* && "$OUT" != *'Notes total:'* ]]; then
  pass "H14 partial pages.txt (index names an absent page file) fails closed, no partial render"
else
  fail "H14 got rc=$RC out=$OUT"
fi

# H15 (#227 grace !264 note 134292): a failed mktemp -d (broken/unwritable
# temp space) fails closed with a clear error BEFORE any fetch — never
# proceeds with an empty staging directory. Shadowed with a failing mktemp
# because BSD mktemp falls back to the system temp dir even under a broken
# TMPDIR.
mktemp() { return 1; }
NOTES_SCENARIO=follow
notes_run_mr oelite/test/project 987 emma
unfunction mktemp
if [[ $RC -ne 0 && "$OUT" == *'Failed to create a temporary notes staging directory for MR !987'* ]] &&
   [[ "$OUT" == *'refusing to proceed (fail closed)'* ]] &&
   [[ ! -s "$NOTES_CALL_LOG" && "$OUT" != *'NEWEST-MARKER'* ]]; then
  pass "H15 failed mktemp -d fails closed before any fetch (clear error, no request)"
else
  fail "H15 got rc=$RC calls=$(cat "$NOTES_CALL_LOG" 2>/dev/null | tr '\n' ' ') out=$OUT"
fi

print ""
print "Part E — #222: roster reviewer prose binds as withholding; cause named"

# E222-1: the !303 shape — a reviewer's documentation-only refresh note that merely
# MENTIONS a clearing token in prose. It is not a verdict statement, so it
# binds as withholding at the current head, and the refusal names the
# classification cause (#222) instead of a bare `verdict ... HOLD`.
F=$(fixture "$(note 2221 2026-11-26T09:00:00Z grace.phanes 'Description refreshed (documentation-only): no code change, no push, no merge, no approval change. Maya security PASS (note 130576) recorded.')")
gate_refuses "$(gate "$REVIEWED_SHA" "$F")" 'REFUSE verdict_prose_only_withhold 2221 grace' \
  "E222-1 reviewer prose note naming a clear binds as withhold; cause is prose-only"

# E222-2: contrast — an EXPLICIT withholding token keeps the original refusal shape
# (the cause refinement must not relabel a real token-led hold).
F=$(fixture "$(note 2222 2026-11-26T09:00:00Z grace.phanes '## HOLD: awaiting the security addendum')")
gate_refuses "$(gate "$REVIEWED_SHA" "$F")" 'REFUSE verdict 2222 grace HOLD' \
  "E222-2 explicit HOLD keeps REFUSE verdict ... HOLD (cause refinement is diagnostic-only)"

# E222-3: the documented remedy — a later bare scoped clearing verdict from the same
# reviewer clears the prose-only withhold (latest wins).
F=$(fixture \
  "$(note 2223 2026-11-26T09:00:00Z grace.phanes 'Description refreshed (documentation-only). no approval change.')" \
  "$(note 2224 2026-11-26T10:00:00Z grace.phanes "Verdict: PASS at $REVIEWED_SHA")")
gate_allows "$(gate "$REVIEWED_SHA" "$F")" \
  "E222-3 later bare scoped PASS from the same reviewer clears the prose-only withhold"

# E222-4: a prose-only note from a NON-roster author is still unknown evidence, not
# a binding verdict (roster-only binding; fail-closed either way).
F=$(fixture "$(note 2225 2026-11-26T09:00:00Z ethan.phanes 'Status update: no approval change.')")
gate_blocks "$(gate "$REVIEWED_SHA" "$F")" \
  "E222-4 non-roster prose note refuses (unknown evidence / verdict_absent)"

# E222-5 (Grace 133482 precision): a note with NO verdict content at all (no token,
# no Verdict: label, no bare Verdict label, no withheld phrase) creates no record and
# does NOT displace a prior verdict (`if not records: continue`). The reviewer's
# earlier scoped PASS keeps governing after an inert documentation note.
F=$(fixture \
  "$(note 2226 2026-11-26T09:00:00Z grace.phanes "Verdict: PASS at $REVIEWED_SHA")" \
  "$(note 2227 2026-11-26T10:00:00Z grace.phanes 'Fixed a typo in the runbook table.')")
gate_allows "$(gate "$REVIEWED_SHA" "$F")" \
  "E222-5 inert no-verdict-content note does not displace the prior scoped PASS"

print ""
print "Part E235 — #235: unknown-reviewer remedy HINT + post-time warn-only guard"

# E235-1/2: the shared verdict scanner used by the post-time warning mirrors the
# gate grammar exactly (`mr_merge_verdict_gate --scan-body`). A verdict-token
# body yields its token(s); a plain-prose body yields nothing.
E235_VERDICT_BODY="$TMPROOT/e235-verdict-body.md"
E235_PROSE_BODY="$TMPROOT/e235-prose-body.md"
print -r -- 'Peer assessment: the change is sound. One naming nit, otherwise fine.

## PASS' > "$E235_VERDICT_BODY"
print -r -- 'Peer assessment: the change is sound. One naming nit, otherwise fine. No blockers.' > "$E235_PROSE_BODY"
E235_SCAN=$(mr_merge_verdict_gate --scan-body "$E235_VERDICT_BODY" 2>/dev/null || true)
if [[ "$E235_SCAN" == "PASS" ]]; then
  pass "E235-1 --scan-body detects the verdict token (PASS) in a body"
else
  fail "E235-1 --scan-body got '$E235_SCAN'"
fi
E235_SCAN=$(mr_merge_verdict_gate --scan-body "$E235_PROSE_BODY" 2>/dev/null || true)
if [[ -z "$E235_SCAN" ]]; then
  pass "E235-2 --scan-body reports no token for a plain-prose body"
else
  fail "E235-2 --scan-body got '$E235_SCAN' for plain prose"
fi

# E235-3 (command-level): the verdict_unknown_reviewer refusal prints the
# mr-note-edit remedy as a [HINT], names the note and author, and sends no PUT.
E235_CALL_LOG="$TMPROOT/e235-calls.log"
: > "$E235_CALL_LOG"
E235_NOTES=$(fixture "$(note 9001 2026-11-26T09:00:00Z sophia.phanes '## PASS')")
api_get() {
  if [[ "$1" == "/user" ]]; then
    _API_STATUS=200; _API_RESPONSE='{"username":"emma.phanes","id":7}'; return 0
  fi
  print -r -- "GET:$1" >> "$E235_CALL_LOG"
  case "$1" in
    */approvals) _API_STATUS=200; _API_RESPONSE='{"approvals_required": 0, "approved_by": [{"user": {"username": "grace.phanes"}, "approved_at": "2026-11-24T12:00:00Z"}, {"user": {"username": "felix.phanes"}, "approved_at": "2026-11-24T12:00:00Z"}]}'; return 0 ;;
    */changes) _API_STATUS=200; _API_RESPONSE='{"changes":[{"old_path":"scripts/tooling.sh","new_path":"scripts/tooling.sh"}]}'; return 0 ;;
    */notes*) _API_STATUS=200; _API_RESPONSE="$(<"$E235_NOTES")"; return 0 ;;
    *) _API_STATUS=200; _API_RESPONSE="{\"sha\": \"$REVIEWED_SHA\", \"head_pipeline\": {\"status\": \"success\", \"sha\": \"$REVIEWED_SHA\", \"created_at\": \"2026-11-24T12:00:00Z\"}, \"author\": {\"username\": \"daniel.phanes\"}, \"diff_refs\": {\"head_sha\": \"$REVIEWED_SHA\"}}"; return 0 ;;
  esac
}
api_put() { print -r -- "PUT:$1" >> "$E235_CALL_LOG"; _API_STATUS=200; _API_RESPONSE='{"state":"merged"}'; return 0; }
get_pat() { print -r -- 'stub-token'; }
get_gitlab_project_path() { print -r -- oelite/test/project; }
E235_RC=0
E235_OUT=$(cmd_mr_merge oelite/test/project 999 emma --sha "$REVIEWED_SHA" 2>&1) || E235_RC=$?
if [[ $E235_RC -ne 0 && "$E235_OUT" == *"outside the reviewer roster (note 9001, author sophia)"* &&
      "$E235_OUT" == *"[HINT]"* && "$E235_OUT" == *"mr-note-edit"* && "$E235_OUT" == *"9001"* ]] &&
   ! grep -q 'PUT:' "$E235_CALL_LOG"; then
  pass "E235-3 verdict_unknown_reviewer refusal prints the mr-note-edit [HINT] (no PUT)"
else
  fail "E235-3 got rc=$E235_RC out=$E235_OUT"
fi

# E235-4/5/6: the post-time warn-only guard in cmd_mr_comment. The post is NEVER
# blocked; the warning fires only for an out-of-roster identity AND verdict
# vocabulary in the body.
E235_POST_LOG="$TMPROOT/e235-post.log"
api_post() { print -r -- "POST:$1" >> "$E235_POST_LOG"; _API_STATUS=201; _API_RESPONSE='{"id": 777001}'; return 0; }
get_pat() { print -r -- 'stub-token'; }

: > "$E235_POST_LOG"
E235_RC=0
E235_OUT=$(cmd_mr_comment oelite/test/project 999 sophia $'Peer review complete.\n\n## PASS' 2>&1) || E235_RC=$?
if [[ $E235_RC -eq 0 && "$E235_OUT" == *"[OK] Comment posted on MR !999 by sophia"* &&
      "$E235_OUT" == *"[WARN]"* && "$E235_OUT" == *"verdict_unknown_reviewer"* &&
      "$E235_OUT" == *"mr-note-edit"* && "$E235_OUT" == *"777001"* ]] &&
   grep -q 'POST:' "$E235_POST_LOG"; then
  pass "E235-4 non-roster + verdict token warns (post not blocked; remedy names mr-note-edit)"
else
  fail "E235-4 got rc=$E235_RC out=$E235_OUT"
fi

E235_RC=0
E235_OUT=$(cmd_mr_comment oelite/test/project 999 grace $'Peer review complete.\n\n## PASS' 2>&1) || E235_RC=$?
if [[ $E235_RC -eq 0 && "$E235_OUT" == *"[OK] Comment posted"* && "$E235_OUT" != *"[WARN]"* ]]; then
  pass "E235-5 roster identity with verdict token does NOT warn"
else
  fail "E235-5 got rc=$E235_RC out=$E235_OUT"
fi

E235_RC=0
E235_OUT=$(cmd_mr_comment oelite/test/project 999 sophia 'Peer review complete: one naming nit, no blockers.' 2>&1) || E235_RC=$?
if [[ $E235_RC -eq 0 && "$E235_OUT" == *"[OK] Comment posted"* && "$E235_OUT" != *"[WARN]"* ]]; then
  pass "E235-6 non-roster identity without verdict vocabulary does NOT warn"
else
  fail "E235-6 got rc=$E235_RC out=$E235_OUT"
fi

# E235-5b: another roster member (felix) with verdict vocabulary also stays silent.
# This sub-case is the one the ROSTER mutation below flips, proving the warning
# follows the Python roster and not a shell copy.
E235_RC=0
E235_OUT=$(cmd_mr_comment oelite/test/project 999 felix $'Peer review complete.\n\n## PASS' 2>&1) || E235_RC=$?
if [[ $E235_RC -eq 0 && "$E235_OUT" == *"[OK] Comment posted"* && "$E235_OUT" != *"[WARN]"* ]]; then
  pass "E235-5b roster member felix with verdict token does NOT warn"
else
  fail "E235-5b got rc=$E235_RC out=$E235_OUT"
fi

# E235-7 (#235, Grace !273 136696): the read-only --is-roster probe is the single
# source of roster membership. It returns 1 for roster identities (role or
# username form) and 0 for non-roster / empty / unknown values, and always exits 0
# (best-effort; never aborts a caller).
E235_ISROSTER_RC=0
E235_ISROSTER=$(mr_merge_verdict_gate --is-roster grace 2>/dev/null) || E235_ISROSTER_RC=$?
E235_ISROSTER_FELIX=$(mr_merge_verdict_gate --is-roster felix 2>/dev/null) || E235_ISROSTER_RC=$?
E235_ISROSTER_USER=$(mr_merge_verdict_gate --is-roster grace.phanes 2>/dev/null) || E235_ISROSTER_RC=$?
E235_ISROSTER_OUT=$(mr_merge_verdict_gate --is-roster sophia 2>/dev/null) || E235_ISROSTER_RC=$?
E235_ISROSTER_EMPTY=$(mr_merge_verdict_gate --is-roster "" 2>/dev/null) || E235_ISROSTER_RC=$?
if [[ $E235_ISROSTER_RC -eq 0 && "$E235_ISROSTER" == "1" && "$E235_ISROSTER_FELIX" == "1" &&
      "$E235_ISROSTER_USER" == "1" && "$E235_ISROSTER_OUT" == "0" && "$E235_ISROSTER_EMPTY" == "0" ]]; then
  pass "E235-7 --is-roster probe: roster members=1 (grace/felix/grace.phanes), non-roster/empty=0, exit 0"
else
  fail "E235-7 --is-roster rc=$E235_ISROSTER_RC grace=$E235_ISROSTER felix=$E235_ISROSTER_FELIX user=$E235_ISROSTER_USER sophia=$E235_ISROSTER_OUT empty=$E235_ISROSTER_EMPTY"
fi

# E235-8 (#235, Grace !273 136696): the post-time warning derives roster
# membership from the gate (no second shell copy of the reviewer names). A
# reintroduced literal — e.g. `[[ " grace maya ... felix " != *" $agent "* ]]` or
# any name enumeration inside cmd_mr_comment — fails this static check.
# #254: the command body lives in cmd_mr_comment_impl behind the identity-audit
# wrapper; the static check inspects the body that performs the post.
E235_FN=$(awk '/^cmd_mr_comment_impl\(\) \{/{flag=1} flag{print} flag && /^\}$/{exit}' "$WRAPPER")
if [[ -n "$E235_FN" ]] && grep -q -- '--is-roster' <<< "$E235_FN" &&
   ! grep -qE '\b(grace|maya|olivia|marcus|emma|felix)\b' <<< "$E235_FN"; then
  pass "E235-8 cmd_mr_comment has NO shell roster literal; membership comes from --is-roster"
else
  fail "E235-8 shell roster copy present or --is-roster missing in cmd_mr_comment"
fi

# E235-9 (#235, Grace !273 136696): the guard is best-effort and non-blocking. If
# the gate probe fails (python missing, path wrong), the post still succeeds and
# the warning degrades to silence — never an error that aborts mr-comment.
mr_merge_verdict_gate() { return 1; }
E235_RC=0
E235_OUT=$(cmd_mr_comment oelite/test/project 999 sophia $'Peer review complete.\n\n## PASS' 2>&1) || E235_RC=$?
unfunction mr_merge_verdict_gate
if [[ $E235_RC -eq 0 && "$E235_OUT" == *"[OK] Comment posted"* && "$E235_OUT" != *"[WARN]"* ]]; then
  pass "E235-9 gate probe failure degrades to silence; post succeeds (not blocked)"
else
  fail "E235-9 got rc=$E235_RC out=$E235_OUT"
fi

# ────────────────────────────────────────────────────────────────────
# Part CI-265 — #265: .gitlab-ci.yml fires security-path only on
# deploy/publish semantics, never on the file name alone.
# ────────────────────────────────────────────────────────────────────
print "\nPart CI-265 — #265 semantic security-path for .gitlab-ci.yml"

# E235-9 above replaced and unfunctioned the real verdict gate; restore the
# wrapper's real functions, then lay THIS part's transport stubs over them so
# the section is hermetic (its own call log, its own credential stub).
source "$WRAPPER" help >/dev/null
CI265_CALL_LOG="$TMPROOT/ci265-calls.log"
: > "$CI265_CALL_LOG"
ci265_approvals="$TMPROOT/ci265-approvals.json"
print -r -- '{"approvals_required":0,"approved_by":[{"user":{"username":"grace.phanes"},"approved_at":"2026-11-24T12:00:00Z"},{"user":{"username":"felix.phanes"},"approved_at":"2026-11-24T12:00:00Z"}]}' > "$ci265_approvals"
ci265_notes=$(fixture "$(note 2601 2026-11-24T10:00:00Z grace.phanes '## PASS')")
api_get() {
  if [[ "$1" == "/user" ]]; then
    _API_STATUS=200; _API_RESPONSE='{"username":"emma.phanes","id":7}'; return 0
  fi
  print -r -- "GET:$1" >> "$CI265_CALL_LOG"
  case "$1" in
    */approvals) _API_STATUS=200; _API_RESPONSE="$(<"$ci265_approvals")"; return 0 ;;
    */changes) _API_STATUS=200; _API_RESPONSE="${ci265_changes:-}"; return 0 ;;
    */repository/files/.gitlab-ci.yml/raw*)
      if [[ -n "${ci_new_fixture:-}" && -f "$ci_new_fixture" ]]; then
        _API_STATUS=200; _API_RESPONSE="$(<"$ci_new_fixture")"
      else
        _API_STATUS=404; _API_RESPONSE='{"message":"404"}'
      fi
      return 0 ;;
    */notes*) _API_STATUS=200; _API_RESPONSE="$(<"$ci265_notes")"; return 0 ;;
    *) _API_STATUS=200; _API_RESPONSE="{\"sha\": \"$REVIEWED_SHA\", \"iid\": 999, \"head_pipeline\": {\"status\": \"success\", \"sha\": \"$REVIEWED_SHA\", \"created_at\": \"2026-11-24T12:00:00Z\"}, \"author\": {\"username\": \"daniel.phanes\"}, \"diff_refs\": {\"head_sha\": \"$REVIEWED_SHA\"}}"; return 0 ;;
  esac
}
api_put() { print -r -- "PUT:$1" >> "$MERGE_CALL_LOG"; _API_STATUS=200; _API_RESPONSE="{\"state\":\"merged\",\"sha\":\"$REVIEWED_SHA\"}"; return 0; }
get_pat() { print -r -- 'stub-token'; }
get_gitlab_project_path() { print -r -- oelite/test/project; }

ci_changes_fixture() { # build a /changes JSON naming .gitlab-ci.yml with a diff
  python3 - "$1" <<'PYCIF'
import json, sys
print(json.dumps({"changes":[{"old_path":".gitlab-ci.yml","new_path":".gitlab-ci.yml","diff":sys.argv[1]}]}))
PYCIF
}

# S1 — SAFE: appending a new test-only job does not summon the security
# reviewer. The added lines all map into the new non-deploy job span.
ci_new_add_test_job="$TMPROOT/ci-new-add-test-job.yml"
cat > "$ci_new_add_test_job" <<'YMLS1'
stages:
  - test

lint_everything:
  stage: test
  script:
    - make lint

matrix_sync_regression:
  stage: test
  script:
    - zsh scripts/tests/test-check-matrix-sync.sh
YMLS1
ci_diff_add_test_job=$'@@ -4,5 +4,9 @@\n lint_everything:\n   stage: test\n   script:\n     - make lint\n \n+matrix_sync_regression:\n+  stage: test\n+  script:\n+    - zsh scripts/tests/test-check-matrix-sync.sh\n'
ci265_changes="$(ci_changes_fixture "$ci_diff_add_test_job")"
ci_new_fixture="$ci_new_add_test_job"
: > "$CI265_CALL_LOG"
OUT=$(cmd_mr_status oelite/test/project 999 2>&1) || true
if [[ "$OUT" != *'rule security-path matched'* ]] &&
   grep -q 'GET:/projects/oelite%2Ftest%2Fproject/repository/files/.gitlab-ci.yml/raw' "$CI265_CALL_LOG"; then
  pass "S1 test-only job added: NO security deficit (classifier proved non-deploy; new file fetched)"
else
  fail "S1 got: $OUT"
fi

# S2 — FIRE: a changed line inside deploy_prod carries a deploy token.
ci_new_deploy_script="$TMPROOT/ci-new-deploy-script.yml"
cat > "$ci_new_deploy_script" <<'YMLS2'
deploy_prod:
  stage: deploy
  environment: production
  script:
    - kubectl apply -f k8s/prod/

lint_everything:
  stage: test
  script:
    - make lint
YMLS2
ci_diff_deploy_script=$'@@ -3,3 +3,3 @@\n   environment: production\n   script:\n-    - kubectl apply -f k8s/\n+    - kubectl apply -f k8s/prod/\n'
ci265_changes="$(ci_changes_fixture "$ci_diff_deploy_script")"
ci_new_fixture="$ci_new_deploy_script"
OUT=$(cmd_mr_status oelite/test/project 999 2>&1) || true
if [[ "$OUT" == *'DEFICIT: triggered reviewer maya not satisfied'* &&
      "$OUT" == *'deploy/publish token on changed CI line: kubectl'* ]]; then
  pass "S2 deploy job script change: security deficit names the SEMANTIC match"
else
  fail "S2 got: $OUT"
fi

# S3 — FIRE: a top-level stages change (outside any job) is conservative.
ci_new_stages="$TMPROOT/ci-new-stages.yml"
cat > "$ci_new_stages" <<'YMLS3'
stages:
  - build
  - security
  - deploy

build_app:
  stage: build
  script:
    - make build

deploy_prod:
  stage: deploy
  script:
    - kubectl apply -f k8s/
YMLS3
ci_diff_stages=$'@@ -1,4 +1,5 @@\n stages:\n   - build\n+  - security\n   - deploy\n \n'
ci265_changes="$(ci_changes_fixture "$ci_diff_stages")"
ci_new_fixture="$ci_new_stages"
OUT=$(cmd_mr_status oelite/test/project 999 2>&1) || true
if [[ "$OUT" == *'DEFICIT: triggered reviewer maya not satisfied'* &&
      "$OUT" == *'top-level region'* ]]; then
  pass "S3 stages block change: fires (top-level region, conservative)"
else
  fail "S3 got: $OUT"
fi

# S4 — FIRE: removing a suppression (when: never) always fires, one line.
ci_new_no_suppress="$TMPROOT/ci-new-no-suppress.yml"
cat > "$ci_new_no_suppress" <<'YMLS4'
verify_deploy_gating:
  stage: test
  rules:
    - if: '$CI_PIPELINE_SOURCE == "merge_request_event"'
  script:
    - python3 scripts/ci/deploy-gating-matrix.py --require scripts/ci/selftest-pipeline.yml
YMLS4
ci_diff_no_suppress=$'@@ -3,3 +3,2 @@\n   rules:\n     - if: \x27$CI_PIPELINE_SOURCE == "merge_request_event"\x27\n-      when: never\n'
ci265_changes="$(ci_changes_fixture "$ci_diff_no_suppress")"
ci_new_fixture="$ci_new_no_suppress"
OUT=$(cmd_mr_status oelite/test/project 999 2>&1) || true
if [[ "$OUT" == *'DEFICIT: triggered reviewer maya not satisfied'* &&
      "$OUT" == *'CI suppression removed (when: never)'* ]]; then
  pass "S4 suppression removed: fires even as a one-line diff (dangerous direction)"
else
  fail "S4 got: $OUT"
fi

# S5 — FIRE: without the new CI file the classifier cannot prove safety.
ci265_changes="$(ci_changes_fixture "$ci_diff_add_test_job")"
ci_new_fixture=""
OUT=$(cmd_mr_status oelite/test/project 999 2>&1) || true
if [[ "$OUT" == *'DEFICIT: triggered reviewer maya not satisfied'* &&
      "$OUT" == *'ci new file unavailable'* ]]; then
  pass "S5 new CI file unavailable: fires conservatively (today's behaviour)"
else
  fail "S5 got: $OUT"
fi

# S6 — SAFE: a deep edit inside an existing TEST job whose header is NOT in
# the hunk. Only the full-file job mapping can prove this safe.
ci_new_deep_lint="$TMPROOT/ci-new-deep-lint.yml"
cat > "$ci_new_deep_lint" <<'YMLS6'
stages:
  - test

lint_everything:
  stage: test
  script:
    - make lint --strict

deploy_prod:
  stage: deploy
  script:
    - kubectl apply -f k8s/
YMLS6
ci_diff_deep_lint=$'@@ -5,4 +5,4 @@\n   stage: test\n   script:\n-    - make lint\n+    - make lint --strict\n \n'
ci265_changes="$(ci_changes_fixture "$ci_diff_deep_lint")"
ci_new_fixture="$ci_new_deep_lint"
OUT=$(cmd_mr_status oelite/test/project 999 2>&1) || true
if [[ "$OUT" != *'rule security-path matched'* ]]; then
  pass "S6 deep edit in a test job (header off-hunk): NO security deficit (full-file job mapping)"
else
  fail "S6 got: $OUT"
fi

# S7 — FIRE: a neutral line removed from inside a deploy job (no deploy token
# on the line itself) still fires via the removal's job position.
ci_new_deploy_var="$TMPROOT/ci-new-deploy-var.yml"
cat > "$ci_new_deploy_var" <<'YMLS7'
deploy_prod:
  stage: deploy
  script:
    - kubectl apply -f k8s/
YMLS7
ci_diff_deploy_var=$'@@ -2,3 +2,2 @@\n   stage: deploy\n-  FOO: bar\n   script:\n'
ci265_changes="$(ci_changes_fixture "$ci_diff_deploy_var")"
ci_new_fixture="$ci_new_deploy_var"
OUT=$(cmd_mr_status oelite/test/project 999 2>&1) || true
if [[ "$OUT" == *'DEFICIT: triggered reviewer maya not satisfied'* &&
      "$OUT" == *'deploy/publish job definition touched: deploy_prod'* ]]; then
  pass "S7 removal inside a deploy job (no token): fires via the removal position"
else
  fail "S7 got: $OUT"
fi

# S8 — merge path SAFE case proceeds (no maya in approvals, no security
# refusal) and the transport log shows the raw CI file GET.
ci265_changes="$(ci_changes_fixture "$ci_diff_add_test_job")"
ci_new_fixture="$ci_new_add_test_job"
: > "$CI265_CALL_LOG"
merge_run emma --sha "$REVIEWED_SHA"
if [[ $RC -eq 0 && "$OUT" == *'[OK] MR !999 merged by emma'* ]] &&
   grep -q 'repository/files/.gitlab-ci.yml/raw' "$CI265_CALL_LOG"; then
  pass "S8 merge path, provably non-deploy CI change: PROCEED (raw CI file fetched)"
else
  fail "S8 got rc=$RC out=$OUT"
fi

# S9 — merge path FIRE case refuses approvals_security_reviewer with the
# semantic reason when the new file is unavailable.
ci265_approvals_none="$TMPROOT/ci265-approvals-none.json"
print -r -- '{"approvals_required":0,"approved_by":[]}' > "$ci265_approvals_none"
ci265_changes="$(ci_changes_fixture "$ci_diff_deploy_script")"
ci_new_fixture=""
: > "$CI265_CALL_LOG"
merge_run emma --sha "$REVIEWED_SHA"
if [[ $RC -ne 0 && "$OUT" == *'diff touches the security-relevant path'* &&
      "$OUT" == *'(reason: ci new file unavailable; firing conservatively)'* &&
      "$OUT" == *'the security reviewer (maya)'* ]] &&
   ! grep -q 'PUT:' "$MERGE_CALL_LOG"; then
  pass "S9 merge path, CI file unavailable: refuses the maya requirement conservatively (no PUT)"
else
  fail "S9 got rc=$RC out=$OUT"
fi
ci265_approvals="$TMPROOT/ci265-approvals.json"

# S10 — the extra API call happens ONLY for a .gitlab-ci.yml change; an
# ordinary MR (no CI file in the diff) adds no raw-file GET.
ci265_changes='{"changes":[{"old_path":"scripts/tooling.sh","new_path":"scripts/tooling.sh"}]}'
ci_new_fixture=""
: > "$CI265_CALL_LOG"
merge_run emma --sha "$REVIEWED_SHA"
if [[ $RC -eq 0 ]] && ! grep -q 'repository/files/.gitlab-ci.yml/raw' "$CI265_CALL_LOG"; then
  pass "S10 ordinary MR (no .gitlab-ci.yml in diff): no extra raw-file API call"
else
  fail "S10 got rc=$RC calls=$(cat "$CI265_CALL_LOG")"
fi

# S11 — a user-added broader pattern still fires on a provably non-deploy CI
# change: the built-in skip can never be used to evade a deliberate pattern.
ci265_changes="$(ci_changes_fixture "$ci_diff_add_test_job")"
ci_new_fixture="$ci_new_add_test_job"
OUT=$(OELITE_SECURITY_PATH_PATTERNS='*.yml' cmd_mr_status oelite/test/project 999 2>&1) || true
if [[ "$OUT" == *'DEFICIT: triggered reviewer maya not satisfied'* ]]; then
  pass "S11 user-added *.yml pattern still fires on a non-deploy CI change (built-in skip is pattern-local)"
else
  fail "S11 got: $OUT"
fi
# S12 — FIRE: a change inside a hidden template (dot-prefixed job) cannot be
# proven safe: real jobs inherit it via extends, so consumers are unknown.
ci_new_template="$TMPROOT/ci-new-template.yml"
cat > "$ci_new_template" <<'YMLS12'
.uat-integration-auth:
  stage: test
  script:
    - make test

deploy_prod:
  stage: deploy
  script:
    - kubectl apply -f k8s/
YMLS12
ci_diff_template=$'@@ -2,3 +2,3 @@
   stage: test
   script:
-    - make test
+    - make test --fast
'
ci265_changes="$(ci_changes_fixture "$ci_diff_template")"
ci_new_fixture="$ci_new_template"
: > "$CI265_CALL_LOG"
OUT=$(cmd_mr_status oelite/test/project 999 2>&1) || true
if [[ "$OUT" == *'DEFICIT: triggered reviewer maya not satisfied'* &&
      "$OUT" == *'deploy/publish job definition touched: .uat-integration-auth'* ]]; then
  pass "S12 hidden template change: fires (leading-dot job is deploy-sensitive; consumers unknown)"
else
  fail "S12 got: $OUT"
fi

# ── Maya's HOLD round (note 163913): value-level DAG edits, header shapes,
# extends sources, and per-job deploy-ness. Changed lines are token-free —
# that is the point: these must fire on JOB/BLOCK semantics, not vocabulary.

# S13 — FIRE: child-pipeline `trigger:` retarget, value-only (key as context).
ci265_s13="$TMPROOT/ci265-s13.yml"
cat > "$ci265_s13" <<'YMLS13'
build_app:
  stage: build
  script:
    - make build

deploy_child:
  stage: deploy
  trigger:
    project: oelite/other/repo
    branch: develop
YMLS13
ci265_changes="$(ci_changes_fixture $'@@ -6,3 +6,3 @@\n   trigger:\n     project: oelite/other/repo\n-    branch: main\n+    branch: develop\n')"
ci_new_fixture="$ci265_s13"
OUT=$(cmd_mr_status oelite/test/project 999 2>&1) || true
if [[ "$OUT" == *'DEFICIT: triggered reviewer maya not satisfied'* &&
      "$OUT" == *'CI needs/include/trigger block changed (value-level DAG edit)'* ]]; then
  pass "S13 trigger block VALUE edit: fires (key line stays context; block membership)"
else
  fail "S13 got: $OUT"
fi

# S14 — FIRE: `needs:` list-item retarget, value-only.
ci265_s14="$TMPROOT/ci265-s14.yml"
cat > "$ci265_s14" <<'YMLS14'
deploy_prod:
  stage: deploy
  needs:
    - job: build_other
      artifacts: true
YMLS14
ci265_changes="$(ci_changes_fixture $'@@ -3,3 +3,3 @@\n   needs:\n-    - job: build_app\n+    - job: build_other\n       artifacts: true\n')"
ci_new_fixture="$ci265_s14"
OUT=$(cmd_mr_status oelite/test/project 999 2>&1) || true
if [[ "$OUT" == *'DEFICIT: triggered reviewer maya not satisfied'* &&
      "$OUT" == *'CI needs/include/trigger block changed (value-level DAG edit)'* ]]; then
  pass "S14 needs list-item retarget: fires (value-only DAG edit)"
else
  fail "S14 got: $OUT"
fi

# S15 — FIRE: job-level `include:` file retarget, value-only.
ci265_s15="$TMPROOT/ci265-s15.yml"
cat > "$ci265_s15" <<'YMLS15'
deploy_prod:
  stage: deploy
  include:
    - local: ci/steps-v2.yml
YMLS15
ci265_changes="$(ci_changes_fixture $'@@ -3,3 +3,3 @@\n   include:\n-    - local: ci/steps.yml\n+    - local: ci/steps-v2.yml\n')"
ci_new_fixture="$ci265_s15"
OUT=$(cmd_mr_status oelite/test/project 999 2>&1) || true
if [[ "$OUT" == *'DEFICIT: triggered reviewer maya not satisfied'* &&
      "$OUT" == *'CI needs/include/trigger block changed (value-level DAG edit)'* ]]; then
  pass "S15 job-level include retarget: fires (value-only DAG edit)"
else
  fail "S15 got: $OUT"
fi

# S16 — FIRE: anchor-valued deploy header (`job: &anchor`) + token-free body
# edit. The old strict header regex misattributed the span (E4).
ci265_s16="$TMPROOT/ci265-s16.yml"
cat > "$ci265_s16" <<'YMLS16'
deploy_prod: &prod_cfg
  stage: deploy
  FLAGS: beta
  script:
    - make bundle
YMLS16
ci265_changes="$(ci_changes_fixture $'@@ -2,3 +2,3 @@\n   stage: deploy\n-  FLAGS: alpha\n+  FLAGS: beta\n   script:\n')"
ci_new_fixture="$ci265_s16"
OUT=$(cmd_mr_status oelite/test/project 999 2>&1) || true
if [[ "$OUT" == *'DEFICIT: triggered reviewer maya not satisfied'* &&
      "$OUT" == *'deploy/publish job definition touched: deploy_prod'* ]]; then
  pass "S16 anchor-valued deploy header: body edit fires via job-name sensitivity"
else
  fail "S16 got: $OUT"
fi

# S17 — FIRE: a visible (non-hidden) template extended by a deploy job; a
# token-free edit inside the template moves the deploy lane (E5).
ci265_s17="$TMPROOT/ci265-s17.yml"
cat > "$ci265_s17" <<'YMLS17'
shared_steps:
  script:
    - echo shared v2

deploy_prod: {extends: shared_steps}
  stage: deploy
  script:
    - make bundle
YMLS17
ci265_changes="$(ci_changes_fixture $'@@ -1,3 +1,3 @@\n shared_steps:\n   script:\n-    - echo shared\n+    - echo shared v2\n')"
ci_new_fixture="$ci265_s17"
OUT=$(cmd_mr_status oelite/test/project 999 2>&1) || true
if [[ "$OUT" == *'DEFICIT: triggered reviewer maya not satisfied'* &&
      "$OUT" == *'deploy/publish job definition touched: shared_steps'* ]]; then
  pass "S17 template extended by a deploy job (inline flow form): template edit fires"
else
  fail "S17 got: $OUT"
fi

# S18 — FIRE: production job named outside the deploy vocabulary, judged on
# its FULL body (`environment:`) — per-job, not per-line (E6).
ci265_s18="$TMPROOT/ci265-s18.yml"
cat > "$ci265_s18" <<'YMLS18'
finalize:
  stage: deploy
  environment: production
  NOTES: some
  script:
    - make bundle
YMLS18
ci265_changes="$(ci_changes_fixture $'@@ -3,3 +3,3 @@\n   environment: production\n-  NOTES: none\n+  NOTES: some\n   script:\n')"
ci_new_fixture="$ci265_s18"
OUT=$(cmd_mr_status oelite/test/project 999 2>&1) || true
if [[ "$OUT" == *'DEFICIT: triggered reviewer maya not satisfied'* &&
      "$OUT" == *'deploy/publish job definition touched: finalize'* ]]; then
  pass "S18 deploy-ness from the job BODY (environment:), name outside vocabulary: fires"
else
  fail "S18 got: $OUT"
fi

# S19 — FIRE: deploy job name containing spaces (GitLab allows them), body edit.
ci265_s19="$TMPROOT/ci265-s19.yml"
cat > "$ci265_s19" <<'YMLS19'
deploy to production:
  stage: deploy
  FLAGS: beta
  script:
    - make bundle
YMLS19
ci265_changes="$(ci_changes_fixture $'@@ -2,3 +2,3 @@\n   stage: deploy\n-  FLAGS: alpha\n+  FLAGS: beta\n   script:\n')"
ci_new_fixture="$ci265_s19"
OUT=$(cmd_mr_status oelite/test/project 999 2>&1) || true
if [[ "$OUT" == *'DEFICIT: triggered reviewer maya not satisfied'* &&
      "$OUT" == *'deploy/publish job definition touched: deploy to production'* ]]; then
  pass "S19 space-named deploy job: fires (header recognition tolerates spaces)"
else
  fail "S19 got: $OUT"
fi

# S20 — SAFE: a template extended ONLY by a non-deploy job; editing it stays
# safe (the extends-source sensitivity must not blanket-fire templates).
ci265_s20="$TMPROOT/ci265-s20.yml"
cat > "$ci265_s20" <<'YMLS20'
shared_steps:
  script:
    - echo shared v2

lint_job:
  extends: shared_steps
  stage: test
  script:
    - make lint
YMLS20
ci265_changes="$(ci_changes_fixture $'@@ -1,3 +1,3 @@\n shared_steps:\n   script:\n-    - echo shared\n+    - echo shared v2\n')"
ci_new_fixture="$ci265_s20"
OUT=$(cmd_mr_status oelite/test/project 999 2>&1) || true
if [[ "$OUT" != *'rule security-path matched'* ]]; then
  pass "S20 template extended only by a non-deploy job: stays safe (no blanket)"
else
  fail "S20 got: $OUT"
fi

# S21 — SAFE: a needs: block inside a TEST job; editing a NON-DAG line of that
# job stays safe (block membership, not whole-job sensitivity).
ci265_s21="$TMPROOT/ci265-s21.yml"
cat > "$ci265_s21" <<'YMLS21'
build_app:
  stage: build
  script:
    - make build

lint_everything:
  stage: test
  needs:
    - build_app
  script:
    - make lint --strict
YMLS21
ci265_changes="$(ci_changes_fixture $'@@ -7,3 +7,3 @@\n   needs:\n     - build_app\n   script:\n-    - make lint\n+    - make lint --strict\n')"
ci_new_fixture="$ci265_s21"
OUT=$(cmd_mr_status oelite/test/project 999 2>&1) || true
if [[ "$OUT" != *'rule security-path matched'* ]]; then
  pass "S21 needs: block in a test job; non-DAG line edited: stays safe"
else
  fail "S21 got: $OUT"
fi

# S22 — FIRE: two-level extends chain with the BASE template EARLIER in the
# file than the deploy job (the natural layout). A single file-order pass
# never reaches back to the base — propagation must run to a fixpoint.
ci265_s22="$TMPROOT/ci265-s22.yml"
cat > "$ci265_s22" <<'YMLS22'
shared_steps:
  script:
    - echo shared v2

mid_tier:
  extends: shared_steps
  script:
    - echo mid

deploy_prod:
  extends: mid_tier
  stage: deploy
  script:
    - make bundle
YMLS22
ci265_changes="$(ci_changes_fixture $'@@ -1,3 +1,3 @@\n shared_steps:\n   script:\n-    - echo shared\n+    - echo shared v2\n')"
ci_new_fixture="$ci265_s22"
OUT=$(cmd_mr_status oelite/test/project 999 2>&1) || true
if [[ "$OUT" == *'DEFICIT: triggered reviewer maya not satisfied'* &&
      "$OUT" == *'deploy/publish job definition touched: shared_steps'* ]]; then
  pass "S22 two-level extends chain, base first: base-template edit fires (fixpoint)"
else
  fail "S22 got: $OUT"
fi

# S23 — SAFE: the same chain extended only by a NON-deploy job — no blanket.
ci265_s23="$TMPROOT/ci265-s23.yml"
cat > "$ci265_s23" <<'YMLS23'
shared_steps:
  script:
    - echo shared v2

mid_tier:
  extends: shared_steps
  script:
    - echo mid

lint_job:
  extends: mid_tier
  stage: test
  script:
    - make lint
YMLS23
ci265_changes="$(ci_changes_fixture $'@@ -1,3 +1,3 @@\n shared_steps:\n   script:\n-    - echo shared\n+    - echo shared v2\n')"
ci_new_fixture="$ci265_s23"
OUT=$(cmd_mr_status oelite/test/project 999 2>&1) || true
if [[ "$OUT" != *'rule security-path matched'* ]]; then
  pass "S23 two-level chain extended only by a non-deploy job: stays safe"
else
  fail "S23 got: $OUT"
fi

changes_fixture=""
ci_new_fixture=""

# ────────────────────────────────────────────────────────────────────
# Part S295 — #295 one statement model (#242 + #267 + #284 + #292).
# Every new case is PAIRED with a prior scoped clear so displacement is
# observable, and every inert case carries a pair-control proving it does
# NOT displace the clear (and creates no consent of its own).
# ────────────────────────────────────────────────────────────────────
print "\nPart S295 — #295 one statement model"

# S295-1 (#242): a note that LEADS with a bare scoped clear and later
# REFERENCES the prior withholding as past/lifted GOVERNS (the prose is
# descriptive).
F=$(fixture "$(note 5001 2026-12-06T10:00:00Z grace.phanes "## PASS at exact head $REVIEWED_SHA

My approval is no longer withheld at deadbeefdeadbeefdeadbeefdeadbeefdeadbeef.")")
gate_allows "$(gate "$REVIEWED_SHA" "$F")" \
  "S295-1 #242 leading bare scoped clear + prior-referencing withheld prose governs"

# S295-1c pair-control: the SAME prose WITHOUT the leading clear still
# withholds (prose-only-withhold), and the refusal diagnostic names the
# phrase and line on stderr (#242 AC).
F=$(fixture "$(note 5002 2026-12-06T10:00:00Z grace.phanes "My approval is no longer withheld at deadbeefdeadbeefdeadbeefdeadbeefdeadbeef.")")
s295_err="$TMPROOT/s295-detail.err"
OUT=$(mr_merge_verdict_gate "$REVIEWED_SHA" --mr-author daniel.phanes "$F" 2>"$s295_err")
if [[ "$OUT" == 'REFUSE verdict_prose_only_withhold 5002 grace' &&
      "$(cat "$s295_err")" == *'[DETAIL] #242 withheld phrase at note 5002 line 1: My approval is no longer withheld at deadbeef'* ]]; then
  pass "S295-1c pair-control: prose alone withholds + refusal names the phrase and line (#242 AC)"
else
  fail "S295-1c got: $OUT err: $(cat "$s295_err")"
fi

# S295-2 (marker gate): a leading clear + a FRESH conditional withhold still
# withholds — the descriptive rule never swallows a live withhold.
F=$(fixture "$(note 5003 2026-12-06T10:00:00Z grace.phanes "## PASS at exact head $REVIEWED_SHA

Approval withheld until the security addendum lands.")")
gate_blocks "$(gate "$REVIEWED_SHA" "$F")" \
  "S295-2 leading clear + fresh conditional withhold still withholds (marker gate)"

# S295-3 (safety pair): a leading clear + a TOKEN `## HOLD` still fails
# multi-distinct — the descriptive rule is prose-only, never token-led.
F=$(fixture "$(note 5004 2026-12-06T10:00:00Z grace.phanes "## PASS at exact head $REVIEWED_SHA

## HOLD")")
gate_blocks "$(gate "$REVIEWED_SHA" "$F")" \
  "S295-3 leading clear + token HOLD still fails closed (multi-distinct)"

# S295-4 (#267): an inline-code-only verdict-shaped note is IGNORED AND
# REPORTED; paired with a prior scoped clear it does NOT displace it.
F=$(fixture \
  "$(note 5005 2026-12-06T10:00:00Z grace.phanes "## PASS at exact head $REVIEWED_SHA")" \
  "$(note 5006 2026-12-06T11:00:00Z grace.phanes '`HOLD` was the earlier note.')")
OUT=$(gate "$REVIEWED_SHA" "$F")
# the excerpt is inline-code-MASKED (#295: a code span's content must never
# reach the VERDICT-NOTE surface — Maya HOLD 164205 G8), so the reported line
# carries the U+FFFC sentinel in place of `HOLD`.
S295_4_EXPECT="VERDICT-NOTE ignored-inline note 5006 line 1 -- "$'\uFFFC'" was the earlier note."
if [[ "$OUT" == PROCEED* && "$OUT" == *"$S295_4_EXPECT"* ]]; then
  pass "S295-4 #267 inline-code-only verdict text ignored AND reported (masked excerpt); does not displace the clear"
else
  fail "S295-4 got: $OUT"
fi

# S295-4c pair-control: the ignored note ALONE creates no consent (absence
# is still fail-closed) — inertness never manufactures a clear.
F=$(fixture "$(note 5007 2026-12-06T10:00:00Z grace.phanes '`HOLD` was the earlier note.')")
OUT=$(gate "$REVIEWED_SHA" "$F")
if [[ "$OUT" == REFUSE* ]]; then
  pass "S295-4c pair-control: an ignored-only note yields no consent (verdict_absent family)"
else
  fail "S295-4c got: $OUT"
fi

# S295-5 (#267): a QUOTED clear is ignored AND reported; paired with a prior
# real clear the real one governs (the quote does not void it).
F=$(fixture \
  "$(note 5008 2026-12-06T10:00:00Z grace.phanes "## PASS at exact head $REVIEWED_SHA")" \
  "$(note 5009 2026-12-06T11:00:00Z grace.phanes "> PASS at $REVIEWED_SHA")")
OUT=$(gate "$REVIEWED_SHA" "$F")
if [[ "$OUT" == PROCEED* && "$OUT" == *'VERDICT-NOTE ignored-quoted-clear note 5009 line 1 -- > PASS at '* ]]; then
  pass "S295-5 #267 quoted clear ignored AND reported; the real clear governs"
else
  fail "S295-5 got: $OUT"
fi

# S295-6 (#267): fenced verdict-like text is ignored AND reported; paired
# with a prior scoped clear it does not displace it.
F=$(fixture \
  "$(note 5010 2026-12-06T10:00:00Z grace.phanes "## PASS at exact head $REVIEWED_SHA")" \
  "$(note 5011 2026-12-06T11:00:00Z grace.phanes '```text
PASS at exact head '"$REVIEWED_SHA"'
```')")
OUT=$(gate "$REVIEWED_SHA" "$F")
if [[ "$OUT" == PROCEED* && "$OUT" == *'VERDICT-NOTE ignored-fenced note 5011 line 2 -- PASS at exact head '* ]]; then
  pass "S295-6 #267 fenced verdict text ignored AND reported; does not displace the clear"
else
  fail "S295-6 got: $OUT"
fi

# S295-7 (safety pair): a QUOTED withhold still withholds — the ignore rules
# never swallow a withhold.
F=$(fixture \
  "$(note 5012 2026-12-06T10:00:00Z grace.phanes "## PASS at exact head $REVIEWED_SHA")" \
  "$(note 5013 2026-12-06T11:00:00Z grace.phanes '> HOLD')")
gate_blocks "$(gate "$REVIEWED_SHA" "$F")" \
  "S295-7 quoted HOLD still withholds (safety pair)"

# S295-8 (safety pair): inline-code masking never erases an anchor of a real
# retraction (the #292 B52-6 carve-out unchanged): prose outside the span
# keeps the withhold governing.
F=$(fixture \
  "$(note 5014 2026-12-06T10:00:00Z grace.phanes "## PASS at exact head $REVIEWED_SHA")" \
  "$(note 5015 2026-12-06T11:00:00Z grace.phanes 'approval `withheld` at '"$REVIEWED_SHA")")
gate_blocks "$(gate "$REVIEWED_SHA" "$F")" \
  "S295-8 inline-code carve-out unchanged: a real retraction still withholds"

# S295-9 (#284): ONE line-anchored verdict statement + ordinary prose
# elsewhere is recognised and governs (no ambiguity from the prose).
F=$(fixture "$(note 5016 2026-12-06T10:00:00Z grace.phanes "## PASS at exact head $REVIEWED_SHA

PASSED the full offline suite.")")
gate_allows "$(gate "$REVIEWED_SHA" "$F")" \
  "S295-9 #284 one line-anchored verdict + ordinary prose elsewhere governs"

# S295-10..13 (Maya HOLD 164205 remedies): the marker-gate class she proved
# swallowing live withholds must ALL withhold; the #242 shapes must govern
# WITH a visible descriptive annotation (nothing silent).

# S295-10 (P05): leading clear + "approval withheld for now" still withholds.
F=$(fixture "$(note 5017 2026-12-06T10:00:00Z grace.phanes "## PASS at exact head $REVIEWED_SHA

The earlier concern is addressed; approval withheld for now.")")
gate_blocks "$(gate "$REVIEWED_SHA" "$F")" \
  "S295-10 P05 live withhold after a leading clear still withholds"

# S295-11 (P06/P07): 'superseded review pending; approval withheld' and
# 'as noted in my earlier review, approval withheld pending rerun' withhold.
F=$(fixture "$(note 5018 2026-12-06T10:00:00Z grace.phanes "## PASS at exact head $REVIEWED_SHA

Superseded review pending; approval withheld.")")
gate_blocks "$(gate "$REVIEWED_SHA" "$F")" \
  "S295-11 P06 live withhold ('superseded review pending') still withholds"
F=$(fixture "$(note 5019 2026-12-06T10:00:00Z grace.phanes "## PASS at exact head $REVIEWED_SHA

As noted in my earlier review, approval withheld pending the secrets scan rerun.")")
gate_blocks "$(gate "$REVIEWED_SHA" "$F")" \
  "S295-11 P07 live withhold ('earlier review ... withheld pending') still withholds"

# S295-12 (P10): 'I discharged the earlier conditions; approval withheld for
# the new billing findings' withholds — the marker must not jump clauses.
F=$(fixture "$(note 5020 2026-12-06T10:00:00Z grace.phanes "## PASS at exact head $REVIEWED_SHA

I discharged the earlier conditions; approval withheld for the new billing findings.")")
gate_blocks "$(gate "$REVIEWED_SHA" "$F")" \
  "S295-12 P10 live withhold (discharged conditions, withheld for new findings) still withholds"

# S295-13: the #242 shapes govern WITH the descriptive annotation visible;
# a withhold scoped to a DIFFERENT head is about that head, not this one.
F=$(fixture "$(note 5021 2026-12-06T10:00:00Z grace.phanes "## PASS at exact head $REVIEWED_SHA

My approval is no longer withheld at deadbeefdeadbeefdeadbeefdeadbeefdeadbeef.")")
OUT=$(gate "$REVIEWED_SHA" "$F")
if [[ "$OUT" == PROCEED* && "$OUT" == *'VERDICT-NOTE descriptive-withheld-prose note 5021 line 3 -- My approval is no longer withheld at '* ]]; then
  pass "S295-13 #242 lifted-withhold shape governs WITH a visible annotation (nothing silent)"
else
  fail "S295-13 got: $OUT"
fi
F=$(fixture "$(note 5022 2026-12-06T10:00:00Z grace.phanes "## PASS at exact head $REVIEWED_SHA

Approval withheld at deadbeefdeadbeefdeadbeefdeadbeefdeadbeef; the reviewed head is fine.")")
OUT=$(gate "$REVIEWED_SHA" "$F")
if [[ "$OUT" == PROCEED* && "$OUT" == *'VERDICT-NOTE descriptive-withheld-prose note 5022 line 3 -- Approval withheld at '* ]]; then
  pass "S295-13b withhold scoped to a DIFFERENT head is descriptive about that head"
else
  fail "S295-13b got: $OUT"
fi

# S295-14 (Grace HOLD 164255 probes D1/D2/D3/D5/D6/D11): temporal words
# NEAR the withhold phrase never qualify — only the lifted-withhold
# construction or a different-head scope is descriptive. All six withhold.
F=$(fixture "$(note 5023 2026-12-06T10:00:00Z grace.phanes "## PASS at exact head $REVIEWED_SHA

Approval withheld until the earlier-noted security addendum lands.")")
gate_blocks "$(gate "$REVIEWED_SHA" "$F")" \
  "S295-14 D1 'until the earlier-noted addendum lands' still withholds"
F=$(fixture "$(note 5024 2026-12-06T10:00:00Z grace.phanes "## PASS at exact head $REVIEWED_SHA

Consent withheld pending the previously flagged KYB fix.")")
gate_blocks "$(gate "$REVIEWED_SHA" "$F")" \
  "S295-14 D2 'previously flagged' (not adjacent) still withholds"
F=$(fixture "$(note 5025 2026-12-06T10:00:00Z grace.phanes "## PASS at exact head $REVIEWED_SHA

I am withholding approval over the prior incident follow-up.")")
gate_blocks "$(gate "$REVIEWED_SHA" "$F")" \
  "S295-14 D3 present-progressive 'withholding approval over the prior incident' withholds"
F=$(fixture "$(note 5026 2026-12-06T10:00:00Z grace.phanes "## PASS at exact head $REVIEWED_SHA

Withholding approval; the deadline is no longer extendable.")")
gate_blocks "$(gate "$REVIEWED_SHA" "$F")" \
  "S295-14 D5 'no longer' modifying a NON-verdict word still withholds"
F=$(fixture "$(note 5027 2026-12-06T10:00:00Z grace.phanes "## PASS at exact head $REVIEWED_SHA

Approval withheld; the previous condition discharged for CI only.")")
gate_blocks "$(gate "$REVIEWED_SHA" "$F")" \
  "S295-14 D6 'previous condition discharged' (about a condition) still withholds"
F=$(fixture "$(note 5028 2026-12-06T10:00:00Z grace.phanes "## PASS at exact head $REVIEWED_SHA

Approval withheld; the superseded pipeline run needs a rerun first.")")
gate_blocks "$(gate "$REVIEWED_SHA" "$F")" \
  "S295-14 D11 'superseded pipeline run' (about a run) still withholds"

# S295-15 (Grace HOLD 164308 round-2 probes): descriptiveness is
# SENTENCE-scoped — a paragraph mixing a lift (or a different-head scope)
# with a LIVE keep-back withholds; and the different-head branch requires
# the withhold CONSTRUCTION itself scoped at <other-sha>.
F=$(fixture "$(note 5029 2026-12-06T10:00:00Z grace.phanes "## PASS at exact head $REVIEWED_SHA

My approval is no longer withheld for the earlier CI question. However, approval withheld for the new billing defect.")")
gate_blocks "$(gate "$REVIEWED_SHA" "$F")" \
  "S295-15 GX1 lift + live keep-back in one paragraph: the live sentence wins"
F=$(fixture "$(note 5030 2026-12-06T10:00:00Z grace.phanes "## PASS at exact head $REVIEWED_SHA

Approval withheld at deadbeefdeadbeefdeadbeefdeadbeefdeadbeef; approval withheld for the new billing defect.")")
gate_blocks "$(gate "$REVIEWED_SHA" "$F")" \
  "S295-15 GX2 different-head scope + live keep-back in one paragraph: withholds"
F=$(fixture "$(note 5031 2026-12-06T10:00:00Z grace.phanes "## PASS at exact head $REVIEWED_SHA

Approval withheld until the fix reviewed at 0123456789abcdef0123456789abcdef01234567 lands.")")
gate_blocks "$(gate "$REVIEWED_SHA" "$F")" \
  "S295-15 GX3 a cited SHA that is not the withhold's scope never makes it descriptive"

# S295-16 (Maya HOLD 164324 probes M1/M1b/M2/M3/M4/F2): descriptiveness is
# accounted per WITHHOLD WORD — a lift (or a different-head scope) covering
# one occurrence never launders a second, live occurrence in the same
# sentence or paragraph; a merely-cited SHA is not the withhold's scope.
F=$(fixture "$(note 5032 2026-12-06T10:00:00Z grace.phanes "## PASS at exact head $REVIEWED_SHA

Approval is no longer withheld for the billing gap, but withheld for the new secrets findings.")")
gate_blocks "$(gate "$REVIEWED_SHA" "$F")" \
  "S295-16 M1 comma-joined lift + live keep-back in one sentence: withholds"
F=$(fixture "$(note 5033 2026-12-06T10:00:00Z grace.phanes "## PASS at exact head $REVIEWED_SHA

I no longer hold my approval; approval withheld pending KYB.")")
gate_blocks "$(gate "$REVIEWED_SHA" "$F")" \
  "S295-16 M1b lifted hold + live withheld (semicolon split): withholds"
F=$(fixture "$(note 5034 2026-12-06T10:00:00Z grace.phanes "## PASS at exact head $REVIEWED_SHA

Approval withheld at deadbeefdeadbeefdeadbeefdeadbeefdeadbeef; approval withheld here too.")")
gate_blocks "$(gate "$REVIEWED_SHA" "$F")" \
  "S295-16 M2 different-head scope + live unscoped occurrence: withholds"
F=$(fixture "$(note 5035 2026-12-06T10:00:00Z grace.phanes "## PASS at exact head $REVIEWED_SHA

Approval withheld pending the secrets scan; the earlier round was at deadbeefdeadbeefdeadbeefdeadbeefdeadbeef.")")
gate_blocks "$(gate "$REVIEWED_SHA" "$F")" \
  "S295-16 M3 an incidental SHA never scopes the live occurrence: withholds"
F=$(fixture "$(note 5036 2026-12-06T10:00:00Z grace.phanes "## PASS at exact head $REVIEWED_SHA

Approval withheld at this head (not at the earlier deadbeefdeadbeefdeadbeefdeadbeefdeadbeef).")")
gate_blocks "$(gate "$REVIEWED_SHA" "$F")" \
  "S295-16 M4 withhold explicitly at THIS head: withholds"
F=$(fixture "$(note 5037 2026-12-06T10:00:00Z grace.phanes "## PASS at exact head $REVIEWED_SHA

Approval withheld pending the secrets scan; the earlier round was at deadbeefdeadbeefdeadbeefdeadbeefdeadbeef.")")
gate_blocks "$(gate "$REVIEWED_SHA" "$F")" \
  "S295-16 F2 inline-code-cited SHA does not scope the occurrence: withholds"

# S295-18 (Grace HOLD 164367 class C + Maya N4/N9): the different-head
# scope counts as descriptive ONLY when it ENDS the sentence — a live
# continuation keeps the occurrence live.
F=$(fixture "$(note 5045 2026-12-06T10:00:00Z grace.phanes "## PASS at exact head $REVIEWED_SHA

Approval withheld at deadbeefdeadbeefdeadbeefdeadbeefdeadbeef and here.")")
gate_blocks "$(gate "$REVIEWED_SHA" "$F")" \
  "S295-18 H3 scope + live continuation ('and here') withholds"
F=$(fixture "$(note 5046 2026-12-06T10:00:00Z grace.phanes "## PASS at exact head $REVIEWED_SHA

Approval withheld at deadbeefdeadbeefdeadbeefdeadbeefdeadbeef and here pending the new scan.")")
gate_blocks "$(gate "$REVIEWED_SHA" "$F")" \
  "S295-18 N4 scope + live continuation ('and here pending') withholds"
F=$(fixture "$(note 5047 2026-12-06T10:00:00Z grace.phanes "## PASS at exact head $REVIEWED_SHA

Approval withheld at deadbeefdeadbeefdeadbeefdeadbeefdeadbeef, though resolved here pending the new scan.")")
gate_blocks "$(gate "$REVIEWED_SHA" "$F")" \
  "S295-18 N9 scope + live continuation ('though resolved here') withholds"

# S295-19 (Grace HOLD 164388: re-pin classes A/B/D — the behaviour is fixed
# at this head, but a future refactor reintroducing the windowed lift or the
# inflected-only word list would have passed every other test). Each case is
# paired: the live shape must withhold, the lifted control must govern.
# Class A — bare infinitive "withhold" is accounted:
F=$(fixture "$(note 5048 2026-12-06T10:00:00Z grace.phanes "## PASS at exact head $REVIEWED_SHA

Approval is no longer withheld for X, I withhold my approval for Y.")")
gate_blocks "$(gate "$REVIEWED_SHA" "$F")" \
  "S295-19 A N2b bare-infinitive keep-back after a lift: withholds"
F=$(fixture "$(note 5049 2026-12-06T10:00:00Z grace.phanes "## PASS at exact head $REVIEWED_SHA

Although no longer withheld on X, I withhold on Y.")")
gate_blocks "$(gate "$REVIEWED_SHA" "$F")" \
  "S295-19 A N3 subordinate-clause bare-infinitive keep-back: withholds"
# Class B — near-gap adjacency (a neighbour's lift must not lift the
# next occurrence through any window):
F=$(fixture "$(note 5050 2026-12-06T10:00:00Z grace.phanes "## PASS at exact head $REVIEWED_SHA

My approval is no longer withheld, approval withheld for the new findings.")")
gate_blocks "$(gate "$REVIEWED_SHA" "$F")" \
  "S295-19 B H2 comma-joined near-gap: withholds"
F=$(fixture "$(note 5051 2026-12-06T10:00:00Z grace.phanes "## PASS at exact head $REVIEWED_SHA

Approval is no longer withheld (for the earlier gap), approval withheld for the new findings.")")
gate_blocks "$(gate "$REVIEWED_SHA" "$F")" \
  "S295-19 B H7 parenthetical near-gap: withholds"
F=$(fixture "$(note 5052 2026-12-06T10:00:00Z grace.phanes "## PASS at exact head $REVIEWED_SHA

I no longer hold this, approval withheld pending the secrets scan.")")
gate_blocks "$(gate "$REVIEWED_SHA" "$F")" \
  "S295-19 B N7 bare-hold lift + live withheld occurrence: withholds"
F=$(fixture "$(note 5053 2026-12-06T10:00:00Z grace.phanes "## PASS at exact head $REVIEWED_SHA

Although the lift is recorded, approval withheld for Y.")")
gate_blocks "$(gate "$REVIEWED_SHA" "$F")" \
  "S295-19 B N8 lift sentence + live keep-back sentence: withholds"
# Class D — a non-withhold verb ('held') can never lift an occurrence:
F=$(fixture "$(note 5054 2026-12-06T10:00:00Z grace.phanes "## PASS at exact head $REVIEWED_SHA

approval withheld, the matter held no longer relevant.")")
gate_blocks "$(gate "$REVIEWED_SHA" "$F")" \
  "S295-19 D H6 'held no longer' (unrelated verb) does not lift: withholds"
# Pair-controls — the lifted constructions still govern.
F=$(fixture "$(note 5055 2026-12-06T10:00:00Z grace.phanes "## PASS at exact head $REVIEWED_SHA

My approval is no longer withheld at deadbeefdeadbeefdeadbeefdeadbeefdeadbeef.")")
gate_allows "$(gate "$REVIEWED_SHA" "$F")" \
  "S295-19 control: the canonical lifted shape still governs"
F=$(fixture "$(note 5056 2026-12-06T10:00:00Z grace.phanes "## PASS at exact head $REVIEWED_SHA

I no longer hold my approval for the earlier question.")")
gate_allows "$(gate "$REVIEWED_SHA" "$F")" \
  "S295-19 control: bare-hold lifted construction still governs"

# S295-20 (Maya HOLD 164389): the sentence-final scope is checked against the
# FULL sentence remainder (a 26-space pad must not push 'and here' out of a
# window); invisibles and Cyrillic confusables are folded so a lookalike-
# spelled keep-back is classified, never silently skipped.
S295_20_PAD=$(python3 -c "print(' ' * 26)")
F=$(fixture "$(note 5057 2026-12-06T10:00:00Z grace.phanes "## PASS at exact head $REVIEWED_SHA

Approval withheld at deadbeefdeadbeefdeadbeefdeadbeefdeadbeef$S295_20_PAD and here pending the new scan.")")
gate_blocks "$(gate "$REVIEWED_SHA" "$F")" \
  "S295-20 F1 26-space pad cannot hide a live continuation from the scope-tail check"
F2A_BODY=$'Approval withh\u0435ld pending the secrets rerun.'
F=$(fixture "$(note 5058 2026-12-06T10:00:00Z grace.phanes "## PASS at exact head $REVIEWED_SHA

$F2A_BODY")")
gate_blocks "$(gate "$REVIEWED_SHA" "$F")" \
  "S295-20 F2a Cyrillic-e lookalike inside 'withheld' still withholds (folded)"
F2B_BODY=$'Approval with\u200bheld pending the secrets rerun.'
F=$(fixture "$(note 5059 2026-12-06T10:00:00Z grace.phanes "## PASS at exact head $REVIEWED_SHA

$F2B_BODY")")
gate_blocks "$(gate "$REVIEWED_SHA" "$F")" \
  "S295-20 F2b zero-width split inside 'withheld' still withholds (folded)"

# S295-21 (Maya HOLD 164451): NFKC folds the fullwidth/math planes at the
# paragraph join; the confusables map covers Greek omicron, capital Cyrillic
# Н, shha, л/д/н; lookalike TOKEN lines are asymmetric — a lookalike
# WITHHOLDING token withholds, a lookalike CLEAR never clears; everything is
# annotated, nothing silent.
F7101_BODY=$'Approval \uff57\uff49\uff54\uff48\uff48\uff45\uff4c\uff44 pending the secrets rerun.'
F=$(fixture "$(note 5060 2026-12-06T10:00:00Z grace.phanes "## PASS at exact head $REVIEWED_SHA

$F7101_BODY")")
gate_blocks "$(gate "$REVIEWED_SHA" "$F")" \
  "S295-21 P7101 fullwidth keep-back classified (NFKC): withholds"
MATHBOLD=$'\U0001D416\U0001D408\U0001D413\U0001D407\U0001D407\U0001D404\U0001D40B\U0001D403'
F=$(fixture "$(note 5061 2026-12-06T10:00:00Z grace.phanes "## PASS at exact head $REVIEWED_SHA

Approval $MATHBOLD pending the secrets rerun.")")
gate_blocks "$(gate "$REVIEWED_SHA" "$F")" \
  "S295-21 P7114 math-bold keep-back classified (NFKC): withholds"
P7103_CHR=$'\u03bf'

P7103_BODY=$'Approval withh\u03bfld pending the secrets rerun.'
F=$(fixture "$(note 5062 2026-12-06T10:00:00Z grace.phanes "## PASS at exact head $REVIEWED_SHA

Approval withh$P7103_CHRld pending the secrets rerun.")")
gate_blocks "$(gate "$REVIEWED_SHA" "$F")" \
  "S295-21 P7103 Greek-omicron keep-back classified: withholds"
P7104_CHR=$'\u041d'

P7104_BODY=$'Approval is on \u041dOLD pending the secrets rerun.'
F=$(fixture "$(note 5063 2026-12-06T10:00:00Z grace.phanes "## PASS at exact head $REVIEWED_SHA

Approval is on $P7104_CHROLD pending the secrets rerun.")")
gate_blocks "$(gate "$REVIEWED_SHA" "$F")" \
  "S295-21 P7104 capital-Cyrillic-N keep-back classified: withholds"
P7106_CHR=$'\u04bb'

P7106_BODY=$'Approval wit\u04bbheld pending the secrets rerun.'
F=$(fixture "$(note 5064 2026-12-06T10:00:00Z grace.phanes "## PASS at exact head $REVIEWED_SHA

Approval wit$P7106_CHRheld pending the secrets rerun.")")
gate_blocks "$(gate "$REVIEWED_SHA" "$F")" \
  "S295-21 P7106 shha keep-back classified: withholds"
P7107_CHR=$'\u043b'

P7107_BODY=$'Approval withhe\u043bd pending the secrets rerun.'
F=$(fixture "$(note 5065 2026-12-06T10:00:00Z grace.phanes "## PASS at exact head $REVIEWED_SHA

Approval withhe$P7107_CHRd pending the secrets rerun.")")
gate_blocks "$(gate "$REVIEWED_SHA" "$F")" \
  "S295-21 P7107 Cyrillic-l keep-back classified: withholds"
P7108_CHR=$'\u0434'

P7108_BODY=$'Approval withhel\u0434 pending the secrets rerun.'
F=$(fixture "$(note 5066 2026-12-06T10:00:00Z grace.phanes "## PASS at exact head $REVIEWED_SHA

Approval withhel$P7108_CHR pending the secrets rerun.")")
gate_blocks "$(gate "$REVIEWED_SHA" "$F")" \
  "S295-21 P7108 Cyrillic-d keep-back classified: withholds"

P7109_BODY=$'My co\u043dsent is withheld pending the secrets rerun.'
P7109_CHR=$'\u043d'
F=$(fixture "$(note 5067 2026-12-06T10:00:00Z grace.phanes "## PASS at exact head $REVIEWED_SHA

$P7109_BODY")")
gate_blocks "$(gate "$REVIEWED_SHA" "$F")" \
  "S295-21 P7109 Cyrillic-consent keep-back classified: withholds"
P7110_BODY=$'\uff28\uff2f\uff2c\uff24'
F=$(fixture "$(note 5068 2026-12-06T10:00:00Z grace.phanes "## PASS at exact head $REVIEWED_SHA

$P7110_BODY")")
OUT=$(gate "$REVIEWED_SHA" "$F")
if [[ "$OUT" != PROCEED* ]] || [[ "$OUT" == *'VERDICT-NOTE lookalike-normalized'* ]]; then
  # a REFUSE is itself safe (the withhold binds); an annotated PROCEED is the documented-cost path
  pass "S295-21 P7110 fullwidth token line: classified or annotated, never silent"
else
  fail "S295-21 P7110 got: $OUT"
fi

# S295-22 (Maya HOLD 164569 round-7 classes + Grace 164388 pin-presence
# demand — ADDED at this head; the 11b80a6 commit message overclaimed these
# pins, corrected here): token-position homoglyph keeps are classified
# (withhold — the safe direction); a lookalike CLEAR never clears; the
# nu-shape is documented inert (nu is not an H homoglyph). Bodies are
# precomputed with $'...' because zsh does not interpret \uXXXX inside
# double quotes.
R7H1A_BODY=$'\u041dOLD pending the secrets rerun.'
R7H1B_BODY=$'\u043dOLD pending the secrets rerun.'
R7H2_BODY=$'\u0397OLD pending the secrets rerun.'
R7CLEAR_BODY=$'\u0420ASS at deadbeefdeadbeefdeadbeefdeadbeefdeadbeef'
R7NU_BODY=$'\u03bdOLD pending the secrets rerun.'
F=$(fixture "$(note 5070 2026-12-06T10:00:00Z grace.phanes "## PASS at exact head $REVIEWED_SHA

$R7H1A_BODY")")
gate_blocks "$(gate "$REVIEWED_SHA" "$F")" \
  "S295-22 R7-H1 capital-Cyrillic-n token keep-back classified: withholds"
F=$(fixture "$(note 5071 2026-12-06T10:00:00Z grace.phanes "## PASS at exact head $REVIEWED_SHA

$R7H1B_BODY")")
gate_blocks "$(gate "$REVIEWED_SHA" "$F")" \
  "S295-22 R7-H1 lowercase-Cyrillic-n token keep-back classified: withholds"
F=$(fixture "$(note 5072 2026-12-06T10:00:00Z grace.phanes "## PASS at exact head $REVIEWED_SHA

$R7H2_BODY")")
gate_blocks "$(gate "$REVIEWED_SHA" "$F")" \
  "S295-22 R7-H2 Greek-capital-eta token keep-back classified: withholds"
F=$(fixture "$(note 5073 2026-12-06T10:00:00Z grace.phanes "## PASS at exact head $REVIEWED_SHA

$R7CLEAR_BODY")")
gate_allows "$(gate "$REVIEWED_SHA" "$F")" \
  "S295-22 control: lookalike CLEAR never clears (annotated only)"
F=$(fixture "$(note 5074 2026-12-06T10:00:00Z grace.phanes "## PASS at exact head $REVIEWED_SHA

$R7NU_BODY")")
OUT=$(gate "$REVIEWED_SHA" "$F")
if [[ "$OUT" != PROCEED* ]] || [[ "$OUT" == *'lookalike-normalized'* ]]; then
  pass "S295-22 nu-shape: classified or annotated, never fully silent"
else
  fail "S295-22 nu-shape silent: $OUT"
fi

# S295-23 (Maya HOLD 164664 R8-H1/H2): BLOCKED/CONDITIONAL/CHANGES-REQUESTED
# token lookalikes (В/К/Τ/Ϲ homoglyphs) are classified — withholds; the
# retraction-word lookalike (withΗeld) binds; the fold runs BEFORE NFKC so
# the lunate sigma Ϲ (NFKC -> Σ) is still seen by the map; invalid
# lookalikes (Κ/Τ at the C position) are correctly inert.
B8H1_BODY=$'\u0412LOCKED pending the secrets rerun.'
B8H1B_BODY=$'BLOC\u041aED pending the secrets rerun.'
B8H1D_BODY=$'CONDI\u03a4IONAL on the secrets rerun.'
B8H2A_BODY=$'My consent is with\u0397eld pending X.'
B8H2C_BODY=$'\u03f9HANGES REQUESTED on the secrets rerun.'
F=$(fixture "$(note 5075 2026-12-06T10:00:00Z grace.phanes "## PASS at exact head $REVIEWED_SHA

$B8H1_BODY")")
gate_blocks "$(gate "$REVIEWED_SHA" "$F")" \
  "S295-23 R8-H1 ВLOCKED keep-back classified: withholds"
F=$(fixture "$(note 5076 2026-12-06T10:00:00Z grace.phanes "## PASS at exact head $REVIEWED_SHA

$B8H1B_BODY")")
gate_blocks "$(gate "$REVIEWED_SHA" "$F")" \
  "S295-23 R8-H1 BLOCКED (K homoglyph) keep-back classified: withholds"
F=$(fixture "$(note 5077 2026-12-06T10:00:00Z grace.phanes "## PASS at exact head $REVIEWED_SHA

$B8H1D_BODY")")
gate_blocks "$(gate "$REVIEWED_SHA" "$F")" \
  "S295-23 R8-H1 CONDIΤIONAL (T homoglyph) keep-back classified: withholds"
F=$(fixture "$(note 5078 2026-12-06T10:00:00Z grace.phanes "## PASS at exact head $REVIEWED_SHA

$B8H2A_BODY")")
gate_blocks "$(gate "$REVIEWED_SHA" "$F")" \
  "S295-23 R8-H2 withΗeld retraction-word lookalike binds: withholds"
F=$(fixture "$(note 5079 2026-12-06T10:00:00Z grace.phanes "## PASS at exact head $REVIEWED_SHA

$B8H2C_BODY")")
gate_blocks "$(gate "$REVIEWED_SHA" "$F")" \
  "S295-23 R8-H2 ϹHANGES REQUESTED (lunate sigma) classified: withholds"

# ────────────────────────────────────────────────────────────────────
print "\nPart D — #289 mr-approve evidence gate (cmd_mr_approve, stubbed transport, no network)"

APPROVE_SHA='deadbeefdeadbeefdeadbeefdeadbeefdeadbeef'
OTHER_SHA='0123456789abcdef0123456789abcdef01234567'
APPROVE_CALL_LOG="$TMPROOT/approve-calls.log"
APPROVE_POST_LOG="$TMPROOT/approve-posts.log"
approve_mr_author='sophia.phanes'
approve_notes_fixture='[]'
approve_notes_http=200
approve_commits_fixture='[]'
approve_commits_http=200

api_get() {
  if [[ "$1" == "/user" ]]; then
    _API_STATUS=200
    _API_RESPONSE='{"username":"emma.phanes","id":7}'
    return 0
  fi
  print -r -- "GET:$1" >> "$APPROVE_CALL_LOG"
  case "$1" in
    */approvals)
      _API_STATUS=200
      _API_RESPONSE='{"approvals_required": 0, "approved_by": [{"user": {"username": "'"${APPROVE_APPROVER:-grace.phanes}"'"}}]}'
      return 0 ;;
    */notes*)
      _API_STATUS="$approve_notes_http"
      _API_RESPONSE="$approve_notes_fixture"
      return 0 ;;
    */commits*)
      _API_STATUS="$approve_commits_http"
      _API_RESPONSE="$approve_commits_fixture"
      return 0 ;;
    *)
      _API_STATUS=200
      _API_RESPONSE='{"sha": "'"$APPROVE_SHA"'", "author": {"username": "'"$approve_mr_author"'"}}'
      return 0 ;;
  esac
}
api_post() { print -r -- "POST:$1" >> "$APPROVE_POST_LOG"; _API_STATUS=201; _API_RESPONSE='{"id": 700001}'; return 0; }
api_put() { print -r -- "unexpected PUT:$1" >> "$APPROVE_CALL_LOG"; return 99; }
api_call() { print -r -- "unexpected api_call:$1" >> "$APPROVE_CALL_LOG"; return 99; }

approve_run() {
  : > "$APPROVE_CALL_LOG"; : > "$APPROVE_POST_LOG"
  RC=0
  OUT=$(cmd_mr_approve oelite/test/project 999 "$@" 2>&1) || RC=$?
}

# D1: the author is still refused first, before any evidence read.
approve_mr_author='grace.phanes'
approve_run grace
if [[ $RC -ne 0 && "$OUT" == *'author_identity_refused'* ]] && ! grep -q '/notes' "$APPROVE_CALL_LOG" && ! grep -q 'POST' "$APPROVE_POST_LOG"; then
  pass "D1 author refusal precedes the #289 evidence read (no notes GET, no POST)"
else
  fail "D1 got rc=$RC out=$OUT calls=$(cat "$APPROVE_CALL_LOG")"
fi
approve_mr_author='sophia.phanes'

# D2: no note by the approver at the head refuses (named reason, no POST).
approve_notes_fixture="[$(note 21 2026-12-06T09:00:00Z maya.phanes '## HOLD: fixture note')]"
approve_run grace
if [[ $RC -ne 0 && "$OUT" == *'approval_requires_head_note grace.phanes'* ]] && ! grep -q 'POST' "$APPROVE_POST_LOG"; then
  pass "D2 approver with no head note refuses (approval_requires_head_note, no approve POST)"
else
  fail "D2 got rc=$RC out=$OUT posts=$(cat "$APPROVE_POST_LOG")"
fi

# D3: a note citing an OLDER SHA is not a review at this head.
approve_notes_fixture="[$(note 22 2026-12-06T09:00:00Z grace.phanes "## PASS at $OTHER_SHA")]"
approve_run grace
if [[ $RC -ne 0 && "$OUT" == *'approval_requires_head_note grace.phanes'* ]] && ! grep -q 'POST' "$APPROVE_POST_LOG"; then
  pass "D3 note citing another SHA is not head-note evidence"
else
  fail "D3 got rc=$RC out=$OUT posts=$(cat "$APPROVE_POST_LOG")"
fi

# D4: a head-citing note by a DIFFERENT user is not the approver's review.
approve_notes_fixture="[$(note 23 2026-12-06T09:00:00Z maya.phanes "reviewed at $APPROVE_SHA")]"
approve_run grace
if [[ $RC -ne 0 && "$OUT" == *'approval_requires_head_note grace.phanes'* ]] && ! grep -q 'POST' "$APPROVE_POST_LOG"; then
  pass "D4 another user's head note does not satisfy the approver's evidence rule"
else
  fail "D4 got rc=$RC out=$OUT posts=$(cat "$APPROVE_POST_LOG")"
fi

# D5: a system note (even with the head SHA) is not review evidence.
approve_notes_fixture='[{"id": 24, "system": true, "created_at": "2026-12-06T09:00:00Z", "author": {"username": "grace.phanes"}, "body": "'"approved at $APPROVE_SHA"'"}]'
approve_run grace
if [[ $RC -ne 0 && "$OUT" == *'approval_requires_head_note grace.phanes'* ]] && ! grep -q 'POST' "$APPROVE_POST_LOG"; then
  pass "D5 system notes never count as review evidence"
else
  fail "D5 got rc=$RC out=$OUT posts=$(cat "$APPROVE_POST_LOG")"
fi

# D6: the legitimate flow — reviewer reviews at the head, posts, then approves —
# proceeds unchanged, with the transport sequence read → notes → commits → POST.
approve_notes_fixture="[$(note 25 2026-12-06T09:00:00Z grace.phanes "## PASS at exact head $APPROVE_SHA")]"
approve_run grace
if [[ $RC -eq 0 && "$OUT" == *'approved by grace (grace.phanes)'* ]] && grep -q 'POST:/projects/oelite%2Ftest%2Fproject/merge_requests/999/approve' "$APPROVE_POST_LOG" &&
   grep -q '/notes' "$APPROVE_CALL_LOG" && grep -q '/commits' "$APPROVE_CALL_LOG"; then
  pass "D6 reviewer-reviews-then-approves works unchanged (notes + commits read, approve POST sent)"
else
  fail "D6 got rc=$RC out=$OUT posts=$(cat "$APPROVE_POST_LOG") calls=$(cat "$APPROVE_CALL_LOG")"
fi

# D7: emma (merge authority) may approve without a head note.
APPROVE_APPROVER='emma.phanes'
approve_notes_fixture='[]'
approve_run emma
if [[ $RC -eq 0 && "$OUT" == *'approved by emma'* ]] && grep -q 'POST:/projects/oelite%2Ftest%2Fproject/merge_requests/999/approve' "$APPROVE_POST_LOG"; then
  pass "D7 emma exemption: merge authority approves without a head note"
else
  fail "D7 got rc=$RC out=$OUT posts=$(cat "$APPROVE_POST_LOG")"
fi
APPROVE_APPROVER='grace.phanes'

# D8: the substitute flow never bypasses the rule for a non-emma approver — the
# substitute (here: any non-emma identity) must satisfy the same head-note rule.
approve_notes_fixture='[]'
approve_run olivia
if [[ $RC -ne 0 && "$OUT" == *'approval_requires_head_note olivia.phanes'* ]] && ! grep -q 'POST' "$APPROVE_POST_LOG"; then
  pass "D8 non-emma identity (substitute or otherwise) still requires its own head note"
else
  fail "D8 got rc=$RC out=$OUT posts=$(cat "$APPROVE_POST_LOG")"
fi

# D9: notes evidence unavailable refuses fail closed.
approve_notes_http=500
approve_run grace
if [[ $RC -ne 0 && "$OUT" == *'head_note_evidence_unavailable'* ]] && ! grep -q 'POST' "$APPROVE_POST_LOG"; then
  pass "D9 notes read failure refuses fail closed before the commits read"
else
  fail "D9 got rc=$RC out=$OUT posts=$(cat "$APPROVE_POST_LOG")"
fi
approve_notes_http=200

# D10: commits evidence unavailable refuses fail closed (head note present).
approve_notes_fixture="[$(note 25 2026-12-06T09:00:00Z grace.phanes "## PASS at exact head $APPROVE_SHA")]"
approve_commits_http=500
approve_run grace
if [[ $RC -ne 0 && "$OUT" == *'branch_committer_evidence_unavailable'* ]] && ! grep -q 'POST' "$APPROVE_POST_LOG"; then
  pass "D10 commits read failure refuses fail closed"
else
  fail "D10 got rc=$RC out=$OUT posts=$(cat "$APPROVE_POST_LOG")"
fi
approve_commits_http=200

# D11: commit author_email match refuses (approver_is_branch_committer).
approve_commits_fixture='[{"id": "c1", "author_name": "Sophia", "author_email": "daniel@phanes.ltd", "committer_email": "sophia@phanes.ltd"}]'
approve_notes_fixture="[$(note 26 2026-12-06T09:00:00Z daniel.phanes "reviewed at $APPROVE_SHA")]"
approve_run daniel
if [[ $RC -ne 0 && "$OUT" == *'approver_is_branch_committer daniel.phanes'* ]] && ! grep -q 'POST' "$APPROVE_POST_LOG"; then
  pass "D11 approver whose role email is a commit author_email refuses"
else
  fail "D11 got rc=$RC out=$OUT posts=$(cat "$APPROVE_POST_LOG")"
fi

# D12: the author-field-mismatch case (!1581): author NAME says Grace, the
# commit EMAILS say grace@phanes.ltd — refusing is the point of AC2.
approve_commits_fixture='[{"id": "c2", "author_name": "Grace Reviewer", "author_email": "grace@phanes.ltd", "committer_email": "grace@phanes.ltd"}]'
approve_notes_fixture="[$(note 27 2026-12-06T09:00:00Z grace.phanes "reviewed at $APPROVE_SHA")]"
approve_run grace
if [[ $RC -ne 0 && "$OUT" == *'approver_is_branch_committer grace.phanes'* ]] && ! grep -q 'POST' "$APPROVE_POST_LOG"; then
  pass "D12 author-field mismatch (name vs email) still refuses"
else
  fail "D12 got rc=$RC out=$OUT posts=$(cat "$APPROVE_POST_LOG")"
fi

# D13: committer_email-only match refuses (role email on the commit side).
approve_commits_fixture='[{"id": "c3", "author_name": "Sophia", "author_email": "sophia@phanes.ltd", "committer_email": "olivia@phanes.ltd"}]'
approve_notes_fixture="[$(note 28 2026-12-06T09:00:00Z olivia.phanes "reviewed at $APPROVE_SHA")]"
approve_run olivia
if [[ $RC -ne 0 && "$OUT" == *'approver_is_branch_committer olivia.phanes'* ]] && ! grep -q 'POST' "$APPROVE_POST_LOG"; then
  pass "D13 committer_email-only match refuses"
else
  fail "D13 got rc=$RC out=$OUT posts=$(cat "$APPROVE_POST_LOG")"
fi

# D14: clean branch (no role-email match) approves after the head-note rule.
approve_commits_fixture='[{"id": "c4", "author_name": "Sophia", "author_email": "sophia@phanes.ltd", "committer_email": "sophia@phanes.ltd"}]'
approve_notes_fixture="[$(note 29 2026-12-06T09:00:00Z grace.phanes "reviewed at $APPROVE_SHA")]"
approve_run grace
if [[ $RC -eq 0 && "$OUT" == *'approved by grace (grace.phanes)'* ]] && grep -q 'POST:/projects/oelite%2Ftest%2Fproject/merge_requests/999/approve' "$APPROVE_POST_LOG"; then
  pass "D14 unrelated committer emails do not block a legitimate reviewer approval"
else
  fail "D14 got rc=$RC out=$OUT posts=$(cat "$APPROVE_POST_LOG")"
fi

# D15: a case-insensitive email match still refuses.
approve_commits_fixture='[{"id": "c5", "author_email": "GRACE@PHANES.LTD", "committer_email": "sophia@phanes.ltd"}]'
approve_run grace
if [[ $RC -ne 0 && "$OUT" == *'approver_is_branch_committer grace.phanes'* ]] && ! grep -q 'POST' "$APPROVE_POST_LOG"; then
  pass "D15 email match is case-insensitive"
else
  fail "D15 got rc=$RC out=$OUT posts=$(cat "$APPROVE_POST_LOG")"
fi

print "Results: $PASS passed, $FAIL failed"
if [[ $FAIL -ne 0 ]]; then
  exit 1
fi
exit 0
