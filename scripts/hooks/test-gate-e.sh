#!/usr/bin/env bash
# =============================================================================
# test-gate-e.sh — offline dry-run regression test for oelite-guard.sh Gate E
# (coding-standards issue orion#457 AC2)
#
# Feeds synthetic PreToolUse payloads into oelite-guard.sh and asserts the
# allow/block decision per shape. NO docker commands are executed — this is a
# pure decision-table test of the guard script.
#
# Usage: bash scripts/hooks/test-gate-e.sh
# Exit codes: 0 = all expectations met; 1 = at least one mismatch.
# =============================================================================
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
GUARD="$ROOT/scripts/hooks/oelite-guard.sh"

if [[ ! -f "$GUARD" ]]; then
  echo "FAIL: guard not found at $GUARD" >&2
  exit 1
fi
command -v jq >/dev/null 2>&1 || { echo "FAIL: jq required" >&2; exit 1; }

# Deterministic ROOT resolution for the guard (worktree copies derive from
# script path otherwise). Point it at the worktree/repo root.
export CLAUDE_PROJECT_DIR="$ROOT"

TMPDIR_G="$(mktemp -d "${TMPDIR:-/tmp}/gate-e-test.XXXXXX")"
trap 'rm -rf "$TMPDIR_G"' EXIT

# Per-repo compose fixture declaring a shared service (the !431 violation shape).
cat > "$TMPDIR_G/docker-compose.yml" <<'EOF'
services:
  minio-probe:
    image: minio/minio:latest
    ports: ["19000:9000"]
EOF

pass=0; fail=0

# expect <label> <want: block|allow> <payload-json>
expect() {
  local label="$1" want="$2" payload="$3" out rc
  out="$(printf '%s' "$payload" | bash "$GUARD" 2>&1)"; rc=$?
  local got
  if (( rc == 2 )); then got="block"; elif (( rc == 0 )); then got="allow"; else got="exit$rc"; fi
  if [[ "$got" == "$want" ]]; then
    echo "  [OK]   $label -> $got"
    pass=$((pass+1))
  else
    echo "  [FAIL] $label -> $got (want $want, rc=$rc)"
    printf '%s\n' "$out" | sed 's/^/         /'
    fail=$((fail+1))
  fi
}

bash_payload() { printf '{"tool_name":"Bash","tool_input":{"command":%s}}' \
  "$(python3 -c 'import json,sys; print(json.dumps(sys.argv[1]))' "$1")"; }

echo "test-gate-e: dry-run against $(basename "$GUARD")"

# ── Block shapes (the #457 incident and look-alikes) ─────────────────────────
expect "docker run bare shared image (mongo)" block \
  "$(bash_payload 'docker run -d --name oelite-gate-e-probe mongo:8.2.3 echo hi')"

expect "docker run registry-qualified shared image (clickhouse)" block \
  "$(bash_payload 'docker run --rm clickhouse/clickhouse-server:26.5')"

expect "docker run shared image with flags before run (minio)" block \
  "$(bash_payload 'docker -H unix:///var/run/docker.sock run -d minio/minio:latest')"

# Absolute-path invocations (review !319 maya 167022): the run-verb regex must
# keep `/` in its leading class, or a path-qualified docker is never matched.
expect "absolute-path docker /usr/bin (minio)" block \
  "$(bash_payload '/usr/bin/docker run -d minio/minio:latest')"

expect "absolute-path docker /usr/local/bin (minio)" block \
  "$(bash_payload '/usr/local/bin/docker run -d minio/minio:latest')"

expect "absolute-path docker /opt (mongo)" block \
  "$(bash_payload '/opt/docker run mongo:8.2.3')"

expect "docker run kafka image" block \
  "$(bash_payload 'docker run confluentinc/cp-kafka:8.3.0')"

expect "docker run mailpit image" block \
  "$(bash_payload 'docker run axllent/mailpit:v1.30.2')"

expect "docker compose -f with shared-service compose file" block \
  "$(bash_payload "cd $TMPDIR_G && docker compose -f docker-compose.yml up -d")"

expect "docker compose default file discovered in CWD" block \
  "$(bash_payload "cd $TMPDIR_G && docker compose up -d")"

expect "docker-compose (hyphenated) binary form" block \
  "$(bash_payload "cd $TMPDIR_G && docker-compose up -d")"

# Issue #303: OELITE_HUMAN=1 must NOT bypass Gate E.
expect "OELITE_HUMAN=1 does not bypass Gate E" block \
  "$(OELITE_HUMAN=1 bash_payload 'docker run -d minio/minio:latest')"

# ── Allow shapes (must NOT over-block) ───────────────────────────────────────
expect "docker ps -a (read-only)" allow \
  "$(bash_payload 'docker ps -a')"

expect "docker build app image (no shared token)" allow \
  "$(bash_payload 'docker build -f Dockerfile -t registry.phanes.ltd/oelite/app:dev .')"

expect "docker run app-specific image (app-only compose surface)" allow \
  "$(bash_payload 'docker run --rm nginx:1.27-alpine')"

expect "docker compose inside the shared stack (canonical surface)" allow \
  "$(bash_payload 'cd /Volumes/Data/Projects/code/oelite/coding-standards/infrastructure/oelite-stack && docker compose up -d')"

echo
echo "results: $pass passed, $fail failed"
(( fail == 0 )) || exit 1
exit 0
