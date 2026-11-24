#!/bin/bash
# OElite Shared Local Infrastructure — per-service credential overlap gate/plan helper
#
# Issue: oelite/coding-standards#123 (TASK-ROTATE-001). Derived from Nexus #140
# notes 80000/80056/80061 and Nexus #119 coordination.
#
# This helper NEVER mutates a service, account, volume, .env value, or
# environment. It performs three narrow, offline jobs:
#
#   gates        Validate that every prerequisite for a data-preserving
#                credential overlap is present, and refuse (exit 1) naming the
#                exact missing prerequisites when they are not. Fail-closed.
#   plan         Run the gates, then print the ordered procedure summary for
#                the service: consumer cutover order, stop conditions, rollback
#                summary, and fresh-connection vs existing-connection
#                invalidation note. Prints only; changes nothing.
#   fingerprint  Read ONE credential value from stdin and record only a
#                timestamped SHA-256 fingerprint (first 12 hex chars). The
#                value itself is never echoed. Empty or multi-line input is
#                refused. This defines the redacted evidence format. Note:
#                a value piped WITHOUT a trailing newline is also refused —
#                `read` hits EOF before the line delimiter and returns
#                nonzero, so the value is discarded. Fail-closed by design:
#                always pipe the value with a trailing newline
#                (e.g. printf '%s\n' "$value").
#
# Follows the generate-secrets.sh (#136/#137) guard pattern: every refusal
# happens BEFORE any action that could have side effects, and refusal output
# explains the missing prerequisite and the recovery path.
#
# Usage:
#   ./scripts/credential-overlap.sh gates --service <svc> --inventory <file> \
#       --evidence-dir <dir> [--maintenance-window-approved]
#   ./scripts/credential-overlap.sh plan --service <svc> --inventory <file> \
#       [--evidence-dir <dir>] [--maintenance-window-approved]
#   ./scripts/credential-overlap.sh fingerprint          # value on stdin
#   ./scripts/credential-overlap.sh --help
#
# Services: mongo | redis | clickhouse | rabbitmq | minio | mongostudioui
# A --service flag that contradicts the inventory's service= value is refused
# (naming both values) — it is never silently ignored.
# Inventory format (v1) and evidence files are documented in
# docs/CREDENTIAL-OVERLAP-RUNBOOK.md. Tests: scripts/tests/test-credential-overlap.sh
# and scripts/tests/test-credential-fingerprint.sh (offline; synthetic values only).

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
STACK_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
RUNBOOK="$STACK_DIR/docs/CREDENTIAL-OVERLAP-RUNBOOK.md"

SERVICES="mongo redis clickhouse rabbitmq minio mongostudioui"
SERVICES_REGEX="^(mongo|redis|clickhouse|rabbitmq|minio|mongostudioui)$"

usage() {
  sed -n '3,/^# Services:/p' "$0" | sed 's/^# \{0,1\}//' | grep -v '^Services:' | head -45
  echo "Services: $SERVICES"
  echo "Runbook:  $RUNBOOK"
}

die() { echo "REFUSED: $*" >&2; exit 1; }

CMD="${1:-}"; [ -n "$CMD" ] || { usage >&2; die "no command given"; }
shift || true

SERVICE="" INVENTORY="" EVIDENCE_DIR="" WINDOW=0
while [ $# -gt 0 ]; do
  case "$1" in
    --service) SERVICE="${2:-}"; shift 2 ;;
    --inventory) INVENTORY="${2:-}"; shift 2 ;;
    --evidence-dir) EVIDENCE_DIR="${2:-}"; shift 2 ;;
    --maintenance-window-approved) WINDOW=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) die "unknown argument: $1" ;;
  esac
done

# ─── fingerprint ───────────────────────────────────────────────────────────
# Redacted evidence format (issue #123 AC): fingerprints only, timestamped.
# The credential value is never stored, echoed, or logged.
if [ "$CMD" = "fingerprint" ]; then
  # Read without buffering beyond the first line, so extra input lines are
  # detectable (a pipeline into head could swallow them silently).
  if ! IFS= read -r VALUE; then
    die "fingerprint requires a nonempty value on stdin"
  fi
  # Any further input means the operator piped more than one value; refuse
  # rather than guess which line is the credential.
  if IFS= read -r REJECT_LINE; then
    die "fingerprint accepts exactly one value on stdin; received multiple lines"
  fi
  [ -n "$VALUE" ] || die "fingerprint requires a nonempty value on stdin"
  FP="$(printf '%s' "$VALUE" | shasum -a 256 | cut -c1-12)"
  TS="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  echo "fingerprint=sha256:$FP recorded_at=$TS"
  exit 0
fi

case "$CMD" in
  gates|plan) ;;
  *) usage >&2; die "unknown command: $CMD" ;;
esac

# ─── inventory parsing (format v1) ─────────────────────────────────────────
# key=value headers: service, identity, replacement, backup_ref
# consumer lines:    consumer|name|owner|cutover_order|config_location|confirmed(yes|no)
# Full specification: docs/CREDENTIAL-OVERLAP-RUNBOOK.md § Consumer inventory.
parse_inventory() {
  if [ -z "$INVENTORY" ] || [ ! -f "$INVENTORY" ]; then
    MISSING+=("readable consumer inventory file at '${INVENTORY:-<none>}'")
    return
  fi
  IN_SERVICE="" IN_IDENTITY="" IN_REPLACEMENT="" IN_BACKUP=""
  CONSUMERS_FILE="$(mktemp)"
  malformed=0
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in
      ''|\#*) continue ;;
      consumer\|*)
        IFS='|' read -r _tag c_name c_owner c_order c_loc c_confirmed <<EOF
$line
EOF
        if [ -z "${c_name:-}" ] || [ -z "${c_owner:-}" ] || [ -z "${c_loc:-}" ] \
          || [ -z "${c_confirmed:-}" ] || [ -z "${c_order:-}" ] \
          || ! printf '%s' "$c_order" | grep -Eq '^[1-9][0-9]*$'; then
          malformed=1
          continue
        fi
        printf '%s\n' "$line" >> "$CONSUMERS_FILE"
        ;;
      service=*|identity=*|replacement=*|backup_ref=*)
        key="${line%%=*}"; val="${line#*=}"
        [ -n "$val" ] || { malformed=1; continue; }
        case "$key" in
          service) IN_SERVICE="$val" ;;
          identity) IN_IDENTITY="$val" ;;
          replacement) IN_REPLACEMENT="$val" ;;
          backup_ref) IN_BACKUP="$val" ;;
        esac
        ;;
      *)
        malformed=1
        ;;
    esac
  done < "$INVENTORY"

  [ "$malformed" -eq 0 ] || MISSING+=("well-formed consumer inventory (format v1 — see docs/CREDENTIAL-OVERLAP-RUNBOOK.md)")
  [ -n "$IN_SERVICE" ] || MISSING+=("inventory header: service=")
  [ -n "$IN_IDENTITY" ] || MISSING+=("inventory header: identity=")
  [ -n "$IN_REPLACEMENT" ] || MISSING+=("inventory header: replacement=")
  [ -n "$IN_BACKUP" ] || MISSING+=("inventory header: backup_ref= (approved secret-manager backup reference)")

  if [ -n "$IN_SERVICE" ] && ! printf '%s' "$IN_SERVICE" | grep -Eq "$SERVICES_REGEX"; then
    MISSING+=("known service ($SERVICES); got '$IN_SERVICE'")
  fi

  # A --service flag that contradicts the inventory's service= header would
  # silently run the wrong service's gate set and procedure summary; refuse
  # naming both values rather than guessing which one is correct. Fail-closed.
  if [ -n "$SERVICE" ] && [ -n "$IN_SERVICE" ] && [ "$SERVICE" != "$IN_SERVICE" ]; then
    MISSING+=("--service '$SERVICE' does not match the inventory's service= value '$IN_SERVICE' (rerun with --service matching the inventory)")
  fi

  # A deterministic same-user password rewrite is NOT overlap (#123 AC):
  # overlap requires a distinct replacement identity.
  if [ -n "$IN_IDENTITY" ] && [ "$IN_IDENTITY" = "$IN_REPLACEMENT" ]; then
    MISSING+=("distinct replacement identity (identity and replacement must differ; same-user password rewrite does not satisfy overlap)")
  fi

  N_CONSUMERS="$(grep -c '^consumer|' "$CONSUMERS_FILE" 2>/dev/null || true)"
  [ "${N_CONSUMERS:-0}" -ge 1 ] || MISSING+=("at least one consumer entry in the inventory")

  # Every consumer needs owner confirmation, and each cutover order slot must
  # be unique so consumer sequencing is deterministic.
  while IFS= read -r line; do
    IFS='|' read -r _tag c_name c_owner c_order c_loc c_confirmed <<EOF
$line
EOF
    [ "$c_confirmed" = "yes" ] || MISSING+=("owner confirmation for consumer '$c_name' (confirmed field is '$c_confirmed', must be 'yes')")
    dupcount="$(grep -cF "|$c_order|" "$CONSUMERS_FILE")"
    [ "$dupcount" -eq 1 ] || MISSING+=("unique cutover order '$c_order' (consumer '$c_name' shares it with another entry)")
  done < "$CONSUMERS_FILE"
  ORDERS_FILE="$(mktemp)"
  grep '^consumer|' "$CONSUMERS_FILE" | awk -F'|' '{print $4}' | sort -n | uniq > "$ORDERS_FILE" || true
  LAST_ORDER="$(tail -1 "$ORDERS_FILE")"
  EXPECTED=1
  while [ "$EXPECTED" -le "${LAST_ORDER:-0}" ]; do
    grep -qx "$EXPECTED" "$ORDERS_FILE" || MISSING+=("contiguous cutover order: no consumer with order $EXPECTED")
    EXPECTED=$((EXPECTED + 1))
  done
  rm -f "$ORDERS_FILE"
}

# ─── evidence prerequisites per service ────────────────────────────────────
# Common evidence for every service; service-specific files on top. Only the
# NAMES and presence are checked — evidence files must never contain secrets.
check_evidence() {
  [ -n "$EVIDENCE_DIR" ] || MISSING+=("--evidence-dir with owner evidence")
  [ -d "$EVIDENCE_DIR" ] || { MISSING+=("evidence directory '$EVIDENCE_DIR' exists"); return; }
  need() {
    if [ ! -s "$EVIDENCE_DIR/$1" ]; then
      MISSING+=("evidence file: $1")
    fi
  }
  need prechange-health.txt          # timestamped baseline health evidence
  need backup-confirmed.txt          # approved secret-manager backup/restore evidence
  case "${IN_SERVICE:-}" in
    mongo)        need permission-parity.txt ;;
    redis)
      # Redis dual-identity path: absent evidence blocks execution (#123 AC).
      if [ ! -s "$EVIDENCE_DIR/acl-dual-identity.txt" ]; then
        MISSING+=("evidence file: acl-dual-identity.txt (Redis ACL dual-identity path not evidenced; execution blocked until that path exists)")
      fi
      ;;
    clickhouse)   need grants.txt; need session-expiry.txt ;;
    rabbitmq)     need queue-preservation.txt ;;
    minio)        need bucket-policy.txt ;;
    mongostudioui)
      need auth-backend.txt
      need alt-operator-access.txt
      need persistent-backup-recovery.txt
      if [ -s "$EVIDENCE_DIR/session-invalidation.txt" ]; then
        FIRST="$(grep -v '^\s*#' "$EVIDENCE_DIR/session-invalidation.txt" | grep -v '^\s*$' | head -n 1 || true)"
        LOWER="$(printf '%s' "${FIRST:-}" | tr '[:upper:]' '[:lower:]')"
        if [ -z "$FIRST" ] || [ "$LOWER" = "unknown" ]; then
          MISSING+=("documented MongoStudioUI session/token invalidation behavior (unknown session behavior fails closed)")
        fi
      fi
      ;;
  esac
}

MISSING=()
parse_inventory
check_evidence

if [ "$WINDOW" -ne 1 ]; then
  MISSING+=("maintenance-window gate: rerun with --maintenance-window-approved (owner-approved window is required before any execution)")
fi

if [ "${#MISSING[@]}" -gt 0 ]; then
  rm -f "${CONSUMERS_FILE:-/nonexistent}"
  echo "REFUSED: ${#MISSING[@]} missing prerequisite(s) for $CMD of service '${IN_SERVICE:-?}'. No service, account, volume, or .env value was touched." >&2
  for m in "${MISSING[@]}"; do
    echo "  MISSING: $m" >&2
  done
  echo "  Resolve each item above per docs/CREDENTIAL-OVERLAP-RUNBOOK.md, then rerun." >&2
  exit 1
fi

if [ "$CMD" = "gates" ]; then
  echo "GATES PASSED: all prerequisites for $IN_SERVICE credential overlap are present."
  echo "  identity:    $IN_IDENTITY (retired after evidence)"
  echo "  replacement: $IN_REPLACEMENT (distinct identity)"
  echo "  backup_ref:  $IN_BACKUP"
  echo "  consumer cutover order:"
  grep '^consumer|' "$CONSUMERS_FILE" | sort -t'|' -k4 -n | while IFS='|' read -r _tag c_name c_owner c_order c_loc _c; do
    echo "    $c_order. $c_name (owner: $c_owner, location: $c_loc)"
  done
  rm -f "$CONSUMERS_FILE"
  exit 0
fi

# ─── plan: ordered procedure summary (prints only; mutates nothing) ────────
echo "PLAN: data-preserving credential overlap for $IN_SERVICE"
echo "  runbook: $RUNBOOK"
echo "  identity $IN_IDENTITY -> distinct replacement $IN_REPLACEMENT"
echo "  approved backup: $IN_BACKUP"
echo ""
echo "  consumer cutover order:"
grep '^consumer|' "$CONSUMERS_FILE" | sort -t'|' -k4 -n | while IFS='|' read -r _tag c_name c_owner c_order c_loc _c; do
  echo "    $c_order. $c_name (owner: $c_owner, location: $c_loc)"
done
echo ""
case "$IN_SERVICE" in
  mongo)
    cat <<'STEPS'
  procedure (summary — full steps in runbook §4):
    1. Provision a DISTINCT replacement identity with permission parity
       reviewed against the retired identity (evidence: permission-parity.txt).
    2. Cut consumers over in the recorded order; verify each with a NEW
       connection before proceeding.
    3. Session termination is EXPLICIT where immediate invalidation is
       required: a SCRAM password change does not invalidate already
       authenticated connections (existing-connection invalidation = manual
       killAllSessionsByPattern/killOp on the old identity's operations).
    4. Record timestamped redacted health evidence (fingerprints only).
    5. Reject-verify: a fresh connection with the retired identity must be
       refused before it is deleted.
    6. Retire the old identity ONLY after all evidence is recorded.
STEPS
    ;;
  redis)
    cat <<'STEPS'
  procedure (summary — full steps in runbook §5):
    1. Dual-identity path only (evidence: acl-dual-identity.txt); a requirepass
       rewrite is NOT overlap. Provision a second ACL user with the
       documented policy; keep the legacy identity until every consumer has
       cut over.
    2. Cut consumers over in the recorded order; each must reconnect and close
       its old-identity connections.
    3. Invalidation semantics: ACL DELUSER kills that user's existing
       connections immediately; a password change on the SAME user does not.
       The reconnect/close requirement is recorded as evidence.
    4. Reject-verify on a fresh connection, then retire the legacy identity.
STEPS
    ;;
  clickhouse)
    cat <<'STEPS'
  procedure (summary — full steps in runbook §6):
    1. Create a scoped application user with explicit grants (evidence:
       grants.txt); record session termination or expiry behavior
       (session-expiry.txt).
    2. Cut consumers over in the recorded order; verify SELECT 1 and the
       permitted operations for each.
    3. Invalidation semantics: existing sessions continue until terminated or
       expired; fresh connections with the retired identity are rejected.
       Terminate sessions explicitly where immediate invalidation is required.
    4. Reject-verify on a fresh connection, then drop the retired user.
STEPS
    ;;
  rabbitmq)
    cat <<'STEPS'
  procedure (summary — full steps in runbook §7):
    1. Create a DISTINCT project user + vhost permission set (repair of the
       canonical same user is NOT rotation).
    2. Transition publishers first, then consumers, in the recorded order.
    3. Force-close or retire old-user connections
       (rabbitmqctl close_user_connections or management API).
    4. Verify queue flow and preserve queued messages during rollback
       (evidence: queue-preservation.txt).
    5. Reject-verify on a fresh connection, then delete the old user.
STEPS
    ;;
  minio)
    cat <<'STEPS'
  procedure (summary — full steps in runbook §8):
    1. Create a DISTINCT scoped service account/access key; verify bucket
       policy and permitted object operations (evidence: bucket-policy.txt).
       The root account is NEVER used as an application credential.
    2. Cut consumers over in the recorded order.
    3. Revoke the old key ONLY after new-auth evidence is recorded; MinIO
       rejects the revoked key on the next request (no lingering auth
       sessions beyond the key itself).
    4. Reject-verify, then record health evidence.
STEPS
    ;;
  mongostudioui)
    cat <<'STEPS'
  procedure (summary — full steps in runbook §9):
    1. Execution is BLOCKED unless the owner has recorded (evidence dir):
       auth backend, alternate operator access, persistent-data
       backup/recovery evidence, and session/token invalidation behavior.
       Unknown session behavior fails closed (this gates the plan above).
    2. Only after new-auth success AND old-auth rejection evidence is the old
       operator credential retired. A session claim without owner evidence is
       never made.
STEPS
    ;;
esac
echo ""
cat <<'GLOBAL'
  stop conditions (abort to rollback, record evidence):
    - baseline (prechange-health.txt) or post-change health failure
    - any consumer failing validation at its cutover step
    - queued-message loss indicators (rabbitmq) or object-op failure (minio)
    - any evidence gap discovered mid-procedure

  rollback (non-destructive only; NO clean command, NO volume deletion):
    - restore ONLY the affected service identity/configuration from the
      approved secret-manager backup (backup_ref above), or
    - recreate the identity through the documented non-destructive path
      (createUser / ACL SETUSER / CREATE USER / management-API PUT /
      service-account create), then record timestamped health evidence.

  invalidation note: for this service, fresh-connection rejection and
  existing-connection invalidation are distinct events; the per-service
  procedure above states which requires explicit termination. Full matrix:
  runbook §13 (§3 is the consumer inventory).
GLOBAL
rm -f "$CONSUMERS_FILE"
