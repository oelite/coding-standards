#!/usr/bin/env bash
# Offline Gate E regressions for issue #30. Uses only disposable compose
# fixtures and invokes the real guard; no Docker commands are executed.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GUARD="$SCRIPT_DIR/../hooks/oelite-guard.sh"
TMPROOT="$(mktemp -d "${TMPDIR:-/tmp}/oelite-gate-e.XXXXXX")"
trap 'rm -rf "$TMPROOT"' EXIT

PASS=0
FAIL=0
pass() { printf '[PASS] %s\n' "$1"; PASS=$((PASS + 1)); }
fail() { printf '[FAIL] %s\n' "$1"; FAIL=$((FAIL + 1)); }

# Gate B requires a repo worktree, so use a disposable git fixture.
git -C "$TMPROOT" init -q -b feature/gate-e-fixture
mkdir -p "$TMPROOT/.worktrees/fixture/sub"
printf 'services:\n  db:\n    image: mongo:8.0\n' > "$TMPROOT/.worktrees/fixture/per-repo-mongo.yml"
printf 'services:\n  app:\n    image: nginx:alpine\n' > "$TMPROOT/.worktrees/fixture/app-only.yml"
printf 'services:\n  db:\n    image: mongo:8.0\n' > "$TMPROOT/.worktrees/fixture/shared.yml"
SHARED_STACK_COMPOSE="$(cd "$SCRIPT_DIR/../../infrastructure/oelite-stack" 2>/dev/null && pwd)/docker-compose.shared.yml"

run_guard() {
  local command="$1" cwd="$2" human="${3:-0}" rc=0 err
  err="$(cd "$cwd" && printf '%s\n' "$(jq -nc --arg c "$command" '{tool_name:"Bash",tool_input:{command:$c}}')" \
    | OELITE_HUMAN="$human" CLAUDE_PROJECT_DIR="$TMPROOT" bash "$GUARD" 2>&1 >/dev/null)" || rc=$?
  printf '%s\n' "$err"
  return "$rc"
}

assert_blocks() {
  local command="$1" cwd="$2" desc="$3" output rc=0
  output="$(run_guard "$command" "$cwd")" || rc=$?
  if (( rc == 2 )) && [[ "$output" == *standalone-infra-cmd* ]]; then pass "$desc"; else fail "$desc (rc=$rc; $output)"; fi
}
assert_allows() {
  local command="$1" cwd="$2" desc="$3" rc=0
  run_guard "$command" "$cwd" >/dev/null || rc=$?
  if (( rc == 0 )); then pass "$desc"; else fail "$desc (rc=$rc)"; fi
}

assert_blocks 'docker run docker.io/library/mongo:8.0' "$TMPROOT/.worktrees/fixture" 'qualified registry image is blocked'
assert_blocks 'docker run docker.io/library/mongo:latest' "$TMPROOT/.worktrees/fixture" 'non-numeric tag on qualified shared image is blocked'
assert_blocks 'docker run mongo:latest' "$TMPROOT/.worktrees/fixture" 'non-numeric tag on bare shared image is blocked'
assert_blocks 'docker compose -f app-only.yml -f per-repo-mongo.yml up -d' "$TMPROOT/.worktrees/fixture" 'second compose -f file declaring shared service is blocked'
assert_blocks 'cd sub && docker compose -f ../per-repo-mongo.yml up -d' "$TMPROOT/.worktrees/fixture" 'relative -f after cd with && resolves against command CWD'
assert_blocks $'cd sub\ndocker compose -f ../per-repo-mongo.yml up -d' "$TMPROOT/.worktrees/fixture" 'relative -f after newline-separated cd resolves against command CWD'
assert_allows 'docker run nginx:alpine' "$TMPROOT/.worktrees/fixture" 'app image remains allowed'
# The tag boundary excludes "/" so a volume path (mount point after the colon)
# is not mistaken for a shared image tag.
assert_allows 'docker run -v ./mongo:/data nginx:alpine' "$TMPROOT/.worktrees/fixture" 'volume path ./mongo:/data does not trigger the image boundary'
assert_allows "docker compose -f $SHARED_STACK_COMPOSE up -d" "$TMPROOT/.worktrees/fixture" 'shared-stack compose remains allowed'

# Issue #303: the human override no longer exempts Gate E — a docker run for a
# shared service is still blocked under OELITE_HUMAN=1.
rc=0
out="$(run_guard 'docker run docker.io/library/mongo:8.0' "$TMPROOT/.worktrees/fixture" 1)" || rc=$?
if (( rc == 2 )) && [[ "$out" == *standalone-infra-cmd* ]]; then
  pass 'OELITE_HUMAN=1 no longer exempts Gate E (issue #303)'
else
  fail "human override unexpectedly allowed Gate E violation (rc=$rc; $out)"
fi

printf 'Results: %d passed, %d failed\n' "$PASS" "$FAIL"
(( FAIL == 0 ))
