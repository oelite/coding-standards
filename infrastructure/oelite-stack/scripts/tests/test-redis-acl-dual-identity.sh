#!/bin/bash
# Offline regression tests for the Redis ACL dual-identity path (#108, #123 gate).
# All runs use isolated temporary directories with synthetic ACL lines, synthetic
# evidence files and synthetic credentials; no real secret is read, no service or
# network is contacted, and nothing is executed against a live stack.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
STACK_DIR="$(cd "$SCRIPT_DIR/../.." && pwd)"
WORKDIR="$(mktemp -d)"
trap 'rm -rf "$WORKDIR"' EXIT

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
check_status() {
  local desc="$1" status="$2" want_ok="$3"
  if [ "$want_ok" = ok ] && [ "$status" -eq 0 ]; then
    PASS=$((PASS + 1)); echo "  PASS: $desc"
  elif [ "$want_ok" = refuse ] && [ "$status" -ne 0 ]; then
    PASS=$((PASS + 1)); echo "  PASS: $desc"
  else
    FAIL=$((FAIL + 1)); echo "  FAIL: $desc — exit $status"
  fi
}

echo "== 1. Gate: redis overlap blocked without acl-dual-identity.txt (#123 AC) =="
mkdir -p "$WORKDIR/g1"
{
  printf '# synthetic consumer inventory (v1) — offline fixture\n'
  printf 'service=redis\n'
  printf 'identity=redis_legacy\n'
  printf 'replacement=redis_replacement\n'
  printf 'backup_ref=sm://synthetic-vault/redis/backup-2026-11\n'
  printf 'consumer|consumer-a|emma|1|appsettings.consumer-a.json|yes\n'
} >"$WORKDIR/g1/inventory.txt"
mkdir -p "$WORKDIR/g1/evidence"
printf 'synthetic baseline health\n' >"$WORKDIR/g1/evidence/prechange-health.txt"
printf 'synthetic backup confirmation\n' >"$WORKDIR/g1/evidence/backup-confirmed.txt"
st=0
out="$(bash "$STACK_DIR/scripts/credential-overlap.sh" gates --service redis \
  --inventory "$WORKDIR/g1/inventory.txt" --evidence-dir "$WORKDIR/g1/evidence" \
  --maintenance-window-approved 2>&1)" || st=$?
check_status "gate refuses without acl-dual-identity.txt" "$st" refuse
assert_contains "refusal names the missing dual-identity evidence" "$out" "acl-dual-identity.txt"

echo "== 2. Gate: redis overlap passes with non-empty acl-dual-identity.txt =="
mkdir -p "$WORKDIR/g2/evidence"
cp "$WORKDIR/g1/inventory.txt" "$WORKDIR/g2/inventory.txt"
printf 'synthetic baseline health\n' >"$WORKDIR/g2/evidence/prechange-health.txt"
printf 'synthetic backup confirmation\n' >"$WORKDIR/g2/evidence/backup-confirmed.txt"
printf '# synthetic dual-identity evidence (offline fixture)\npath=ACL-file multi-identity\n' \
  >"$WORKDIR/g2/evidence/acl-dual-identity.txt"
st=0
out="$(bash "$STACK_DIR/scripts/credential-overlap.sh" gates --service redis \
  --inventory "$WORKDIR/g2/inventory.txt" --evidence-dir "$WORKDIR/g2/evidence" \
  --maintenance-window-approved 2>&1)" || st=$?
check_status "gate passes with dual-identity evidence present" "$st" ok
assert_contains "gate confirms prerequisites" "$out" "GATES PASSED"

echo "== 3. Sanitizer: ACL password tokens stripped, identity/flags preserved =="
cat >"$WORKDIR/users.acl" <<'EOF'
user nexus on >NEXUS_REAL_SECRET_9x ~* &* +@read +@write +@connection +ping +info -@dangerous
user default off
EOF
SANITIZED="$(sed -E 's/(^| )[#><][^ ]*//g' "$WORKDIR/users.acl" | grep '^user ')"
assert_contains "username preserved" "$SANITIZED" "user nexus on"
assert_contains "key/channel patterns preserved" "$SANITIZED" "~* &*"
assert_contains "dangerous class denied" "$SANITIZED" "-@dangerous"
assert_not_contains "plaintext token stripped" "$SANITIZED" "NEXUS_REAL_SECRET_9x"

echo "== 4. Dual-identity parsing: two enabled users; default-off detected =="
cat >"$WORKDIR/users2.acl" <<'EOF'
user proj_a on >AAA ~* &* +@read -@dangerous
user proj_b on >BBB ~* &* +@read -@dangerous
user default off
EOF
ON_COUNT="$(awk '$3=="on"{c++} END{print c+0}' "$WORKDIR/users2.acl")"
DEFAULT_STATE="$(awk '$2=="default"{print $3}' "$WORKDIR/users2.acl" | head -n1)"
if [ "$ON_COUNT" -ge 2 ]; then PASS=$((PASS+1)); echo "  PASS: two simultaneous enabled identities detected"; else FAIL=$((FAIL+1)); echo "  FAIL: dual-identity count (got $ON_COUNT)"; fi
if [ "$DEFAULT_STATE" = "off" ]; then PASS=$((PASS+1)); echo "  PASS: legacy default disabled state detected"; else FAIL=$((FAIL+1)); echo "  FAIL: default state (got $DEFAULT_STATE)"; fi

echo "== 5. ACL policy invariant: every project user denies @dangerous =="
BAD="$(grep '^user ' "$WORKDIR/users2.acl" | awk '$2=="on" && $0 !~ /-@dangerous/' || true)"
if [ -z "$BAD" ]; then PASS=$((PASS+1)); echo "  PASS: all enabled synthetic users deny @dangerous"; else FAIL=$((FAIL+1)); echo "  FAIL: enabled user without -@dangerous: $BAD"; fi

echo "== 6. Fingerprint helper: format + empty-value refusal (synthetic value) =="
FP="$(printf 'synthetic-value-0123456789\n' | bash "$STACK_DIR/scripts/credential-overlap.sh" fingerprint)"
if printf '%s' "$FP" | grep -Eq '^fingerprint=sha256:[0-9a-f]{12} recorded_at=[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z$'; then
  PASS=$((PASS+1)); echo "  PASS: fingerprint output format"
else
  FAIL=$((FAIL+1)); echo "  FAIL: fingerprint format: $FP"
fi
st=0
out="$(printf '' | bash "$STACK_DIR/scripts/credential-overlap.sh" fingerprint 2>&1)" || st=$?
check_status "fingerprint refuses empty value" "$st" refuse
assert_contains "empty-value refusal message" "$out" "requires a nonempty value"

echo "== 7. Runbook §5 anchors (dual-identity contract) =="
RB="$STACK_DIR/docs/CREDENTIAL-OVERLAP-RUNBOOK.md"
assert_contains "runbook names the evidence artifact" "$(cat "$RB")" "acl-dual-identity.txt"
assert_contains "runbook documents ACL SETUSER add semantics" "$(cat "$RB")" "ACL SETUSER"
assert_contains "runbook documents ACL DELUSER connection kill" "$(cat "$RB")" "ACL DELUSER"
assert_contains "runbook records reconnect/close requirement" "$(cat "$RB")" "reconnect and close"

echo "== 8. Evidence generator: syntax + secret hygiene =="
GEN="$STACK_DIR/scripts/uat-redis-acl-dual-identity-evidence.sh"
if bash -n "$GEN"; then PASS=$((PASS+1)); echo "  PASS: generator parses (bash -n)"; else FAIL=$((FAIL+1)); echo "  FAIL: generator syntax"; fi
assert_contains "generator fail-closes on injection-shaped --identity" "$(cat "$GEN")" '^[A-Za-z0-9_-]+$'
assert_contains "generator documents hashed-token provenance honestly" "$(cat "$GEN")" "not empirically verified"
assert_contains "generator records fingerprints via the shared helper" "$(cat "$GEN")" "credential-overlap.sh fingerprint"
assert_contains "generator is declared read-only against the stack" "$(cat "$GEN")" "READ-ONLY"
assert_not_contains "generator never echoes credential values" "$(cat "$GEN")" 'echo ".*password='

echo "== 9. Staged Phase 0/1 operator script retains dual-mode + rollback semantics =="
P01="$STACK_DIR/scripts/uat-redis-acl-phase0-1-orion.sh"
assert_contains "staged script pins the ACL Secret" "$(cat "$P01")" "redis-prod-acl"
assert_contains "staged script denies dangerous class" "$(cat "$P01")" "-@dangerous"
assert_contains "staged script auto-rolls back on auth failure" "$(cat "$P01")" "rollback_redis"

echo
echo "RESULT: PASS=$PASS FAIL=$FAIL"
[ "$FAIL" -eq 0 ]
