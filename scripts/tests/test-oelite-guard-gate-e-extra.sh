#!/usr/bin/env bash
# Extra offline Gate E gap regressions (issue #30): quoted -f values, --file=,
# docker-compose v1, alternate default compose filenames, chained cd.
# Disposable mktemp fixture only; no Docker commands are executed.
#
# KNOWN LIMITATION (documented, not fixed in this pass): the guard word-splits
# command tokens, so a quoted -f path containing spaces (e.g. -f "db layer.yml")
# is not resolved to a single file. See compose_files_from_cmd in oelite-guard.sh.
set -uo pipefail

GUARD="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/hooks/oelite-guard.sh}"
TMPROOT="$(mktemp -d "${TMPDIR:-/tmp}/oelite-gate-e-extra.XXXXXX")"
trap 'rm -rf "$TMPROOT"' EXIT

PASS=0
FAIL=0
pass() { printf '[PASS] %s\n' "$1"; PASS=$((PASS + 1)); }
fail() { printf '[FAIL] %s\n' "$1"; FAIL=$((FAIL + 1)); }

git -C "$TMPROOT" init -q -b feature/gate-e-extra-fixture
mkdir -p "$TMPROOT/.worktrees/fixture/sub"
printf 'services:\n  db:\n    image: mongo:8.0\n' > "$TMPROOT/.worktrees/fixture/per-repo-mongo.yml"
printf 'services:\n  app:\n    image: nginx:alpine\n' > "$TMPROOT/.worktrees/fixture/app-only.yml"

# Guard CWD is the fixture worktree; the command runs with its own cwd.
FIXTURE="$TMPROOT/.worktrees/fixture"

run_guard() {
  local cmd="$1" cwd="$2" rc=0
  (cd "$cwd" && printf '%s\n' "$(jq -nc --arg c "$cmd" '{tool_name:"Bash",tool_input:{command:$c}}')" \
    | OELITE_HUMAN=0 CLAUDE_PROJECT_DIR="$TMPROOT" bash "$GUARD" 2>&1 >/dev/null) || rc=$?
  return "$rc"
}

assert_blocks() {
  local cmd="$1" desc="$2" output rc=0
  output="$(run_guard "$cmd" "$FIXTURE")" || rc=$?
  if (( rc == 2 )) && [[ "$output" == *'blocked (standalone-infra-cmd)'* ]]; then
    pass "$desc"
  else
    fail "$desc (rc=$rc; $output)"
  fi
}
assert_allows() {
  local cmd="$1" desc="$2" rc=0
  run_guard "$cmd" "$FIXTURE" || rc=$?
  if (( rc == 0 )); then pass "$desc"; else fail "$desc (rc=$rc)"; fi
}

# 1. Quoted -f values (issue #30 root cause 2 — quoting variant)
assert_blocks 'docker compose -f "per-repo-mongo.yml" up -d' 'double-quoted -f with shared service is blocked'
assert_blocks "docker compose -f 'per-repo-mongo.yml' up -d" 'single-quoted -f with shared service is blocked'
assert_blocks 'docker compose -f "app-only.yml" -f "per-repo-mongo.yml" up -d' 'mixed quoted multi-file compose with shared service is blocked'
assert_allows 'docker compose -f "app-only.yml" up -d' 'double-quoted -f app-only remains allowed'

# 2. --file= assignment form
assert_blocks 'docker compose --file=per-repo-mongo.yml up -d' '--file= form with shared service is blocked'
assert_allows 'docker compose --file=app-only.yml up -d' '--file= app-only remains allowed'

# 3. docker-compose v1 binary
assert_blocks 'docker-compose -f per-repo-mongo.yml up -d' 'docker-compose v1 binary with shared service is blocked'
assert_allows 'docker-compose -f app-only.yml up -d' 'docker-compose v1 app-only remains allowed'

# 4. Alternate default compose filenames (no -f in command)
printf 'services:\n  db:\n    image: mongo:8.0\n' > "$FIXTURE/compose.yml"
assert_blocks 'docker compose up -d' 'default compose.yml (no -f) declaring shared service is blocked'
rm "$FIXTURE/compose.yml"
printf 'services:\n  db:\n    image: mongo:8.0\n' > "$FIXTURE/compose.yaml"
assert_blocks 'docker compose up -d' 'default compose.yaml (no -f) declaring shared service is blocked'
rm "$FIXTURE/compose.yaml"
printf 'services:\n  db:\n    image: mongo:8.0\n' > "$FIXTURE/docker-compose.yaml"
assert_blocks 'docker compose up -d' 'default docker-compose.yaml (no -f) declaring shared service is blocked'
rm "$FIXTURE/docker-compose.yaml"
printf 'services:\n  db:\n    image: mongo:8.0\n' > "$FIXTURE/docker-compose.yml"
assert_blocks 'docker compose up -d' 'default docker-compose.yml (no -f) declaring shared service is blocked'
rm "$FIXTURE/docker-compose.yml"
assert_allows 'docker compose up -d' 'no compose file present (no -f) remains allowed'

# 5. cd into a subdir with a default compose file declaring a shared service
printf 'services:\n  db:\n    image: mongo:8.0\n' > "$FIXTURE/sub/docker-compose.yml"
assert_blocks 'cd sub && docker compose up -d' 'cd sub with default compose file declaring shared service is blocked'
rm "$FIXTURE/sub/docker-compose.yml"
printf 'services:\n  db:\n    image: mongo:8.0\n' > "$FIXTURE/sub/compose.yaml"
assert_blocks 'cd sub && docker compose up -d' 'cd sub with compose.yaml declaring shared service is blocked'
rm "$FIXTURE/sub/compose.yaml"

# 6. Chained cd: each segment shifts the CWD
mkdir -p "$FIXTURE/a/b"
printf 'services:\n  db:\n    image: mongo:8.0\n' > "$FIXTURE/a/b/per-repo-mongo.yml"
assert_blocks 'cd a && cd b && docker compose -f per-repo-mongo.yml up -d' 'chained cd a && cd b with relative -f is blocked'
rm "$FIXTURE/a/b/per-repo-mongo.yml"
assert_allows 'cd a && cd b && docker compose -f per-repo-mongo.yml up -d' 'chained cd with no fixture file remains allowed (non-existent -f is not a block)'

# 7. Quoted assignments and a real shared-stack layer before a per-repo file.
assert_blocks 'docker compose --file="per-repo-mongo.yml" up -d' 'quoted long file assignment is inspected'
assert_blocks "docker compose -f='per-repo-mongo.yml' up -d" 'quoted short file assignment is inspected'
assert_allows 'docker compose --file="app-only.yml" up -d' 'quoted app-only assignment remains allowed'
STACK="$TMPROOT/coding-standards/infrastructure/oelite-stack"
mkdir -p "$STACK"
cp "$FIXTURE/per-repo-mongo.yml" "$STACK/docker-compose.shared.yml"
assert_allows "docker compose -f \"$STACK/docker-compose.shared.yml\" up -d" 'singleton file alone remains allowed'
assert_blocks "docker compose -f \"$STACK/docker-compose.shared.yml\" -f per-repo-mongo.yml up -d" 'singleton exemption does not skip the next layer'

# 8. Each Compose command uses the CWD at its position in the command list.
cp "$FIXTURE/per-repo-mongo.yml" "$FIXTURE/sub/docker-compose.test.yml"
assert_blocks 'cd sub && docker compose -f docker-compose.test.yml up -d; cd ..' 'trailing cd cannot change Compose file resolution'
assert_blocks 'docker compose -f app-only.yml up -d; cd sub && docker compose -f docker-compose.test.yml up -d' 'later Compose command uses its own CWD'
assert_blocks $'cd sub && \\\ndocker compose -f docker-compose.test.yml up -d' 'line continuation preserves the Compose invocation'

printf 'Results: %d passed, %d failed\n' "$PASS" "$FAIL"
(( FAIL == 0 ))
