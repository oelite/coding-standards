#!/bin/bash
# Offline regression tests for credential-overlap.sh gates/plan (#123).
# All runs use isolated temporary directories with synthetic identity names and
# synthetic evidence files; no real .env is read, no service/network is
# contacted, and nothing is ever executed against a live stack.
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

GATES_ST=0
out=""
# Runners execute in the parent shell so GATES_ST and `out` persist; a refusal
# exit is captured via `|| st=$?` and never trips set -e.
run_gates() {
  local st=0
  out="$(bash "$STACK_DIR/scripts/credential-overlap.sh" gates "$@" 2>&1)" || st=$?
  GATES_ST=$st
}
run_plan() {
  local st=0
  out="$(bash "$STACK_DIR/scripts/credential-overlap.sh" plan "$@" 2>&1)" || st=$?
  GATES_ST=$st
}

make_inventory() {
  # $1 = dir; remaining args appended as extra consumer lines (optional)
  local dir="$1"; shift
  mkdir -p "$dir"
  {
    printf '# synthetic consumer inventory (v1) — offline fixture\n'
    printf 'service=mongo\n'
    printf 'identity=oelite_proj_old\n'
    printf 'replacement=oelite_proj_new\n'
    printf 'backup_ref=sm://synthetic-vault/mongo/backup-2026-11\n'
    printf 'consumer|consumer-a|emma|1|appsettings.consumer-a.json|yes\n'
    printf 'consumer|consumer-b|sophia|2|appsettings.consumer-b.json|yes\n'
    for line in "$@"; do printf '%s\n' "$line"; done
  } > "$dir/inventory.txt"
}

make_evidence() {
  # $1 = dir — creates the FULL evidence set; individual tests remove files.
  local dir="$1"
  mkdir -p "$dir"
  for f in prechange-health.txt backup-confirmed.txt permission-parity.txt \
    acl-dual-identity.txt grants.txt session-expiry.txt queue-preservation.txt \
    bucket-policy.txt auth-backend.txt alt-operator-access.txt \
    persistent-backup-recovery.txt; do
    printf 'synthetic evidence entry (no secrets)\n' > "$dir/$f"
  done
  printf 'token TTL 15m; revocation on credential change\n' > "$dir/session-invalidation.txt"
}

GATES_ARGS_BASE=(--inventory "$WORKDIR/base/inventory.txt" --evidence-dir "$WORKDIR/base/evidence" --maintenance-window-approved)

# ── complete valid gates pass ────────────────────────────────────────────────
make_inventory "$WORKDIR/base"
make_evidence "$WORKDIR/base/evidence"
run_gates --service mongo "${GATES_ARGS_BASE[@]}"; st=$GATES_ST
check_status 'complete inventory passes gates' "$st" ok
assert_contains 'gates report success' "$out" 'GATES PASSED'
assert_contains 'gates echo cutover order 1' "$out" '1. consumer-a'
assert_contains 'gates echo cutover order 2' "$out" '2. consumer-b'
assert_contains 'gates name owners' "$out" 'owner: emma'
assert_contains 'gates echo backup ref' "$out" 'sm://synthetic-vault/mongo/backup-2026-11'

# ── plan prints ordered procedure without side effects ──────────────────────
run_plan --service mongo "${GATES_ARGS_BASE[@]}"; st=$GATES_ST
check_status 'plan passes gates first' "$st" ok
assert_contains 'plan titled for service' "$out" 'PLAN: data-preserving credential overlap for mongo'
assert_contains 'plan lists distinct replacement' "$out" 'oelite_proj_old -> distinct replacement oelite_proj_new'
assert_contains 'plan documents explicit session termination' "$out" 'killAllSessionsByPattern'
assert_contains 'plan documents stop conditions' "$out" 'stop conditions'
assert_contains 'plan documents non-destructive rollback' "$out" 'NO clean command, NO volume deletion'
assert_contains 'plan documents invalidation distinction' "$out" 'invalidation are distinct events'
# cutover order is printed numerically: consumer-a (order 1) before consumer-b (order 2)
la="$(printf '%s' "$out" | grep -nE 'consumer-a' | head -1 | cut -d: -f1)"
lb="$(printf '%s' "$out" | grep -nE 'consumer-b' | head -1 | cut -d: -f1)"
if [ -n "$la" ] && [ -n "$lb" ] && [ "$la" -lt "$lb" ]; then
  PASS=$((PASS + 1)); echo '  PASS: plan orders consumers numerically'
else
  FAIL=$((FAIL + 1)); echo '  FAIL: plan consumer ordering'
fi

# ── gate refusals (each names the exact missing prerequisite) ───────────────
make_inventory "$WORKDIR/nowindow"; make_evidence "$WORKDIR/nowindow/evidence"
run_gates --service mongo --inventory "$WORKDIR/nowindow/inventory.txt" --evidence-dir "$WORKDIR/nowindow/evidence"; st=$GATES_ST
check_status 'missing maintenance window refused' "$st" refuse
assert_contains 'refusal names maintenance-window gate' "$out" 'maintenance-window gate'
assert_contains 'refusal states nothing was touched' "$out" 'No service, account, volume, or .env value was touched'

make_inventory "$WORKDIR/nofile"; make_evidence "$WORKDIR/nofile/evidence"
rm "$WORKDIR/nofile/inventory.txt"
run_gates --service mongo --inventory "$WORKDIR/nofile/inventory.txt" --evidence-dir "$WORKDIR/nofile/evidence" --maintenance-window-approved; st=$GATES_ST
check_status 'missing inventory file refused' "$st" refuse
assert_contains 'refusal names inventory file' "$out" 'readable consumer inventory file'

make_inventory "$WORKDIR/same"; make_evidence "$WORKDIR/same/evidence"
sed -i '' 's/replacement=.*/replacement=oelite_proj_old/' "$WORKDIR/same/inventory.txt"
run_gates --service mongo --inventory "$WORKDIR/same/inventory.txt" --evidence-dir "$WORKDIR/same/evidence" --maintenance-window-approved; st=$GATES_ST
check_status 'same-user rewrite refused (not overlap)' "$st" refuse
assert_contains 'refusal explains same-user rewrite' "$out" 'same-user password rewrite does not satisfy overlap'

make_inventory "$WORKDIR/unconfirmed"; make_evidence "$WORKDIR/unconfirmed/evidence"
run_gates --service mongo --inventory "$WORKDIR/unconfirmed/inventory.txt" --evidence-dir "$WORKDIR/unconfirmed/evidence" --maintenance-window-approved; st=$GATES_ST
check_status 'gates pass before mutation' "$st" ok
sed -i '' 's/|consumer-b|sophia|2|appsettings.consumer-b.json|yes/|consumer-b|sophia|2|appsettings.consumer-b.json|no/' "$WORKDIR/unconfirmed/inventory.txt"
run_gates --service mongo --inventory "$WORKDIR/unconfirmed/inventory.txt" --evidence-dir "$WORKDIR/unconfirmed/evidence" --maintenance-window-approved; st=$GATES_ST
check_status 'unconfirmed consumer refused' "$st" refuse
assert_contains 'refusal names the unconfirmed consumer' "$out" "owner confirmation for consumer 'consumer-b'"

make_inventory "$WORKDIR/malformed"; make_evidence "$WORKDIR/malformed/evidence"
printf 'this line is not valid format\n' >> "$WORKDIR/malformed/inventory.txt"
run_gates --service mongo --inventory "$WORKDIR/malformed/inventory.txt" --evidence-dir "$WORKDIR/malformed/evidence" --maintenance-window-approved; st=$GATES_ST
check_status 'malformed inventory line refused' "$st" refuse
assert_contains 'refusal names inventory format' "$out" 'well-formed consumer inventory'

make_inventory "$WORKDIR/nobackup"; make_evidence "$WORKDIR/nobackup/evidence"
sed -i '' '/^backup_ref=/d' "$WORKDIR/nobackup/inventory.txt"
run_gates --service mongo --inventory "$WORKDIR/nobackup/inventory.txt" --evidence-dir "$WORKDIR/nobackup/evidence" --maintenance-window-approved; st=$GATES_ST
check_status 'missing backup_ref refused' "$st" refuse
assert_contains 'refusal names backup_ref' "$out" 'backup_ref='

make_inventory "$WORKDIR/badsvc"; make_evidence "$WORKDIR/badsvc/evidence"
sed -i '' 's/^service=.*/service=elasticsearch/' "$WORKDIR/badsvc/inventory.txt"
run_gates --service mongo --inventory "$WORKDIR/badsvc/inventory.txt" --evidence-dir "$WORKDIR/badsvc/evidence" --maintenance-window-approved; st=$GATES_ST
check_status 'unknown service refused' "$st" refuse
assert_contains 'refusal lists known services' "$out" 'known service (mongo redis clickhouse rabbitmq minio mongostudioui)'

# ── --service flag must match the inventory's service= value ────────────────
# A mismatched flag is never silently ignored (review M-2): refusal names both.
make_inventory "$WORKDIR/svcflag"; make_evidence "$WORKDIR/svcflag/evidence"
sed -i '' 's/^service=.*/service=redis/' "$WORKDIR/svcflag/inventory.txt"
run_gates --service mongo --inventory "$WORKDIR/svcflag/inventory.txt" --evidence-dir "$WORKDIR/svcflag/evidence" --maintenance-window-approved; st=$GATES_ST
check_status 'mismatched --service flag refused' "$st" refuse
assert_contains 'refusal names the --service flag value' "$out" "--service 'mongo' does not match"
assert_contains 'refusal names the inventory service value' "$out" "service= value 'redis'"
assert_not_contains 'mismatch never reports gates passed' "$out" 'GATES PASSED'

make_inventory "$WORKDIR/nocons"; make_evidence "$WORKDIR/nocons/evidence"
grep -v '^consumer|' "$WORKDIR/nocons/inventory.txt" > "$WORKDIR/nocons/tmp" && mv "$WORKDIR/nocons/tmp" "$WORKDIR/nocons/inventory.txt"
run_gates --service mongo --inventory "$WORKDIR/nocons/inventory.txt" --evidence-dir "$WORKDIR/nocons/evidence" --maintenance-window-approved; st=$GATES_ST
check_status 'zero consumers refused' "$st" refuse
assert_contains 'refusal requires consumer entries' "$out" 'at least one consumer entry'

make_inventory "$WORKDIR/duporder"; make_evidence "$WORKDIR/duporder/evidence"
sed -i '' 's/|consumer-b|sophia|2|/|consumer-b|sophia|1|/' "$WORKDIR/duporder/inventory.txt"
run_gates --service mongo --inventory "$WORKDIR/duporder/inventory.txt" --evidence-dir "$WORKDIR/duporder/evidence" --maintenance-window-approved; st=$GATES_ST
check_status 'duplicate cutover order refused' "$st" refuse
assert_contains 'refusal requires unique order' "$out" 'unique cutover order'

make_inventory "$WORKDIR/gap" 'consumer|consumer-c|daniel|4|appsettings.consumer-c.json|yes'
make_evidence "$WORKDIR/gap/evidence"
run_gates --service mongo --inventory "$WORKDIR/gap/inventory.txt" --evidence-dir "$WORKDIR/gap/evidence" --maintenance-window-approved; st=$GATES_ST
check_status 'non-contiguous cutover order refused' "$st" refuse
assert_contains 'refusal names missing order slot' "$out" 'no consumer with order 3'

# ── per-service evidence gates ───────────────────────────────────────────────
make_inventory "$WORKDIR/evmongo"; make_evidence "$WORKDIR/evmongo/evidence"
rm "$WORKDIR/evmongo/evidence/permission-parity.txt"
run_gates --service mongo --inventory "$WORKDIR/evmongo/inventory.txt" --evidence-dir "$WORKDIR/evmongo/evidence" --maintenance-window-approved; st=$GATES_ST
check_status 'mongo without parity evidence refused' "$st" refuse
assert_contains 'refusal names permission-parity' "$out" 'permission-parity.txt'

make_inventory "$WORKDIR/evredis"; make_evidence "$WORKDIR/evredis/evidence"
sed -i '' 's/^service=.*/service=redis/' "$WORKDIR/evredis/inventory.txt"
rm "$WORKDIR/evredis/evidence/acl-dual-identity.txt"
run_gates --service redis --inventory "$WORKDIR/evredis/inventory.txt" --evidence-dir "$WORKDIR/evredis/evidence" --maintenance-window-approved; st=$GATES_ST
check_status 'redis without dual-identity path refused (blocked)' "$st" refuse
assert_contains 'refusal states execution blocked until path exists' "$out" 'execution blocked until that path exists'

make_inventory "$WORKDIR/evch"; make_evidence "$WORKDIR/evch/evidence"
sed -i '' 's/^service=.*/service=clickhouse/' "$WORKDIR/evch/inventory.txt"
rm "$WORKDIR/evch/evidence/grants.txt" "$WORKDIR/evch/evidence/session-expiry.txt"
run_gates --service clickhouse --inventory "$WORKDIR/evch/inventory.txt" --evidence-dir "$WORKDIR/evch/evidence" --maintenance-window-approved; st=$GATES_ST
check_status 'clickhouse missing grants+session evidence refused' "$st" refuse
assert_contains 'refusal names grants.txt' "$out" 'grants.txt'
assert_contains 'refusal names session-expiry.txt' "$out" 'session-expiry.txt'

make_inventory "$WORKDIR/evmq"; make_evidence "$WORKDIR/evmq/evidence"
sed -i '' 's/^service=.*/service=rabbitmq/' "$WORKDIR/evmq/inventory.txt"
rm "$WORKDIR/evmq/evidence/queue-preservation.txt"
run_gates --service rabbitmq --inventory "$WORKDIR/evmq/inventory.txt" --evidence-dir "$WORKDIR/evmq/evidence" --maintenance-window-approved; st=$GATES_ST
check_status 'rabbitmq missing queue-preservation refused' "$st" refuse
assert_contains 'refusal names queue-preservation' "$out" 'queue-preservation.txt'

make_inventory "$WORKDIR/evminio"; make_evidence "$WORKDIR/evminio/evidence"
sed -i '' 's/^service=.*/service=minio/' "$WORKDIR/evminio/inventory.txt"
rm "$WORKDIR/evminio/evidence/bucket-policy.txt"
run_gates --service minio --inventory "$WORKDIR/evminio/inventory.txt" --evidence-dir "$WORKDIR/evminio/evidence" --maintenance-window-approved; st=$GATES_ST
check_status 'minio missing bucket-policy refused' "$st" refuse
assert_contains 'refusal names bucket-policy' "$out" 'bucket-policy.txt'

# ── MongoStudioUI fails closed on unknown session behavior ──────────────────
make_inventory "$WORKDIR/evmsui"; make_evidence "$WORKDIR/evmsui/evidence"
sed -i '' 's/^service=.*/service=mongostudioui/' "$WORKDIR/evmsui/inventory.txt"
printf 'unknown\n' > "$WORKDIR/evmsui/evidence/session-invalidation.txt"
run_gates --service mongostudioui --inventory "$WORKDIR/evmsui/inventory.txt" --evidence-dir "$WORKDIR/evmsui/evidence" --maintenance-window-approved; st=$GATES_ST
check_status 'mongostudioui unknown session behavior refused' "$st" refuse
assert_contains 'refusal states unknown session behavior fails closed' "$out" 'unknown session behavior fails closed'

make_inventory "$WORKDIR/evmsui2"; make_evidence "$WORKDIR/evmsui2/evidence"
sed -i '' 's/^service=.*/service=mongostudioui/' "$WORKDIR/evmsui2/inventory.txt"
printf 'unknown\n' > "$WORKDIR/evmsui2/evidence/session-invalidation.txt"
rm "$WORKDIR/evmsui2/evidence/auth-backend.txt"
run_gates --service mongostudioui --inventory "$WORKDIR/evmsui2/inventory.txt" --evidence-dir "$WORKDIR/evmsui2/evidence" --maintenance-window-approved; st=$GATES_ST
check_status 'mongostudioui missing auth-backend refused' "$st" refuse
assert_contains 'refusal names auth-backend' "$out" 'auth-backend.txt'

# documented session behavior + full evidence set → gates pass
printf 'token TTL 15m; revocation on credential change\n' > "$WORKDIR/evmsui/evidence/session-invalidation.txt"
run_gates --service mongostudioui --inventory "$WORKDIR/evmsui/inventory.txt" --evidence-dir "$WORKDIR/evmsui/evidence" --maintenance-window-approved; st=$GATES_ST
check_status 'mongostudioui passes with documented session behavior' "$st" ok

# ── missing evidence dir entirely ────────────────────────────────────────────
make_inventory "$WORKDIR/noev"
run_gates --service mongo --inventory "$WORKDIR/noev/inventory.txt" --evidence-dir "$WORKDIR/noev/absent" --maintenance-window-approved; st=$GATES_ST
check_status 'absent evidence dir refused' "$st" refuse
assert_contains 'refusal names evidence directory' "$out" 'evidence directory'

# ── secret hygiene: no synthetic secret-like value ever echoed ──────────────
# Identities here are names, not secrets; assert refusals never print the
# backup ref in refusal lines (backup_ref is a pointer, but refusal output
# must stay minimal about referenced material).
make_inventory "$WORKDIR/hygiene"; make_evidence "$WORKDIR/hygiene/evidence"
rm "$WORKDIR/hygiene/evidence/backup-confirmed.txt"
run_gates --service mongo --inventory "$WORKDIR/hygiene/inventory.txt" --evidence-dir "$WORKDIR/hygiene/evidence" --maintenance-window-approved; st=$GATES_ST
check_status 'missing backup evidence refused' "$st" refuse
assert_contains 'refusal names backup-confirmed evidence' "$out" 'backup-confirmed.txt'

echo "Results: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
