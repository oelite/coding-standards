#!/bin/bash
# Offline regression tests for credential-overlap.sh fingerprint (#123).
# Synthetic values only: no real .env is read, no service/network is contacted,
# and no actual credential is ever handled. The fingerprint subcommand must
# record only a SHA-256 prefix plus a timestamp and never echo the value.
#
# Known fail-closed quirk (documented in the script header, not changed here):
# a value piped WITHOUT a trailing newline is refused — `read` hits EOF before
# the line delimiter and returns nonzero, so the partial value is discarded.
# All fixtures below therefore pipe values WITH a trailing newline.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
STACK_DIR="$(cd "$SCRIPT_DIR/../.." && pwd)"
OVERLAP_SCRIPT="$STACK_DIR/scripts/credential-overlap.sh"

PASS=0
FAIL=0
assert_contains() {
  local desc="$1" hay="$2" needle="$3"
  if printf '%s' "$hay" | grep -qF -- "$needle"; then
    PASS=$((PASS + 1)); echo "  PASS: $desc"
  else
    FAIL=$((FAIL + 1)); echo "  FAIL: $desc — expected: $needle"
  fi
}
assert_not_contains() {
  local desc="$1" hay="$2" needle="$3"
  if printf '%s' "$hay" | grep -qF -- "$needle"; then
    FAIL=$((FAIL + 1)); echo "  FAIL: $desc — unexpected: $needle"
  else
    PASS=$((PASS + 1)); echo "  PASS: $desc"
  fi
}

SYNTHETIC_A='SyntheticOfflineFixtureValue-001'
SYNTHETIC_B='SyntheticOfflineFixtureValue-002'
EXPECTED_A="$(printf '%s' "$SYNTHETIC_A" | shasum -a 256 | cut -c1-12)"
EXPECTED_B="$(printf '%s' "$SYNTHETIC_B" | shasum -a 256 | cut -c1-12)"

# Synthetic value records the exact expected SHA-256 prefix with a UTC timestamp.
out="$(printf '%s\n' "$SYNTHETIC_A" | bash "$OVERLAP_SCRIPT" fingerprint 2>&1)"; st=$?
[ "$st" -eq 0 ] && { PASS=$((PASS + 1)); echo '  PASS: fingerprint exits 0'; } || { FAIL=$((FAIL + 1)); echo "  FAIL: fingerprint exit $st"; }
assert_contains 'fingerprint uses sha256 scheme' "$out" 'fingerprint=sha256:'
assert_contains 'fingerprint matches expected prefix' "$out" "fingerprint=sha256:$EXPECTED_A"
assert_contains 'fingerprint is timestamped' "$out" 'recorded_at='
ts="$(printf '%s' "$out" | grep -oE 'recorded_at=[0-9T:-]+Z')"
printf '%s' "$ts" | grep -Eq '^recorded_at=[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$' \
  && { PASS=$((PASS + 1)); echo '  PASS: timestamp is UTC ISO-8601'; } \
  || { FAIL=$((FAIL + 1)); echo "  FAIL: timestamp format: $ts"; }
assert_not_contains 'value never echoed' "$out" "$SYNTHETIC_A"

# Different values produce different fingerprints.
out="$(printf '%s\n' "$SYNTHETIC_B" | bash "$OVERLAP_SCRIPT" fingerprint 2>&1)"
assert_contains 'second value has distinct fingerprint' "$out" "fingerprint=sha256:$EXPECTED_B"
assert_not_contains 'second value never echoed' "$out" "$SYNTHETIC_B"

# Empty input refuses without producing a fingerprint line.
set +e
out="$(printf '' | bash "$OVERLAP_SCRIPT" fingerprint 2>&1)"; st=$?
set -e
[ "$st" -ne 0 ] && { PASS=$((PASS + 1)); echo '  PASS: empty input refused'; } || { FAIL=$((FAIL + 1)); echo '  FAIL: empty input accepted'; }
assert_contains 'empty-input refusal states requirement' "$out" 'nonempty value on stdin'
assert_not_contains 'empty refusal prints no fingerprint' "$out" 'fingerprint=sha256:'

# Whitespace-only (newline-only) input refuses.
set +e
out="$(printf '\n' | bash "$OVERLAP_SCRIPT" fingerprint 2>&1)"; st=$?
set -e
[ "$st" -ne 0 ] && { PASS=$((PASS + 1)); echo '  PASS: newline-only input refused'; } || { FAIL=$((FAIL + 1)); echo '  FAIL: newline-only input accepted'; }

# Multi-line input refuses rather than guessing which line is the credential.
set +e
out="$(printf '%s\n%s\n' "$SYNTHETIC_A" "$SYNTHETIC_B" | bash "$OVERLAP_SCRIPT" fingerprint 2>&1)"; st=$?
set -e
[ "$st" -ne 0 ] && { PASS=$((PASS + 1)); echo '  PASS: multi-line input refused'; } || { FAIL=$((FAIL + 1)); echo '  FAIL: multi-line input accepted'; }
assert_contains 'multi-line refusal explains one-value rule' "$out" 'exactly one value on stdin'
assert_not_contains 'multi-line refusal echoes no values' "$out" "$SYNTHETIC_A"
assert_not_contains 'multi-line refusal echoes no values' "$out" "$SYNTHETIC_B"

echo "Results: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
