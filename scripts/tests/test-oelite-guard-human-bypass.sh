#!/usr/bin/env bash
# Issue #303: OELITE_HUMAN=1 must NOT bypass Gate E (no second instance of the
# 8 shared services), while Gates A-D, F and G stay bypassed for human
# maintenance. Gate E must be evaluated BEFORE any bypassable gate so an early
# bypassable block cannot terminate the guard ahead of it.
# Offline: disposable git fixture only; no Docker commands are executed.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GUARD="$SCRIPT_DIR/../hooks/oelite-guard.sh"
PASS=0
FAIL=0
pass() { printf '[PASS] %s\n' "$1"; PASS=$((PASS + 1)); }
fail() { printf '[FAIL] %s\n' "$1"; FAIL=$((FAIL + 1)); }

# Fixture repo with a worktree dir (Gate B target) and a main-checkout area.
# pwd -P: the guard canon() resolves targets to their PHYSICAL path, so the
# fixture root must be physical too or the "$FILE == $ROOT/*" prefix check
# would classify targets as outside the root (pre-existing guard behaviour).
TMPROOT="$(cd "$(mktemp -d "${TMPDIR:-/tmp}/oelite-human-bypass.XXXXXX")" && pwd -P)"
trap 'rm -rf "$TMPROOT"' EXIT

PASS=0
FAIL=0
pass() { printf '[PASS] %s\n' "$1"; PASS=$((PASS + 1)); }
fail() { printf '[FAIL] %s\n' "$1"; FAIL=$((FAIL + 1)); }

# Fixture repo with a worktree dir (Gate B target) and a main-checkout area.
git -C "$TMPROOT" init -q -b feature/human-bypass-fixture
mkdir -p "$TMPROOT/.worktrees/fixture"
printf 'services:\n  db:\n    image: mongo:8.0\n' > "$TMPROOT/.worktrees/fixture/docker-compose.dev.yml"
printf 'services:\n  app:\n    image: nginx:alpine\n' > "$TMPROOT/.worktrees/fixture/app-only.yml"
SHARED_STACK_DIR="$(cd "$SCRIPT_DIR/../../infrastructure/oelite-stack" 2>/dev/null && pwd)" || SHARED_STACK_DIR=""

run_bash() {
  local command="$1" human="$2" cwd="$3" rc=0 err
  err="$(cd "$cwd" && printf '%s\n' "$(jq -nc --arg c "$command" '{tool_name:"Bash",tool_input:{command:$c}}')" \
    | OELITE_HUMAN="$human" CLAUDE_PROJECT_DIR="$TMPROOT" bash "$GUARD" 2>&1 >/dev/null)" || rc=$?
  printf '%s\n' "$err"
  return "$rc"
}

run_write() {
  local file="$1" content="$2" human="$3" rc=0 err
  err="$(printf '%s\n' "$(jq -nc --arg f "$file" --arg b "$content" '{tool_name:"Write",tool_input:{file_path:$f,content:$b}}')" \
    | OELITE_HUMAN="$human" CLAUDE_PROJECT_DIR="$TMPROOT" bash "$GUARD" 2>&1 >/dev/null)" || rc=$?
  printf '%s\n' "$err"
  return "$rc"
}

assert_blocks() {
  local desc="$1" out rc=0
  shift
  out="$("$@")" || rc=$?
  if (( rc == 2 )); then pass "$desc"; else fail "$desc (rc=$rc; $out)"; fi
}

assert_allows() {
  local desc="$1" out rc=0
  shift
  out="$("$@")" || rc=$?
  if (( rc == 0 )); then pass "$desc"; else fail "$desc (rc=$rc; $out)"; fi
}

WT="$TMPROOT/.worktrees/fixture"
MAIN="$TMPROOT"

# ── Gate E stays enforced under OELITE_HUMAN=1 (Bash surface) ──
assert_blocks 'bypass: docker run shared image still blocks' \
  run_bash 'docker run docker.io/library/mongo:8.0' 1 "$WT"
assert_blocks 'bypass: docker compose -f per-repo compose still blocks' \
  run_bash 'docker compose -f docker-compose.dev.yml up -d' 1 "$WT"
# Ordering AC: Gate E fires even when a bypassable gate (Gate B via a redirect
# to the main checkout) appears EARLIER in the same command.
assert_blocks 'bypass: Gate E wins over an earlier bypassable gate in one command' \
  run_bash "echo hi > $MAIN/notes.txt && docker run mongo:8" 1 "$WT"

# ── Gate E stays enforced under OELITE_HUMAN=1 (Write surface) ──
assert_blocks 'bypass: per-repo compose Write in main checkout still blocks' \
  run_write "$MAIN/docker-compose.dev.yml" 'services:
  db:
    image: mongo:8.0
' 1
assert_blocks 'bypass: per-repo compose Write inside worktree still blocks' \
  run_write "$WT/docker-compose.replacement.yml" 'services:
  db:
    image: mongo:8.0
' 1

# ── Other gates stay bypassed under OELITE_HUMAN=1 ──
assert_allows 'bypass: non-compose Write in main checkout allowed (Gates A-D bypassed)' \
  run_write "$MAIN/notes.txt" 'plain text
' 1
assert_allows 'bypass: app-only compose Write allowed' \
  run_write "$MAIN/app-compose.yml" 'services:
  app:
    image: nginx:alpine
' 1
assert_allows 'bypass: docker run app image allowed' \
  run_bash 'docker run nginx:alpine' 1 "$WT"
assert_allows 'bypass: oelite-stack.sh up allowed (sanctioned recovery path)' \
  run_bash './oelite-stack.sh up' 1 "$WT"
assert_allows 'bypass: git commit in repo allowed (Gate F scoped to workspace root)' \
  run_bash 'git commit -m maintenance' 1 "$WT"

if [[ -n "$SHARED_STACK_DIR" && -f "$SHARED_STACK_DIR/docker-compose.shared.yml" ]]; then
  assert_allows 'bypass: shared-stack compose -f remains allowed' \
    run_bash "docker compose -f $SHARED_STACK_DIR/docker-compose.shared.yml up -d" 1 "$WT"
  assert_allows 'bypass: Write to the shared stack compose remains allowed' \
    run_write "$SHARED_STACK_DIR/docker-compose.shared.yml" 'services:
  db:
    image: mongo:8.0
' 1
else
  fail 'shared stack compose fixture not found (skipped shared-stack allows)'
fi

# ── Regression: WITHOUT the bypass the same commands still block as before ──
assert_blocks 'no bypass: docker run shared image blocks' \
  run_bash 'docker run docker.io/library/mongo:8.0' 0 "$WT"
assert_blocks 'no bypass: non-compose Write in main checkout blocks (Gate B intact)' \
  run_write "$MAIN/notes.txt" 'plain text
' 0

printf 'Results: %d passed, %d failed\n' "$PASS" "$FAIL"
(( FAIL == 0 ))
