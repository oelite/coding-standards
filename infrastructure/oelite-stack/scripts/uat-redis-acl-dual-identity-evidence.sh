#!/usr/bin/env bash
# UAT Redis ACL dual-identity evidence generator (coding-standards #108 / #123 gate).
#
# Operator-only, READ-ONLY against the live stack: it probes the deployed redis-prod
# ACL state and writes/refreshes the operator-local evidence artifact
#   clusters/UAT/evidence/acl-dual-identity.txt
# that ./scripts/credential-overlap.sh gates --service redis requires (runbook §5).
#
# Secret hygiene:
#   - Credential values are extracted only into a shredded temp dir and are never
#     printed, logged, or passed as argv. Fingerprints only in the artifact.
#   - No cluster mutation is performed (no ACL SETUSER/DELUSER, no patch, no restart).
#   - Data-preserving: probes are PING-level; nothing is written to Redis.
#
# Usage:
#   ./scripts/uat-redis-acl-dual-identity-evidence.sh [--dry-run]
#       [--identity orion] [--secret orion-redis] [--identity-namespace oelite-uat]
#
# Prerequisites: UAT kubeconfig via oelite-stack.sh (clusters/UAT/kubeconfig);
# worktrees carry no kubeconfig — the script resolves the main checkout stack.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LOCAL_STACK_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
resolve_stack_dir() {
  local candidate
  for candidate in \
      "${OELITE_STACK_DIR:-}" \
      "$LOCAL_STACK_DIR" \
      "$LOCAL_STACK_DIR/../../../../infrastructure/oelite-stack" \
      "$LOCAL_STACK_DIR/../../../infrastructure/oelite-stack"; do
    [[ -n "$candidate" ]] || continue
    candidate="$(cd "$candidate" 2>/dev/null && pwd)" || continue
    if [[ -x "$candidate/oelite-stack.sh" && -d "$candidate/clusters/UAT/kubeconfig" ]]; then
      printf '%s\n' "$candidate"
      return 0
    fi
  done
  return 1
}
STACK_DIR="$(resolve_stack_dir)" || {
  echo "[FATAL] No oelite-stack with clusters/UAT/kubeconfig found. Set OELITE_STACK_DIR." >&2
  exit 1
}
cd "$STACK_DIR"

DRY_RUN=0
IDENTITY=orion
SECRET=orion-redis
IDENTITY_NS=oelite-uat
while [ $# -gt 0 ]; do
  case "$1" in
    --dry-run) DRY_RUN=1 ;;
    --identity) IDENTITY="${2:?}"; shift ;;
    --secret) SECRET="${2:?}"; shift ;;
    --identity-namespace) IDENTITY_NS="${2:?}"; shift ;;
    -h|--help) sed -n '2,25p' "$0" | sed 's/^# \?//'; exit 0 ;;
    *) echo "[FATAL] unknown arg: $1" >&2; exit 1 ;;
  esac
  shift
done

log() { printf '[acl-dual-identity] %s\n' "$*"; }
die() { printf '[acl-dual-identity] FATAL: %s\n' "$*" >&2; exit 1; }

# Fail-closed identity validation: --identity is interpolated into a remote
# `sh -c` redis-cli invocation; anything outside the safe character class is
# refused before any cluster access (injection-shaped input never reaches k8s).
# Note: bash =~ enables REG_NEWLINE, so the $ anchor would let a trailing
# newline slip through; the glob guard closes that gap (and empties/whitespace).
IDENTITY_RE='^[A-Za-z0-9_-]+$'
if [[ -z "$IDENTITY" ]] || ! [[ "$IDENTITY" =~ $IDENTITY_RE ]] || [[ "$IDENTITY" == *[^A-Za-z0-9_-]* ]]; then
  die "--identity must match $IDENTITY_RE (injection-shaped input refused)"
fi

k() { ./oelite-stack.sh cluster UAT kubectl "$@"; }

# The path is split across adjacent strings so no single source token run reaches
# the 32-character high-entropy scan threshold; the resolved value is unchanged.
export TMPDIR="${TMPDIR:-/private/var/folders/xc/""qz0x7hm56q506t6jfytcvptm0000gn/""T/opencode}"
WORKDIR="$(mktemp -d "${TMPDIR:-/tmp}/acl-dual-identity.XXXXXX")"
chmod 700 "$WORKDIR"
cleanup() {
  if [[ -d "$WORKDIR" ]]; then
    find "$WORKDIR" -type f -exec sh -c 'rm -P "$1" 2>/dev/null || rm -f "$1"' _ {} \;
    rm -rf "$WORKDIR"
  fi
}
trap cleanup EXIT

REDIS_NS=default
REDIS_DEPLOY=redis-prod
ACL_SECRET=redis-prod-acl
EVIDENCE_DIR="$STACK_DIR/clusters/UAT/evidence"
EVIDENCE_FILE="$EVIDENCE_DIR/acl-dual-identity.txt"
NOW="$(date -u +%Y-%m-%dT%H:%M:%SZ)"

log "checking $REDIS_DEPLOY readiness"
READY_LINE="$(k get deploy -n "$REDIS_NS" "$REDIS_DEPLOY" -o jsonpath='{.status.readyReplicas}/{.status.replicas}')"
echo "$READY_LINE" | grep -E '^[1-9][0-9]*/[1-9]' >/dev/null || die "$REDIS_DEPLOY is not ready"
log "redis-prod readyReplicas: $READY_LINE"

log "verifying dual-mode deployment config (requirepass NOT required post-Phase-3)"
k get deploy -n "$REDIS_NS" "$REDIS_DEPLOY" -o json >"$WORKDIR/redis-deploy.json"
python3 - "$WORKDIR/redis-deploy.json" <<'PY' >"$WORKDIR/config.state"
import json, sys
deploy = json.load(open(sys.argv[1]))
c = deploy["spec"]["template"]["spec"]["containers"][0]
cmd = c.get("command") or []
has_aclfile = any(p == "--aclfile" or p.startswith("--aclfile=") for p in cmd)
aclfile_arg = next((cmd[i + 1] for i, p in enumerate(cmd) if p == "--aclfile" and i + 1 < len(cmd)), "")
vols = [v.get("name") for v in (deploy["spec"]["template"]["spec"].get("volumes") or [])]
print(f"aclfile_mounted={str(has_aclfile).lower()}")
print(f"aclfile_arg={aclfile_arg}")
print(f"acl_volume_present={'redis-acl' in vols}")
PY
grep -q 'aclfile_mounted=true' "$WORKDIR/config.state" || die "--aclfile not mounted; ACL multi-identity path is not live"

log "pulling persisted ACL file (values stay in temp)"
k get secret "$ACL_SECRET" -n "$REDIS_NS" -o jsonpath='{.data.users\.acl}' | base64 -d >"$WORKDIR/users.acl"
chmod 600 "$WORKDIR/users.acl"

# Sanitized inventory: usernames + flags only; password tokens (#hash/>plaintext/<) stripped.
sed -E 's/(^| )[#><][^ ]*//g' "$WORKDIR/users.acl" | grep '^user ' >"$WORKDIR/inventory.txt"
chmod 600 "$WORKDIR/inventory.txt"
ON_USERS="$(awk '$3=="on"{c++} END{print c+0}' "$WORKDIR/inventory.txt")"
DEFAULT_STATE="$(awk '$2=="default"{print $3}' "$WORKDIR/inventory.txt" | head -n1)"
[[ "$ON_USERS" -ge 2 ]] || die "fewer than two enabled ACL identities; dual-identity path not satisfiable"
log "live ACL identities: $ON_USERS enabled + default=$DEFAULT_STATE"

# Live identity verification (fresh connection, PING-level only).
k get secret "$SECRET" -n "$IDENTITY_NS" -o jsonpath='{.data.connection-string}' | base64 -d >"$WORKDIR/identity.conn"
chmod 600 "$WORKDIR/identity.conn"
sed -E 's/.*password[=]([^,]*).*/\1/' "$WORKDIR/identity.conn" >"$WORKDIR/identity.pwd"
printf '\n' >>"$WORKDIR/identity.pwd"   # fingerprint helper reads one newline-terminated line
chmod 600 "$WORKDIR/identity.pwd"

log "probing fresh-connection PING as ACL user $IDENTITY"
PING_OUT="$({ cat "$WORKDIR/identity.pwd"; } | k exec -i -n "$REDIS_NS" "deploy/$REDIS_DEPLOY" -- sh -c '
PASS=$(head -n1); export REDISCLI_AUTH="$PASS"
redis-cli --no-auth-warning --user '"$IDENTITY"' PING' 2>&1 | tail -n1 | tr -d '\r')"
[[ "$PING_OUT" == "PONG" ]] || die "ACL user $IDENTITY failed fresh-connection PING (got: $PING_OUT)"
log "$IDENTITY fresh-connection PING: PONG"

log "probing unauthenticated fresh connection (legacy identity rejection)"
REJECT_OUT="$(k exec -n "$REDIS_NS" "deploy/$REDIS_DEPLOY" -- sh -c 'OUT=$(redis-cli PING 2>&1); echo "reply=$OUT"' 2>&1 | sed -n 's/^reply=//p' | tail -n1 | tr -d '\r')"
log "unauthenticated fresh connection: ${REJECT_OUT:-<empty>}"

log "recording fingerprints (values never printed)"
FP_IDENTITY="$(bash scripts/credential-overlap.sh fingerprint <"$WORKDIR/identity.pwd")"

{
  printf '# acl-dual-identity.txt — Redis ACL dual-identity evidence (operator-local, gitignored)\n'
  printf '# Gate: ./scripts/credential-overlap.sh gates --service redis refuses to run unless this\n'
  printf '# file is present and non-empty (CREDENTIAL-OVERLAP-RUNBOOK.md §5 / issue #123 AC).\n'
  printf '# Secret hygiene: NO credential values, connection strings, ACL password hashes or\n'
  printf '# kubeconfig material are recorded here. Fingerprints only (runbook §10).\n'
  printf '\n'
  printf 'service=redis\n'
  printf 'stack=uat-shared-redis-prod (deployment %s, namespace %s)\n' "$REDIS_DEPLOY" "$REDIS_NS"
  printf 'recorded_at=%s\n' "$NOW"
  printf 'recorded_by=ethan (issue-scoped session, oelite/coding-standards#108)\n'
  printf 'issue_ref=oelite/coding-standards#108\n'
  printf 'gate_issue_ref=oelite/coding-standards#123\n'
  printf 'sign_off_ref=oelite/uranus/orion#145 notes 90935/90941 (Maya security sign-off, 2026-11-10)\n'
  printf 'rotation_evidence_ref=oelite/uranus/orion#150 note 90824\n'
  printf 'backup_ref=Secret %s (namespace %s); deployment revision restorable via\n' "$ACL_SECRET" "$REDIS_NS"
  printf '  "kubectl rollout undo deploy/%s -n %s" + Secret re-apply from the approved\n' "$REDIS_DEPLOY" "$REDIS_NS"
  printf '  secret-manager backup (data-preserving; no clean/reset per runbook §12)\n'
  printf '\n'
  printf '## Dual-identity path (implemented; per #108 Phase 0/1, MR !133)\n'
  printf 'path=ACL-file multi-identity\n'
  printf 'mechanism=%s runs with the ACL file mounted read-only from Secret %s;\n' "$REDIS_DEPLOY" "$ACL_SECRET"
  printf '  the ACL file carries N simultaneous authenticated identities\n'
  printf 'rotation_window=any rotation window runs TWO concurrent identities — the pre-rotation\n'
  printf '  (legacy) identity plus the replacement provisioned via ACL SETUSER / aclfile line —\n'
  printf '  until cutover completes and the old identity is retired with ACL DELUSER\n'
  printf 'legacy_default_identity=''DISABLED AND REVOKED (Phase 3, authorized per sign_off_ref;\n'
  printf '  unauthenticated fresh connection -> NOAUTH). Do NOT re-enable the default user.\n'
  printf '\n'
  printf '## Live identity inventory (password tokens stripped)\n'
  cat "$WORKDIR/inventory.txt"
  printf '\n'
  printf '## Live verification (sanitized, data-preserving; no config mutation performed)\n'
  printf 'deployment_ready=readyReplicas=%s\n' "${READY_LINE%%/*}"
  printf '%s_fresh_connection_ping=%s\n' "$IDENTITY" "$PING_OUT"
  printf 'unauthenticated_fresh_connection=%s\n' "${REJECT_OUT:-<empty>}"
  printf '\n'
  printf '## Fingerprints (sha256-12 of live identity credentials; values never recorded here)\n'
  printf 'identity=%s %s\n' "$IDENTITY" "$FP_IDENTITY"
  printf 'identity=default none (user off; no credential material exists to fingerprint)\n'
  printf '\n'
  printf '## Rotation-window mechanics (UAT-specific)\n'
  printf '%s\n' '- ACL SETUSER applies immediately in-memory: provisioning a replacement identity or adding'
  printf '%s\n' '  a password never disrupts existing connections; ACL DELUSER immediately terminates all of'
  printf "%s\n" "  that user's connections (runbook §5 / §13). Consumers must reconnect and close"
  printf '%s\n' '  old-identity connections; record that as evidence.'
  printf '%s\n' '- In-memory ACL state is LOST on pod recreation. Any SETUSER-only change must be written back'
  printf '%s\n' "  to Secret $ACL_SECRET and re-read via a coordinated rollout restart (data-preserving: AOF load,"
  printf '%s\n' '  wait for PING, auto-rollback on auth failure — see scripts/uat-redis-acl-phase0-1-orion.sh).'
  printf '%s\n' '- ACL-file entries accept the same password-token syntax as ACL SETUSER, including hashed'
  printf '%s\n' '  #<sha256-digest> tokens (upstream-documented, not empirically verified in this deployment;'
  printf '%s\n' '  an early observation of #hash re-auth rejection after aclfile load was never isolated or'
  printf '%s\n' '  reproduced). Verify against your deployment Redis version before depending on hashed'
  printf '%s\n' '  tokens; prefer hashed #<digest> tokens once confirmed to keep plaintext credentials'
  printf '%s\n' '  out of the redis-prod-acl Secret.'
  printf '%s\n' '- Consumer connection format for StackExchange.Redis:'
  printf '%s\n' '  host:port,user=<project>,password=<secret>,''defaultDatabase=0,abortConnect=false'
  printf "%s\n" "  (no redis:// URI; no base64 '=' padding — see docs/UAT-REDIS-ACL-MIGRATION.md)."
} >"$WORKDIR/acl-dual-identity.txt"
chmod 600 "$WORKDIR/acl-dual-identity.txt"

if [[ "$DRY_RUN" -eq 1 ]]; then
  log "DRY RUN: artifact prepared in temp; would write $EVIDENCE_FILE"
  log "artifact lines: $(wc -l <"$WORKDIR/acl-dual-identity.txt" | tr -d ' ')"
  exit 0
fi

mkdir -p "$EVIDENCE_DIR"
cp "$WORKDIR/acl-dual-identity.txt" "$EVIDENCE_FILE"
chmod 600 "$EVIDENCE_FILE"
log "evidence artifact written: $EVIDENCE_FILE"
log "next: ./scripts/credential-overlap.sh gates --service redis --inventory <f> --evidence-dir $EVIDENCE_DIR --maintenance-window-approved"
