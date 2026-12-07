#!/usr/bin/env bash
# =============================================================================
# OElite Guard  —  Unified machine-enforced guard (Claude Code + OpenCode)
# =============================================================================
# Called by:
#   - Claude Code: PreToolUse hook (writes JSON to stdin, expects exit 2 on block)
#   - OpenCode:    opencode-plugin-oelite/index.ts (tool.execute.before)
#
# Hard-gates (all non-negotiable for AI agents; OELITE_HUMAN=1 bypasses all
# gates EXCEPT Gate E — issue #303):
#   A. ROOT-WRITE       — Write/Edit/Bash target not inside a scoped git sub-repo
#                         AND not inside the auto-allowed .claude/.opencode tree.
#   B. WORKTREE-PRESENT — Within a scoped git repo, target must be under a
#                         .worktrees/ path. Agents never edit the main checkout.
#   C. PROTECTED-BRANCH — If the enclosing worktree is on develop/main/master,
#                         edits are blocked. Agents only edit feature branches.
#   D. ISSUE-IID        — (Advisory at edit-time; enforced at worktree-create
#                         via scripts/oelite-gitlab.sh.) When a worktree has a
#                         .oe-scope, edits to files outside the worktree's
#                         declared scope are blocked.
#   E. NO-STANDALONE-INFRA — Shared local infrastructure is a machine-wide
#                         SINGLETON at coding-standards/infrastructure/oelite-stack/.
#                         Agents MUST NOT create a second instance of any of the
#                         8 shared services (MongoDB, Redis, ClickHouse, Kafka,
#                         RabbitMQ, MinIO, OpenSearch, Mailpit) — not via docker-compose
#                         file, not via `docker run`, not via Testcontainers.
#                         If a shared service is down, the fix is to RESTART the
#                         shared stack (`./oelite-stack.sh up`), never to create
#                         a replacement container. See standard 16.
#                         NOTE (issue #303): Gate E is evaluated even when
#                         OELITE_HUMAN=1 is set — the human bypass covers
#                         Gates A-D, F and G only.
#   G. SECRET-DATA-EMIT   — Bash commands that can emit Kubernetes Secret VALUES
#                         (jsonpath/go-template over a `.data` map, `get secret
#                         -o yaml|json`, `base64 -d` on secret material, direct
#                         reads of a `*-secrets` data map) are blocked. Agents
#                         must use the metadata-only wrapper
#                         `scripts/oe-secret-meta list|keys|inspect`.
#                         Conservative: fires only when a secret subject AND a
#                         value-emitting shape are both present, so ordinary
#                         kubectl use is unaffected. Incidents #1048/#1051/#1902.
#
# Payload shape (stdin, normalised by this script):
#   Claude Code: { "tool_name": "Write|Edit|MultiEdit|Bash", "tool_input": {...} }
#   OpenCode:    { "tool":      "edit|write|bash",            "args":         {...} }
#
# Exit codes:
#   0 = allow
#   2 = block (stderr carries the diagnostic)
# =============================================================================
set -euo pipefail

# ── Resolve OElite root (the monorepo container) ─────────────────────────────
# Priority: CLAUDE_PROJECT_DIR > OPENCODE_PROJECT_DIR > derive from script path.
# This script lives at <root>/coding-standards/scripts/hooks/oelite-guard.sh,
# so 3 dirs up from here is the root.
ROOT="${CLAUDE_PROJECT_DIR:-${OPENCODE_PROJECT_DIR:-}}"
if [[ -z "$ROOT" || ! -d "$ROOT" ]]; then
  SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
  ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd)"
fi
ROOT="$(cd "$ROOT" && pwd)"
CLAUDE_DIR="$ROOT/.claude"
OPENCODE_DIR="$ROOT/.opencode"


# ═══════════════════════════════════════════════════════════════════════════════
# Gate E machinery + block messaging (moved BEFORE the human bypass, issue #303)
# Rationale: OELITE_HUMAN=1 must no longer skip Gate E (no second instance of
# the 8 shared services). Evaluating Gate E first requires the block messenger,
# payload fields and helper functions to be defined before the bypass check.
# ═══════════════════════════════════════════════════════════════════════════════
# ── Block messaging ─────────────────────────────────────────────────────────
# Build a CWD-independent wrapper hint once; all block messages reuse it.
if [[ -x "$ROOT/coding-standards/scripts/oelite-gitlab" ]]; then
  _block_wrapper_hint="$ROOT/coding-standards/scripts/oelite-gitlab"
else
  _block_wrapper_hint="$ROOT/coding-standards/scripts/oelite-gitlab.sh"
fi

block() {
  local target="$1" reason="$2" via="$3"
  local body bypass_note
  # Issue #303: OELITE_HUMAN=1 no longer exempts Gate E, so Gate E blocks must
  # not advertise a bypass that would not work.
  case "$reason" in
    standalone-infra|standalone-infra-cmd)
      bypass_note="NOTE: OELITE_HUMAN=1 does NOT exempt Gate E — restart the shared stack, never create a replacement container." ;;
    *)
      bypass_note="HUMAN BYPASS: OELITE_HUMAN=1 (use only for intentional human maintenance)." ;;
  esac
  case "$reason" in
    root-write)
      body="The oelite root is a monorepo CONTAINER, not a git repo.
AI agents must work ONLY inside their scoped git sub-repo
(e.g. helios/core/, uranus/origin-auth/) — never directly under root.

Auto-allowed: .claude/ and .opencode/ (IDE config), coding-standards/scripts/hooks/."
      ;;
    workspace-root)
      body="This target lives inside the oelite WORKSPACE repo ($ROOT) —
the manifest/tooling repository ('oelite/workspace' on GitLab).

Agents must NOT create, edit, or commit files here. The workspace repo
is human-maintained and contains ONLY: manifest.yaml, oelite-workspace.sh,
README.md, AGENTS.md/CLAUDE.md symlinks, .gitignore.

Fix:
  1. Pick your project sub-repo (see manifest.yaml), e.g. helios/core/
  2. cd into it and run the normal bootstrap (worktree-create)
  3. Do your work in .worktrees/<role>-<iid>/

If you were asked to update the workspace manifest/tooling itself,
that is a human maintenance task (OELITE_HUMAN=1) or an explicit
workspace-maintenance session."
      ;;
    workspace-root-git)
      body="You ran a git mutation directly inside the oelite WORKSPACE repo
root ($ROOT) — which is NOT where agents do their work.

The workspace repo is the manifest/tooling repository ('oelite/workspace').
It is human-maintained. AI agents work only in project sub-repo worktrees.

Fix:
  1. cd into your project sub-repo (see manifest.yaml), e.g. helios/core/
  2. $_block_wrapper_hint worktree-create <role> feature/<branch> --issue <iid>
  3. cd .worktrees/<role>-<iid>/   and work there.

If this is an intentional workspace-manifest change, run with OELITE_HUMAN=1."
      ;;
    no-worktree)
      body="This target is inside a scoped git repo, but you are NOT in a worktree.
The main checkout is reserved for the human developer on develop.
AI agents MUST work in .worktrees/<agent>-<iid>/.

Fix:
  cd <target-repo>/
  $_block_wrapper_hint worktree-create <role> feature/<branch> --issue <iid>
  cd .worktrees/<role>-<iid>/
  # Now retry your edit here."
      ;;
    protected-branch)
      body="You are on a protected branch ($CURR_BRANCH).
AI agents must NEVER edit develop/main/master directly.
All code enters develop through reviewed Merge Requests."
      ;;
    out-of-scope)
      body="This target is outside the worktree's declared scope.
The worktree's .oe-scope file declares: $SCOPE_DESC
Editing files outside that scope is forbidden to prevent cross-issue contamination."
      ;;
    standalone-infra)
      body="This compose file declares a SHARED local-infrastructure service.
The 8 shared services (MongoDB, Redis, ClickHouse, Kafka, RabbitMQ, MinIO,
OpenSearch, Mailpit) live ONCE per machine in the singleton stack:

  coding-standards/infrastructure/oelite-stack/

Agents MUST NOT create a second instance. That drains dev-machine resources
and breaks the singleton model.

Fix (integration tests / local dev need infra?):
  cd coding-standards/infrastructure/oelite-stack
  ./oelite-stack.sh health   # verify shared stack
  ./oelite-stack.sh up       # start/restart the shared stack (idempotent)
  ./oelite-stack.sh init     # one-time sharding + per-project namespaces

Per-project isolation is via namespaces (db/bucket/vhost/topic-prefix/redis-db),
defined in your appsettings.init.json — NOT separate containers.

Need a service the shared stack lacks? Open a GitLab issue for Ethan instead
of starting a local container. See standard 16-SHARED-LOCAL-INFRASTRUCTURE.md."
      ;;
    standalone-infra-cmd)
      body="This command would start a SECOND instance of a SHARED service.
The 8 shared services run ONCE per machine in the singleton stack.

Agents MUST NOT run 'docker run' for these services, and MUST NOT bring up a
per-repo compose file that defines them.

Fix (need the shared services up?):
  cd coding-standards/infrastructure/oelite-stack
  ./oelite-stack.sh health   # see what is down
  ./oelite-stack.sh up       # start/restart the shared stack (idempotent)

If the shared stack is down, RESTART IT — do not create a replacement.
See standard 16-SHARED-LOCAL-INFRASTRUCTURE.md."
      ;;
    secret-data-emit)
      body="This command can emit Kubernetes Secret data, or decode/base64 secret
material. That is how secret values reach session transcripts and MR comments
(incidents #1048, #1051, #1902).

Agents MUST use the metadata-only wrapper instead — it prints key names and
metadata ONLY and refuses every value-emitting flag:

  coding-standards/scripts/oe-secret-meta list    <namespace>
  coding-standards/scripts/oe-secret-meta keys    <namespace> <secret>
  coding-standards/scripts/oe-secret-meta inspect <namespace> <secret>

For a non-Kubernetes command, one can pre-check it with:
  coding-standards/scripts/oe-kubectl-guard <kubectl-args...>

Only key NAMES, encoded byte sizes, type, age and annotations are permitted.
Never read, print, base64-decode or jsonpath a secret data map.

HUMAN BYPASS: OELITE_HUMAN=1 (intentional human maintenance only)."
      ;;
    *)
      body="(unknown reason)"
      ;;
  esac

  cat >&2 <<EOF
────────────────────────────────────────────────────────────────────
⛔ OELITE GUARD: blocked ($reason)
Target : $target
Via    : $via ($TOOL_NAME)
Root   : $ROOT

$body

See coding-standards/AGENTS.md § HARD GATES.
$bypass_note
────────────────────────────────────────────────────────────────────
EOF
  exit 2
}

# ── Read payload, normalise fields ───────────────────────────────────────────
PAYLOAD="$(cat)"

# jq is a Claude Code dependency, but OpenCode may not have it. Both must
# satisfy the guard contract, so we require jq. (Told users to install it
# already for the CLI scripts.)
if ! command -v jq >/dev/null 2>&1; then
  echo "[oelite-guard] jq not found in PATH; guard is inert. Install jq." >&2
  exit 0
fi

TOOL_NAME="$(printf '%s' "$PAYLOAD" | jq -r '.tool_name // .tool // empty')"
FILE_PATH="$(printf '%s' "$PAYLOAD" | jq -r '.tool_input.file_path // .args.filePath // empty')"
CMD="$(printf '%s' "$PAYLOAD" | jq -r '.tool_input.command // .args.command // empty')"
FILE_BODY="$(printf '%s' "$PAYLOAD" | jq -r '.tool_input.content // .tool_input.new_string // .args.content // .args.newString // empty')"

canon() {
  python3 -c 'import os,sys; print(os.path.realpath(sys.argv[1]))' "$1" 2>/dev/null || echo "$1"
}

# The singleton lives in coding-standards/infrastructure/oelite-stack/ (main
# checkout or a .worktrees/<agent>-<iid>/ copy). in_shared_stack() accepts both.

in_shared_stack() {
  local d
  d="$(dirname "$(canon "$1")")"
  [[ "$d" == *"/infrastructure/oelite-stack" && "$d" == *"coding-standards"* ]]
}

is_compose_filename() {
  local n
  n="$(basename "$1")"
  [[ "$n" == *compose*.yml || "$n" == *compose*.yaml ]]
}

# True if the `image:` token on a line names a monitoring exporter sidecar
# (issue #61 note 124233: kortex deployment/prometheus). Images such as
# oliver006/redis_exporter and percona/mongodb_exporter CONTAIN a shared-service
# name but are NOT shared-service instances — they scrape app-external
# endpoints. An image repository ending in -exporter/_exporter is therefore
# exempt from the compose matcher. Bare service images (mongo:8.0, redis:7)
# do NOT end in the exporter suffix and remain blocked, so the fail-closed
# direction is preserved.
compose_image_is_exporter() {
  local line="$1" img
  img="${line#"${line%%[![:space:]]*}"}"    # leading whitespace
  img="${img#[Ii][Mm][Aa][Gg][Ee]:}"        # image: prefix (any case, like grep -i)
  img="${img#"${img%%[![:space:]]*}"}"      # whitespace after the colon
  img="${img#[\"\']}"                       # optional opening quote
  img="${img%%[[:space:]]*}"                # first token (drops trailing comment)
  img="${img%\"}"                           # optional trailing quote
  img="${img%\'}"
  img="${img%%:*}"                          # strip :tag
  img="${img%%@*}"                          # strip @digest
  img="$(printf '%s' "$img" | tr '[:upper:]' '[:lower:]')"
  case "$img" in
    *-exporter | *_exporter) return 0 ;;
  esac
  return 1
}

# True if compose content declares a shared-stack service on an `image:` line.
# Anchored to `image:` so a mention in a comment or a service NAME does not match.
compose_declares_shared_infra() {
  local line
  while IFS= read -r line; do
    grep -Eqi '^[[:space:]]*image:[[:space:]]*["'"'"']?[^[:space:]"'"'"']*(mongo|redis|rabbitmq|minio|clickhouse|opensearch|cp-kafka|mailpit)' <<<"$line" || continue
    compose_image_is_exporter "$line" || return 0
  done <<<"$1"
  return 1
}

# True if a docker CLI invocation names a shared-stack service image.
# The image token may be bare (mongo:8.0, mongo:latest) or registry-qualified
# (docker.io/library/mongo:8.0), so the preceding char may also be "/". The tag
# boundary accepts the full Docker tag charset [A-Za-z0-9._-] so non-numeric
# tags match too; it deliberately EXCLUDES "/" and ":" so a volume path such as
# `./mongo:/data` (mount point after the colon) is not mistaken for an image tag.
docker_cmd_targets_shared_infra() {
  grep -Eqi '(^|[[:space:]"/])(mongo|redis|rabbitmq|minio|clickhouse|opensearch|cp-kafka|mailpit)(:[A-Za-z0-9._-]+|$|@)' <<<"$1" ||
    grep -Eqi '(confluentinc/cp-kafka|apache/kafka|opensearchproject/opensearch|minio/minio|clickhouse/clickhouse-server|axllent/mailpit)([:@"/]|$)' <<<"$1"
}

# Extracts EVERY -f/--file value from a docker compose command, one per line.
# A compose command may layer several files; all of them must be validated.
#
# KNOWN LIMITATION (issue #30 review): values are word-split, so a quoted -f
# path containing spaces (e.g. `docker compose -f "db layer.yml"`) is parsed as
# two tokens and is not resolved to a single file. Quoted paths WITHOUT spaces
# are handled correctly. A robust fix needs a real shell-word tokenizer and is
# deliberately out of scope for this pass.
compose_files_from_cmd() {
  local tok in_f=0
  for tok in $1; do
    if (( ! in_f )); then
      case "$tok" in
        -f|--file) in_f=1; continue ;;
        -f=*|--file=*) tok="${tok#*=}" ;;
        *) continue ;;
      esac
    fi
    # Word splitting retains literal quotes in both `-f "file"` and `--file="file"`.
    case "$tok" in
      \"*\") tok="${tok#\"}"; tok="${tok%\"}" ;;
      \'*\') tok="${tok#\'}"; tok="${tok%\'}" ;;
    esac
    printf '%s\n' "$tok"
    in_f=0
  done
  return 0
}

check_compose_file() {
  local path="$1" content
  [[ -f "$path" ]] || return 0
  in_shared_stack "$path" && return 0
  if ! content="$(cat "$path" 2>/dev/null)" || compose_declares_shared_infra "$content"; then
    block "$path" "standalone-infra-cmd" "Bash(docker compose)"
  fi
}

check_docker_segment() {
  local segment="$1" base_dir="$2" compose_arg default_cf saw_compose_file=0
  # `docker run` is never the sanctioned way to manage the singleton.
  # Tokens between `docker` and the `run` verb may include flag VALUES
  # (e.g. `docker -H unix:///var/run/docker.sock run minio/minio`), so the
  # bridge accepts any non-space tokens, not only `-flag` tokens (issue
  # orion#457). Within a single segment (already split on ; && || |) any
  # `docker ... run` shape reaching a shared image is fail-closed blocked;
  # the shared-image matcher on the whole segment keeps false positives
  # limited to segments that actually name a shared service.
  # The leading class MUST keep `/` so an absolute-path invocation
  # (`/usr/bin/docker run …`, `/opt/docker run …`) is matched too — dropping
  # it reintroduces a fail-open regression (review !319: maya 167022).
  if [[ "$segment" =~ (^|[[:space:]/])docker([[:space:]]+[^[:space:]]+)*[[:space:]]+run([[:space:]]|$) ]] \
     && docker_cmd_targets_shared_infra "$segment"; then
    block "$segment" "standalone-infra-cmd" "Bash(docker run)"
  fi
  [[ "$segment" =~ (^|[[:space:]/])(docker[[:space:]]+(-[^[:space:]]+[[:space:]]+)*compose|docker-compose)([[:space:]]|$) ]] || return 0
  while IFS= read -r compose_arg; do
    [[ -z "$compose_arg" ]] && continue
    saw_compose_file=1
    [[ "$compose_arg" != /* ]] && compose_arg="$base_dir/$compose_arg"
    check_compose_file "$compose_arg"
  done < <(compose_files_from_cmd "$segment")

  # With no -f, check every supported default filename in the command's CWD.
  if (( saw_compose_file == 0 )); then
    for default_cf in compose.yaml compose.yml docker-compose.yaml docker-compose.yml; do
      check_compose_file "$base_dir/$default_cf"
    done
  fi
}

# Track literal cd segments in order without evaluating shell code. Gates E and
# F evaluate each docker/git command at the CWD in effect AT ITS OWN POSITION
# in the command list, never the final directory (mode=docker → Gate E,
# mode=git → Gate F). Callbacks run in the caller's shell so block() exits.
cmd_base_dir() {
  local cur="$PWD" tok joined="$CMD" mode="${1:-docker}"
  local -a segments=()
  local continuation=$'\\\n'
  joined="${joined//"$continuation"/}"
  joined="${joined//$'\n'/;}"
  joined="${joined//&&/;}"
  joined="${joined//||/;}"
  IFS=';' read -r -a segments <<< "$joined"
  for tok in ${segments[@]+"${segments[@]}"}; do
    tok="${tok#"${tok%%[![:space:]]*}"}"
    tok="${tok%"${tok##*[![:space:]]}"}"
    if [[ ! "$tok" =~ ^cd[[:space:]]+ ]]; then
      case "$mode" in
        docker) check_docker_segment "$tok" "$cur" ;;
        git)    check_git_segment "$tok" "$cur" ;;
      esac
      continue
    fi
    tok="${tok#cd}"
    tok="${tok#"${tok%%[![:space:]]*}"}"
    tok="${tok%\"}"; tok="${tok#\"}"
    tok="${tok%\'}"; tok="${tok#\'}"
    [[ -z "$tok" ]] && continue
    [[ "$tok" != /* ]] && tok="$cur/$tok"
    tok="$(canon "$tok")"
    [[ -d "$tok" ]] && cur="$tok"
  done
}

# ── Human bypass (issue #303: narrowed to non-Gate-E gates) ──────────────────
# OELITE_HUMAN=1 remains the sanctioned human-maintenance escape hatch, but it
# no longer short-circuits the whole guard: Gate E (no second instance of the
# 8 shared services — standard 16) is evaluated FIRST and still applies to
# humans on developer machines. Gates A-D, F and G remain bypassed, and
# `./oelite-stack.sh up` remains the sanctioned recovery path (never a
# replacement container).
if [[ "${OELITE_HUMAN:-0}" == "1" ]]; then
  # Gate E FIRST — before any bypassable gate can terminate early.
  case "$TOOL_NAME" in
    Write|Edit|MultiEdit|edit|write|patch)
      if [[ -n "$FILE_PATH" ]]; then
        FILE="$(canon "$FILE_PATH")"
        if is_compose_filename "$FILE" && ! in_shared_stack "$FILE"; then
          payload_text=""
          [[ -f "$FILE" ]] && payload_text="$(cat "$FILE" 2>/dev/null || true)"
          payload_text+=$'\n'"$FILE_BODY"
          if compose_declares_shared_infra "$payload_text"; then
            block "$FILE_PATH" "standalone-infra" "$TOOL_NAME"
          fi
        fi
      fi
      ;;
    Bash|bash)
      if [[ -n "$CMD" && "$CMD" == *docker* ]]; then
        cmd_base_dir docker
      fi
      ;;
  esac
  exit 0
fi


# ── Staleness check: .oe-scope at the monorepo root is a contaminant ──
if [[ -f "$ROOT/.oe-scope" ]]; then
  echo "[oelite-guard] WARNING: Stale .oe-scope found at $ROOT/.oe-scope" >&2
  echo "          This file is a PER-WORKTREE anchor and should NOT exist" >&2
  echo "          at the monorepo root. It was likely created by an agent" >&2
  echo "          running from the wrong CWD. Delete it." >&2
fi


# ── Helpers ─────────────────────────────────────────────────────────────────

# True if path lives inside (or, for non-existent paths, would live inside) a
# directory that contains a .git entry ("scoped git sub-repo").
in_scoped_repo() {
  local p="$1" d="$1"
  while [[ ! -e "$d" && "$d" != "/" && "$d" != "$ROOT" ]]; do d="$(dirname "$d")"; done
  [[ "$d" == "/" || "$d" == "$ROOT" ]] && return 1
  while [[ "$d" != "$ROOT" && "$d" != "/" ]]; do
    [[ -e "$d/.git" ]] && return 0
    d="$(dirname "$d")"
  done
  return 1
}

# True if path lives inside a .worktrees/ directory of a scoped repo.
in_worktree() {
  local p="$1" d="$1"
  while [[ ! -e "$d" && "$d" != "/" && "$d" != "$ROOT" ]]; do d="$(dirname "$d")"; done
  while [[ "$d" != "$ROOT" && "$d" != "/" ]]; do
    [[ "$(basename "$d")" == ".worktrees" ]] && return 0
    d="$(dirname "$d")"
  done
  return 1
}

# True if path is inside the auto-allowed IDE config trees.
in_ide_config() {
  [[ "$1" == "$CLAUDE_DIR"   || "$1" == "$CLAUDE_DIR/"*   || \
     "$1" == "$OPENCODE_DIR" || "$1" == "$OPENCODE_DIR/"* ]]
}

# Explicit allowlist: the workspace manifest repo's OWN tooling files.
# Deliberate maintenance of these is a legitimate agent activity
# (workspace-maintenance session); commits are still gated by the
# workspace repo's pre-commit hook (agent-DNA block).
#
# LEGACY-COMPAT: this is INERT on machines whose root is not yet converted
# to the workspace git repo (no .git at root). Those machines keep the exact
# pre-workspace behaviour: all root-level writes blocked.
is_ws_tooling_file() {
  [[ -e "$ROOT/.git" ]] || return 1
  local d; d="$(canon "$1")"
  case "$d" in
    "$ROOT/manifest.yaml" | "$ROOT/oelite-workspace.sh" | \
    "$ROOT/oelite-stack.sh"  | "$ROOT/oelite-stack-init.sh" | \
    "$ROOT/README.md"        | "$ROOT/STRUCTURE.md" | \
    "$ROOT/workspace.local.yaml" | "$ROOT/AGENTS.md" | "$ROOT/CLAUDE.md" | \
    "$ROOT/.gitignore"       | "$ROOT/.gitattributes") return 0 ;;
  esac
  return 1
}

# True if path lives inside the workspace repo root (the monorepo container itself).
in_workspace_root() {
  # LEGACY-COMPAT: returns false when root is NOT yet converted to the workspace
  # git repo (no .git at root), so root writes fall through to the original
  # Gate A (root-write) block and preserve exact pre-workspace behaviour.
  [[ -e "$ROOT/.git" ]] || return 1
  local d; d="$(canon "$1")"
  [[ "$d" == "$ROOT"/* ]] || return 1
  in_ide_config "$d" && return 1
  is_ws_tooling_file "$d" && return 1
  [[ "$d" == "$ROOT/.git" || "$d" == "$ROOT/.git/"* ]] && return 0
  # Must NOT live in any sub-repo
  in_scoped_repo "$d" && return 1
  return 0
}


# Enclosing git worktree toplevel (only meaningful if in_worktree).
# IMPORTANT: A worktree has its OWN toplevel. `git rev-parse --show-toplevel`
# from inside a worktree returns the worktree's path, not the parent repo's.
# We must land inside the .worktrees/<name>/ directory, then cd into the
# worktree (which is `../` from .worktrees/<name>/'s parent perspective).
# Easiest correct way: find the worktree dir, then ask git from there.
worktree_toplevel() {
  local p="$1"
  in_worktree "$p" || return 1
  local d="$p"
  while [[ ! -e "$d" && "$d" != "/" ]]; do d="$(dirname "$d")"; done
  while [[ "$(basename "$d")" != ".worktrees" && "$d" != "/" ]]; do
    d="$(dirname "$d")"
  done
  local pp="$p"
  while [[ ! -e "$pp" && "$pp" != "/" ]]; do pp="$(dirname "$pp")"; done
  local best_top=""
  local best_depth=0
  for wt in "$d"/*/; do
    [[ -d "$wt" ]] || continue
    local wt_canon="$wt"
    if command -v python3 >/dev/null 2>&1; then
      wt_canon="$(python3 -c 'import os,sys; print(os.path.realpath(sys.argv[1]))' "$wt" 2>/dev/null || echo "$wt")"
    fi
    local top
    top="$(cd "$wt" 2>/dev/null && git rev-parse --show-toplevel 2>/dev/null || true)"
    [[ -z "$top" ]] && continue
    [[ "$top" != "$wt" && "$top" != "$wt_canon" ]] && continue
    case "$pp" in
      "$top"/*|"$top")
        local depth="${#top}"
        if (( depth > best_depth )); then
          best_top="$top"
          best_depth="$depth"
        fi
        ;;
    esac
  done
  [[ -n "$best_top" ]] && { printf '%s\n' "$best_top"; return 0; }
  return 1
}


# ── Tool dispatcher ─────────────────────────────────────────────────────────
# Normalise file-editing tool names
case "$TOOL_NAME" in
  Write|Edit|MultiEdit|edit|write|patch)
    [[ -z "$FILE_PATH" ]] && exit 0
    FILE="$(canon "$FILE_PATH")"

    # Auto-allow IDE config dirs (write to .claude/.opencode is fine)
    in_ide_config "$FILE" && exit 0

    # NEW: Workspace-root protection.
    # LEGACY-COMPAT: when root has no .git yet, tooling allowlist & Gate F
    # are inert (tooling doesn't exist / root isn't a repo), so this falls
    # through to the exact pre-workspace behaviour.
    if [[ "$FILE" == "$ROOT"/* ]]; then
      # Allow the workspace manifest repo's OWN tooling at root
      # (workspace-maintenance session); commits are still gated by the
      # workspace repo's pre-commit hook (agent-DNA block).
      is_ws_tooling_file "$FILE" && exit 0

      if in_scoped_repo "$FILE"; then
        : # fall through to Gate B (worktree-presence) for sub-repo files
      elif in_workspace_root "$FILE"; then
        block "$FILE_PATH" "workspace-root" "$TOOL_NAME"
      else
        block "$FILE_PATH" "root-write" "$TOOL_NAME"
      fi
    else
      # Not under ROOT at all (e.g. /tmp/foo) — allow
      exit 0
    fi

    # B. WORKTREE-PRESENT — inside a scoped repo, must be in a worktree
    if ! in_worktree "$FILE"; then
      block "$FILE_PATH" "no-worktree" "$TOOL_NAME"
    fi

    # C. PROTECTED-BRANCH — worktree on a protected branch is forbidden
    WT_TOP="$(worktree_toplevel "$FILE")"
    if [[ -n "$WT_TOP" ]]; then
      CURR_BRANCH="$(cd "$WT_TOP" && git branch --show-current 2>/dev/null || echo "")"
      case "$CURR_BRANCH" in
        develop|main|master) block "$FILE_PATH" "protected-branch" "$TOOL_NAME" ;;
      esac
    fi

    # D. ISSUE-IID / SCOPE — if .oe-scope exists, the worktree declared an
    #    issue+desc. Files written must be inside the worktree's declared
    #    scope path. We use the worktree toplevel as the legitimate scope.
    #    (No cross-file reflow; this is a light check.)
    SCOPE_FILE="$WT_TOP/.oe-scope"
    if [[ -f "$SCOPE_FILE" && -n "$WT_TOP" ]]; then
      SCOPE_DESC="$(grep -E '^#|desc:' "$SCOPE_FILE" 2>/dev/null | head -1 || true)"
      # The file is already inside WT_TOP (by construction of in_worktree),
      # so the scope check is satisfied by construction. We only use this
      # to surface scope context in blocked messages.
    fi

    # E. NO-STANDALONE-INFRA — block per-repo compose files that declare a
    #    shared-stack service. The singleton lives in oelite-stack/.
    if is_compose_filename "$FILE" && ! in_shared_stack "$FILE"; then
      payload_text=""
      [[ -f "$FILE" ]] && payload_text="$(cat "$FILE" 2>/dev/null || true)"
      payload_text+=$'\n'"$FILE_BODY"
      if compose_declares_shared_infra "$payload_text"; then
        block "$FILE_PATH" "standalone-infra" "$TOOL_NAME"
      fi
    fi

    exit 0
    ;;
esac

# ── Bash checks ─────────────────────────────────────────────────────────────
if [[ "$TOOL_NAME" != "Bash" && "$TOOL_NAME" != "bash" ]]; then
  exit 0
fi
[[ -z "$CMD" ]] && exit 0

# --- Per-target check, reusable for both redirect-scan and mutator-scan paths.
# Returns 0 (allow) or non-zero + sets block vars (via globals).
CURR_BRANCH=""
SCOPE_DESC=""
check_target_path() {
  local raw="$1" via="$2"
  [[ -z "$raw" ]] && return 0
  local abs
  abs="$(canon "$raw")"

  # Outside ROOT — allow (e.g. /tmp, /usr/local)
  [[ "$abs" != "$ROOT"/* ]] && return 0

  # Inside .claude/.opencode — allow
  in_ide_config "$abs" && return 0

  # NEW: Workspace-root protection — block AI git/write ops against the
  # workspace manifest repo (a bare `git commit` at root has no path target,
  # which is what makes the new workspace-root git gate necessary).
  if in_workspace_root "$abs"; then
    block "$raw" "workspace-root" "$via"
  fi

  # A. ROOT-WRITE — under ROOT but not in a scoped repo
  if ! in_scoped_repo "$abs"; then
    block "$raw" "root-write" "$via"
  fi

  # B. WORKTREE-PRESENT
  if ! in_worktree "$abs"; then
    block "$raw" "no-worktree" "$via"
  fi

  # C. PROTECTED-BRANCH
  local wt_top
  wt_top="$(worktree_toplevel "$abs")"
  if [[ -n "$wt_top" ]]; then
    CURR_BRANCH="$(cd "$wt_top" && git branch --show-current 2>/dev/null || echo "")"
    case "$CURR_BRANCH" in
      develop|main|master) block "$raw" "protected-branch" "$via" ;;
    esac
  fi
}

# --- Redirect scan (carry over from prevent-root-writes.sh, generalised).
extract_paths_from_redirects() {
  local s="$1" tok target stripped
  local want_target=0
  for tok in $s; do
    stripped="$tok"
    stripped="${stripped#\"}"; stripped="${stripped%\"}"
    stripped="${stripped#\'}"; stripped="${stripped%\'}"

    if [[ "$stripped" == of=* ]]; then
      target="${stripped#of=}"
      [[ -n "$target" ]] && echo "$target"
      continue
    fi

    if (( want_target )); then
      target="$stripped"
      want_target=0
      [[ -n "$target" ]] && echo "$target"
      continue
    fi

    if [[ "$stripped" == ">"  || "$stripped" == ">>" || \
          "$stripped" =~ ^[0-9]+\>$ || "$stripped" =~ ^[0-9]+\>\>$ || \
          "$stripped" == "&>" || "$stripped" == "&>>" ]]; then
      want_target=1
      continue
    fi

    if [[ "$stripped" =~ ^(\&|[0-9]+)?\>{1,2}([^>&].*)$ ]]; then
      target="${BASH_REMATCH[2]}"
      [[ -n "$target" ]] && echo "$target"
      continue
    fi
  done
}

# --- Mutator segment scan (also carry over; sed/awk -i added).
check_segment() {
  local segment="$1"
  local first second arg abs verb
  segment="${segment#"${segment%%[![:space:]]*}"}"
  segment="${segment%"${segment##*[![:space:]]}"}"
  [[ -z "$segment" ]] && return 0

  read -r first second _ <<<"$segment"
  verb="$first"
  case "$first" in
    sudo|command|nice|time|env|nohup) read -r verb second _ <<<"$second" 2>/dev/null || true ;;
  esac

  # Common mutators: explicit file arg(s).
  case "$verb" in
    mkdir|touch|rm|rmdir|cp|mv|install|rsync|tee|dd|truncate|ln)
      for arg in $segment; do
        case "$arg" in
          -*) continue ;;
          "$verb") continue ;;
          /*) ;;     # absolute path — keep
          *) continue ;;
        esac
        check_target_path "$arg" "Bash($verb)"
      done
      ;;
    # sed -i / --in-place: take the next non-flag, non-=expression arg as target.
    sed)
      local next_is_target=0
      for arg in $segment; do
        case "$arg" in
          sed) continue ;;
          -i*|-[!-]i|--in-place*) next_is_target=1; continue ;;
          -e|--expression|-f|--file|--regexp-extended) next_is_target=0; continue ;;
          -*) continue ;;
          /*)
            if (( next_is_target )); then
              check_target_path "$arg" "Bash(sed -i)"
              next_is_target=0
            fi
            ;;
        esac
      done
      ;;
    # awk -i inplace: same treatment.
    awk|gawk)
      local next_is_target=0
      for arg in $segment; do
        case "$arg" in
          awk|gawk) continue ;;
          -i*|--include*|-f|--file) next_is_target=1; continue ;;
          -*) continue ;;
          /*)
            if (( next_is_target )); then
              check_target_path "$arg" "Bash(awk -i)"
              next_is_target=0
            fi
            ;;
        esac
      done
      ;;
  esac
}

# Run redirect scan first.
while read -r p; do
  [[ -z "$p" ]] && continue
  check_target_path "$p" "Bash(redirect)"
done < <(extract_paths_from_redirects "$CMD")

# Run mutator scan across pipeline segments.
IFS='|' read -ra segs <<< "$CMD"
for segment in "${segs[@]}"; do
  check_segment "$segment"
done

# ── Gate E (Bash): block docker commands that would create a second instance ──
# The shared stack is managed only through oelite-stack.sh / the shared compose
# file. `docker run <shared-image>` and per-repo compose files are prohibited.
if [[ "$CMD" == *docker* ]]; then
  cmd_base_dir docker
fi

# ── Gate F (Bash): git mutations against the WORKSPACE root repo ────────────
# On converted machines $ROOT is itself a git repo (oelite/workspace). A bare
#   git add -A && git commit -m "..."   |   git push / reset / checkout
# writes through the git binary and carries NO file-path target, so the
# redirect/mutator scans above cannot see it. Block when the EFFECTIVE
# repository of the git command is the workspace root.
#
# Effective repo = the `git -C <path>` target when present, else the CWD in
# effect at the GIT COMMAND'S OWN POSITION (mirroring Gate E's per-segment
# handling). A final-directory resolver is wrong here: in
# `git add -A; cd .worktrees/<dir>` the git command runs at $PWD (root), but a
# single cmd_base_dir() call would report the post-cd directory and let the
# workspace-root mutation slip past the guard.
#
# Note: `git clone`/`git init` are deliberately NOT in the verb list — the
# workspace bootstrap flow (oelite-workspace.sh bootstrap) legitimately clones
# repos INTO the root.
GIT_MUTATION_VERBS='(add|commit|push|pull|reset|checkout|switch|restore|merge|rebase|cherry-pick|stash|apply|am|prune|clean|mv|rm)'

is_ws_git_cmd() {
  local re="(^|[[:space:];]|&&|\|\||&)git[[:space:]]+(-C[[:space:]]+[^[:space:]]+[[:space:]]+)?$GIT_MUTATION_VERBS([[:space:]]|$)"
  [[ "$CMD" =~ $re ]]
}

# Per-segment Gate F evaluation (invoked from cmd_base_dir with mode=git).
# Each git segment is judged at the CWD at its own position: a trailing `cd`
# cannot move an EARLIER git command out of the workspace root, and a relative
# `git -C <path>` resolves against that segment's CWD, not the final one.
# Comparison uses canon("$ROOT") so symlink-resolved CWDs (e.g. macOS
# /var/folders → /private/var/folders in mktemp fixtures) still match.
check_git_segment() {
  local segment="$1" base_dir="$2" target
  local re="(^|[[:space:];|&])git[[:space:]]+(-C[[:space:]]+[^[:space:]]+[[:space:]]+)?$GIT_MUTATION_VERBS([[:space:]]|$)"
  [[ "$segment" =~ $re ]] || return 0
  if [[ "$segment" =~ git[[:space:]]+-C[[:space:]]+([^[:space:]]+) ]]; then
    target="${BASH_REMATCH[1]}"
    [[ "$target" != /* ]] && target="$base_dir/$target"
  else
    target="$base_dir"
  fi
  if [[ "$(canon "$target")" == "$WS_ROOT_CANON" ]]; then
    block "$segment" "workspace-root-git" "Bash(git)"
  fi
}
# LEGACY-COMPAT: Gate F only applies when root is actually the workspace git
# repo. On unconverted machines root is not a repo — a bare `git commit` there
# fails inside git itself ("fatal: not a git repository"), so blocking is both
# unnecessary and would print a misleading message.
if [[ -e "$ROOT/.git" ]] && is_ws_git_cmd; then
  WS_ROOT_CANON="$(canon "$ROOT")"
  cmd_base_dir git
fi

# ── Gate G (Bash): block commands that can emit Kubernetes Secret VALUES ────
# Incidents #1048, #1051, #1902: agents ran kubectl reads over secret data maps
# and printed the values into session transcripts / MR comments. This gate
# blocks the dangerous shapes:
#   - kubectl ... secret ... -o yaml|json|wide           (full data-map dump)
#   - kubectl ... secret ... jsonpath / go-template / --template over .data
#   - kubectl ... describe secret ...                    (decoded hints)
#   - kubectl ... secret ... --raw <api-path>
#   - base64 -d / --decode fed with secret material
#   - direct reads of a *-secrets data map with a value-rendering reader
# Conservative: fires only when a secret SUBJECT and a value-emitting SHAPE
# are both present. Ordinary kubectl use (pods, `get secret` table, `-o name`)
# is unaffected. Companion pre-flight checker: scripts/oe-kubectl-guard.

# lowercase helper (bash-3.2-safe: no ${var,,} on old bash)
to_lower() { printf '%s' "$1" | tr '[:upper:]' '[:lower:]'; }

# (1) kubectl reading a secret resource with a value-emitting format.
# Regexes are stored in variables to avoid bash parsing issues with
# unquoted () in [[ =~ ]] (bash treats them as grouping, not regex).
is_kubectl_secret_dump() {
  local lc="$1"
  local re_kubectl='(^|[[:space:]|;&])kubectl[[:space:]]'
  local re_output='(-o|--output)[[:space:]]*=?[[:space:]]*(yaml|json|wide|yamlstream)'
  local re_describe='(^|[[:space:]|;&])describe([[:space:]]|$)'
  [[ "$lc" =~ $re_kubectl ]] || return 1
  [[ "$lc" == *secret* ]] || return 1
  # full data-map dump: -o yaml | json | wide | yamlstream (all spellings)
  if [[ "$lc" =~ $re_output ]]; then return 0; fi
  # selector over data: jsonpath / go-template / --template / custom-columns
  # that touches .data
  if [[ "$lc" == *data* ]]; then
    if [[ "$lc" == *jsonpath* || "$lc" == *go-template* || "$lc" == *--template* || "$lc" == *custom-columns* ]]; then return 0; fi
  fi
  # describe a secret (any option placement), or --raw API access on a secret
  if [[ "$lc" =~ $re_describe ]]; then return 0; fi
  if [[ "$lc" == *--raw* ]]; then return 0; fi
  return 1
}

# (2) base64-decode fed from secret material.
is_secret_base64_decode() {
  local lc="$1"
  local re_b64='base64[[:space:]]+(-d|--decode|-d=|--decode=)'
  [[ "$lc" == *base64* ]] || return 1
  [[ "$lc" =~ $re_b64 ]] || return 1
  # only when secret material is in scope (secret read, *-secrets resource,
  # a *_B64 secret variable, or a pipeline from a secret command)
  [[ "$lc" == *secret* || "$lc" == *_b64* ]] || return 1
  return 0
}

# (3) direct read of a *-secrets data map with a value-rendering reader.
is_secrets_map_read() {
  local lc="$1"
  local re_secrets='[a-z0-9_-]+-secrets'
  local re_reader='(^|[[:space:]|;&])(cat|bat|less|more|head|tail|xxd|base64|jq|yq)[[:space:]]'
  [[ "$lc" =~ $re_secrets ]] || return 1
  [[ "$lc" =~ $re_reader ]] || return 1
  return 0
}

CMD_LC="$(to_lower "$CMD")"
if is_kubectl_secret_dump "$CMD_LC" \
   || is_secret_base64_decode "$CMD_LC" \
   || is_secrets_map_read "$CMD_LC"; then
  block "$CMD" "secret-data-emit" "Bash(secret-data-map)"
fi

exit 0
