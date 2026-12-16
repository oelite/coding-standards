#!/bin/zsh
unsetopt xtrace
emulate -L zsh
set -euo pipefail

# Resolve the wrapper's directory from the file currently being sourced or
# executed (%x), NOT from $0: when sourced from a shell that unsets
# FUNCTION_ARGZERO ($0 is not the file path), $0:A:h resolves wrongly and the
# env loader is never found, so `help` prints nothing. Fixes #301.
SCRIPT_DIR="${${(%):-%x}:A:h}"
ALL_AGENTS=(emma marcus daniel sophia jonathan olivia ethan maya victor grace felix isabella)

# #217 D1: a `--substitute-reviewer` may only name a verdict-capable reviewer.
# This is deliberately narrower than ALL_AGENTS: emma is the merge authority and
# cannot consent for itself; victor is not verdict-capable (not in the
# verdict-gate ROSTER); daniel/sophia/jonathan/ethan/isabella are not reviewing
# roles. The substitute must be one of these five — enforced at flag parse AND
# inside the gate against the API-reported MR author.
VERDICT_SUBSTITUTE_ROSTER=(grace maya olivia marcus felix)
is_verdict_substitute() {
  local candidate="$1" member
  for member in "${VERDICT_SUBSTITUTE_ROSTER[@]}"; do
    [[ "$candidate" == "$member" ]] && return 0
  done
  return 1
}

typeset -A AGENT_IDS AGENT_USERNAMES AGENT_EMAILS AGENT_DISPLAY_NAMES
AGENT_IDS=(emma 7 marcus 8 daniel 6 sophia 9 jonathan 10 olivia 11 ethan 12 maya 13 victor 14 grace 15 felix 16 isabella 17)
AGENT_USERNAMES=(emma emma.phanes marcus marcus.phanes daniel daniel.phanes sophia sophia.phanes jonathan jonathan.phanes olivia olivia.phanes ethan ethan.phanes maya maya.phanes victor victor.phanes grace grace.phanes felix felix.phanes isabella isabella.phanes)
AGENT_EMAILS=(emma emma@phanes.ltd marcus marcus@phanes.ltd daniel daniel@phanes.ltd sophia sophia@phanes.ltd jonathan jonathan@phanes.ltd olivia olivia@phanes.ltd ethan ethan@phanes.ltd maya maya@phanes.ltd victor victor@phanes.ltd grace grace@phanes.ltd felix felix@phanes.ltd isabella isabella@phanes.ltd)
AGENT_DISPLAY_NAMES=(emma Emma marcus Marcus daniel Daniel sophia Sophia jonathan Jonathan olivia Olivia ethan Ethan maya Maya victor Victor grace Grace felix Felix isabella Isabella)

# Validate caller input before the credential loader runs: a stale or cold
# Keychain cache makes that loader perform `/user` network checks, so an
# invalid request must never reach it. The caller owns the parsed arrays.
approvals_set_parse_args() {
  local project_path="${1:-}" agent="${2:-}" required="${3:-}"
  local LC_ALL=C
  if [[ ! "$project_path" =~ '^[A-Za-z0-9_][A-Za-z0-9_.-]*(/[A-Za-z0-9_][A-Za-z0-9_.-]*)+$' ]]; then
    echo "[ERROR] approvals-set requires a namespaced project path." >&2
    return 1
  fi
  if [[ ! "$required" =~ '^(0|[1-9][0-9]?|100)$' ]]; then
    echo "[ERROR] approvals_required must be a canonical decimal integer in 0..100." >&2
    return 1
  fi
  if [[ -z "$agent" || -z "${AGENT_IDS[$agent]:-}" ]]; then
    echo "[ERROR] approvals-set: unknown agent." >&2
    return 1
  fi
  shift 3
  local flag state field on_value value
  while (( $# > 0 )); do
    flag="$1"
    state="${2:-}"
    case "$flag" in
      --reset-approvals-on-push) field=retain_approvals_on_push; on_value=false ;;
      --disable-overriding-approvers-per-mr) field=allow_overrides_to_approver_list_per_merge_request; on_value=false ;;
      --merge-request-author-approval) field=allow_author_approval; on_value=true ;;
      --merge-requests-disable-committers-approval) field=allow_committer_approval; on_value=false ;;
      *) echo "[ERROR] Unknown approvals-set option; see help." >&2; return 1 ;;
    esac
    case "$state" in
      on) value="$on_value" ;;
      off) [[ "$on_value" == true ]] && value=false || value=true ;;
      *) echo "[ERROR] $flag requires 'on' or 'off'." >&2; return 1 ;;
    esac
    if (( ${keys[(Ie)$field]} )); then
      echo "[ERROR] Duplicate approvals-set option: $flag." >&2
      return 1
    fi
    keys+=("$field")
    desired+=("$value")
    shift 2
  done
  return 0
}

if [[ "${1:-}" == approvals-set ]]; then
  ( typeset -a keys=() desired=(); approvals_set_parse_args "${@[2,-1]}" ) || exit 1
fi

# #190 AC3: project-approvals-set is the sanctioned writer for the per-repo
# approval floor. Parse arguments AND the caller identity before the
# credential loader runs: a stale or cold Keychain cache makes that loader
# perform `/user` network checks, so a non-emma caller must be refused with
# ZERO requests (arguably the whole point of the emma-only rule).
project_approvals_set_parse_args() {
  local project_path="${1:-}"
  local LC_ALL=C
  if [[ ! "$project_path" =~ '^[A-Za-z0-9_][A-Za-z0-9_.-]*(/[A-Za-z0-9_][A-Za-z0-9_.-]*)+$' ]]; then
    echo "[ERROR] project-approvals-set requires a namespaced project path (e.g. oelite/helios/kortex)." >&2
    return 1
  fi
  shift
  if [[ -n "${1:-}" && "${1:-}" != --* ]]; then
    agent="${1:-}"
    shift
  fi
  if [[ -z "$agent" || -z "${AGENT_IDS[$agent]:-}" ]]; then
    echo "[ERROR] project-approvals-set: unknown agent." >&2
    return 1
  fi
  # Identity gate before ANY request, including loader startup requests.
  if [[ "$agent" != emma ]]; then
    echo "[ERROR] project-approvals-set is Emma-only (issue #190 AC3): '$agent' cannot change per-repo approval floors. No request was sent." >&2
    return 1
  fi
  local flag value
  while (( $# > 0 )); do
    flag="$1"
    case "$flag" in
      --required|--reset-on-push|--expect-current-required)
        value="${2:-}"
        if [[ -z "$value" || "$value" == --* ]]; then
          echo "[ERROR] project-approvals-set: $flag requires a value." >&2
          return 1
        fi
        ;;
      --i-understand-ungoverned)
        value="" ;;
      *) echo "[ERROR] Unknown project-approvals-set option: $flag. See help." >&2; return 1 ;;
    esac
    case "$flag" in
      --required)
        if [[ ! "$value" =~ '^(0|[1-9][0-9]?|100)$' ]]; then
          echo "[ERROR] project-approvals-set: --required must be a canonical decimal integer in 0..100." >&2
          return 1
        fi
        if [[ "$seen_required" == 1 ]]; then
          echo "[ERROR] Duplicate project-approvals-set option: --required." >&2
          return 1
        fi
        seen_required=1
        required="$value" ;;
      --reset-on-push)
        case "$value" in
          true|false) ;;
          *) echo "[ERROR] project-approvals-set: --reset-on-push accepts 'true' or 'false'." >&2; return 1 ;;
        esac
        if [[ "$seen_reset" == 1 ]]; then
          echo "[ERROR] Duplicate project-approvals-set option: --reset-on-push." >&2
          return 1
        fi
        seen_reset=1
        reset="$value"; reset_given=1 ;;
      --expect-current-required)
        if [[ ! "$value" =~ '^(0|[1-9][0-9]?|100)$' ]]; then
          echo "[ERROR] project-approvals-set: --expect-current-required must be a canonical decimal integer in 0..100." >&2
          return 1
        fi
        if [[ "$seen_expect" == 1 ]]; then
          echo "[ERROR] Duplicate project-approvals-set option: --expect-current-required." >&2
          return 1
        fi
        seen_expect=1
        expect="$value" ;;
      --i-understand-ungoverned)
        if [[ "$ungoverned" == 1 ]]; then
          echo "[ERROR] Duplicate project-approvals-set option: --i-understand-ungoverned." >&2
          return 1
        fi
        ungoverned=1 ;;
    esac
    case "$flag" in
      --required|--reset-on-push|--expect-current-required) shift 2 ;;
      *) shift ;;
    esac
  done
  if [[ "$seen_required" != 1 ]]; then
    echo "[ERROR] project-approvals-set: --required <n> is mandatory." >&2
    return 1
  fi
  return 0
}

if [[ "${1:-}" == project-approvals-set ]]; then
  ( typeset agent="emma" required="" reset="" reset_given=0 expect="" ungoverned=0 seen_required=0 seen_reset=0 seen_expect=0
    project_approvals_set_parse_args "${@[2,-1]}" ) || exit 1
fi

# ── #306: protected-tag protection writer (oelite/helios/nexus#243 AC2) ────
# Syntax:
#   protected-tags-set <project> [agent] --tag <name> --create-access-level <0|30|40>
#
# Creates a protected-tag rule so that only the named access level may create
# tags matching <name>. Level 0 (No one) is the gate that closes the
# historical-commit deploy path: the in-repo `rules:` guard in a NEW commit
# cannot retroactively change an OLD commit's CI config, so a tag named `uat`
# on such a commit would still run its old deploy job. Only the rule that
# decides who may create the tag at all closes that path.
#
# Emma-only, matching the sanctioned posture for server-state writes
# (mr-merge, project-approvals-set). Parsing runs BEFORE the credential loader
# so a non-emma caller is refused with ZERO requests. Path/tag matching uses
# core zsh globs rather than the `=~` operator, which loads zsh/regex (#240).
protected_tags_set_parse_args() {
  local project_path="${1:-}"
  local LC_ALL=C
  if [[ -z "$project_path" || "$project_path" != */* ||
        "$project_path" == /* || "$project_path" == */ ||
        "$project_path" == *//* || "$project_path" == *[^A-Za-z0-9_./-]* ]]; then
    echo "[ERROR] protected-tags-set requires a namespaced project path (e.g. oelite/helios/nexus)." >&2
    return 1
  fi
  shift
  if [[ -n "${1:-}" && "${1:-}" != --* ]]; then
    agent="${1:-}"
    shift
  fi
  if [[ -z "$agent" || -z "${AGENT_IDS[$agent]:-}" ]]; then
    echo "[ERROR] protected-tags-set: unknown agent." >&2
    return 1
  fi
  # Identity gate before ANY request, including loader startup requests.
  if [[ "$agent" != emma ]]; then
    echo "[ERROR] protected-tags-set is Emma-only (nexus #243 AC2 tag-protection gate): '$agent' cannot change protected tags. No request was sent." >&2
    return 1
  fi
  local flag value
  while (( $# > 0 )); do
    flag="$1"
    case "$flag" in
      --tag|--create-access-level)
        value="${2:-}"
        if [[ -z "$value" || "$value" == --* ]]; then
          echo "[ERROR] protected-tags-set: $flag requires a value." >&2
          return 1
        fi ;;
      *) echo "[ERROR] Unknown protected-tags-set option: $flag. See help." >&2; return 1 ;;
    esac
    case "$flag" in
      --tag)
        if [[ "$seen_tag" == 1 ]]; then
          echo "[ERROR] Duplicate protected-tags-set option: --tag." >&2
          return 1
        fi
        seen_tag=1
        if (( ${#value} > 255 )); then
          echo "[ERROR] protected-tags-set: --tag must be 1..255 characters." >&2
          return 1
        fi
        # The allowlist below also guarantees the name needs no JSON escaping
        # in the POST body (no quote, backslash, or control character).
        if [[ "$value" == *[^A-Za-z0-9._/-]* ]]; then
          echo "[ERROR] protected-tags-set: --tag may contain only letters, digits, '.', '_', '/' and '-' (no whitespace or control characters)." >&2
          return 1
        fi
        case "$value" in
          -*|.|..|/*|*/|*//*|*..*)
            echo "[ERROR] protected-tags-set: --tag '$value' is not a valid git tag name." >&2
            return 1 ;;
        esac
        tag_name="$value" ;;
      --create-access-level)
        if [[ "$seen_level" == 1 ]]; then
          echo "[ERROR] Duplicate protected-tags-set option: --create-access-level." >&2
          return 1
        fi
        seen_level=1
        case "$value" in
          0|30|40) ;;
          *)
            echo "[ERROR] protected-tags-set: --create-access-level must be 0 (No one), 30 (Developer) or 40 (Maintainer)." >&2
            return 1 ;;
        esac
        create_level="$value" ;;
    esac
    shift 2
  done
  if [[ "$seen_tag" != 1 ]]; then
    echo "[ERROR] protected-tags-set: --tag <name> is mandatory." >&2
    return 1
  fi
  if [[ "$seen_level" != 1 ]]; then
    echo "[ERROR] protected-tags-set: --create-access-level <0|30|40> is mandatory." >&2
    return 1
  fi
  return 0
}

if [[ "${1:-}" == protected-tags-set ]]; then
  ( typeset agent="emma" tag_name="" create_level="" seen_tag=0 seen_level=0
    protected_tags_set_parse_args "${@[2,-1]}" ) || exit 1
fi

# ── #314: protected project CI/CD variable upsert writer ────────────────────
# Syntax:
#   project-variable-set <project> [agent] --key <NAME>
#     (--value <V> | --value-stdin | --value-env <VARNAME>)
#     [--protected true|false] [--masked true|false] [--environment-scope <env>]
#
# Emma-only, matching the sanctioned posture for server-state writes
# (mr-merge, project-approvals-set, protected-tags-set). Parsing runs BEFORE the
# credential loader so a non-emma caller is refused with ZERO requests.
#
# Upsert semantics: POST /projects/:id/variables first; when GitLab answers
# HTTP 400 with its duplicate-key marker ("has already been taken") the command
# PUTs /projects/:id/variables/:key instead and names which path it took.
#
# Output is value-free: neither the variable value nor the raw response body is
# ever echoed. The value may ride argv ONLY while --masked is false; a secret
# value must use --value-stdin or --value-env because argv leaks through shell
# history and process listings (#160), so --masked true combined with --value
# is refused before any request. Defaults: --protected true, --masked false
# (epoch counters are not secrets).
project_variable_set_parse_args() {
  local project_path="${1:-}"
  local LC_ALL=C
  if [[ -z "$project_path" || "$project_path" != */* ||
        "$project_path" == /* || "$project_path" == */ ||
        "$project_path" == *//* || "$project_path" == *[^A-Za-z0-9_./-]* ]]; then
    echo "[ERROR] project-variable-set requires a namespaced project path (e.g. oelite/helios/kortex)." >&2
    return 1
  fi
  shift
  if [[ -n "${1:-}" && "${1:-}" != --* ]]; then
    agent="${1:-}"
    shift
  fi
  if [[ -z "$agent" || -z "${AGENT_IDS[$agent]:-}" ]]; then
    echo "[ERROR] project-variable-set: unknown agent." >&2
    return 1
  fi
  # Identity gate before ANY request, including loader startup requests.
  if [[ "$agent" != emma ]]; then
    echo "[ERROR] project-variable-set is Emma-only (issue #314): '$agent' cannot change project CI variables. No request was sent." >&2
    return 1
  fi
  local flag value
  while (( $# > 0 )); do
    flag="$1"
    case "$flag" in
      --key|--value|--value-env|--protected|--masked|--environment-scope)
        value="${2:-}"
        if [[ -z "$value" || "$value" == --* ]]; then
          echo "[ERROR] project-variable-set: $flag requires a value." >&2
          return 1
        fi ;;
      --value-stdin)
        value="" ;;
      *) echo "[ERROR] Unknown project-variable-set option: $flag. See help." >&2; return 1 ;;
    esac
    case "$flag" in
      --key)
        if [[ "$seen_key" == 1 ]]; then
          echo "[ERROR] Duplicate project-variable-set option: --key." >&2
          return 1
        fi
        seen_key=1
        if (( ${#value} > 255 )); then
          echo "[ERROR] project-variable-set: --key must be 1..255 characters." >&2
          return 1
        fi
        # The allowlist below also guarantees the key needs no JSON escaping in
        # the request body (no quote, backslash, or control character).
        if [[ "$value" == *[^A-Za-z0-9_]* ]]; then
          echo "[ERROR] project-variable-set: --key may contain only A-Z, a-z, 0-9 and '_' (GitLab variable key constraint)." >&2
          return 1
        fi
        var_key="$value" ;;
      --value|--value-stdin|--value-env)
        if [[ "$seen_value_source" == 1 && "$value_source" != none ]]; then
          echo "[ERROR] project-variable-set: pass exactly one value source (--value, --value-stdin or --value-env)." >&2
          return 1
        fi
        seen_value_source=1
        case "$flag" in
          --value)       value_source=argv; var_value="$value" ;;
          --value-stdin) value_source=stdin ;;
          --value-env)   value_source=env; value_env_name="$value" ;;
        esac ;;
      --protected)
        case "$value" in
          true|false) ;;
          *) echo "[ERROR] project-variable-set: --protected accepts 'true' or 'false'." >&2; return 1 ;;
        esac
        if [[ "$seen_protected" == 1 ]]; then
          echo "[ERROR] Duplicate project-variable-set option: --protected." >&2
          return 1
        fi
        seen_protected=1
        protected="$value" ;;
      --masked)
        case "$value" in
          true|false) ;;
          *) echo "[ERROR] project-variable-set: --masked accepts 'true' or 'false'." >&2; return 1 ;;
        esac
        if [[ "$seen_masked" == 1 ]]; then
          echo "[ERROR] Duplicate project-variable-set option: --masked." >&2
          return 1
        fi
        seen_masked=1
        masked="$value" ;;
      --environment-scope)
        if [[ "$seen_scope" == 1 ]]; then
          echo "[ERROR] Duplicate project-variable-set option: --environment-scope." >&2
          return 1
        fi
        seen_scope=1
        if (( ${#value} > 255 )); then
          echo "[ERROR] project-variable-set: --environment-scope must be 1..255 characters." >&2
          return 1
        fi
        if [[ "$value" == *[^[:print:]]* ]]; then
          echo "[ERROR] project-variable-set: --environment-scope may not contain control characters." >&2
          return 1
        fi
        if [[ "${value#[[:space:]]}" != "$value" || "${value%[[:space:]]}" != "$value" ]]; then
          echo "[ERROR] project-variable-set: --environment-scope may not start or end with whitespace." >&2
          return 1
        fi
        env_scope="$value" ;;
    esac
    case "$flag" in
      --value-stdin) shift ;;
      *) shift 2 ;;
    esac
  done
  if [[ "$seen_key" != 1 ]]; then
    echo "[ERROR] project-variable-set: --key <NAME> is mandatory." >&2
    return 1
  fi
  if [[ "$value_source" == none ]]; then
    echo "[ERROR] project-variable-set: a value source is mandatory (--value <V>, --value-stdin or --value-env <VARNAME>)." >&2
    return 1
  fi
  return 0
}

if [[ "${1:-}" == project-variable-set ]]; then
  ( typeset agent="emma" var_key="" var_value="" value_source="none" value_env_name=""
    protected="true" masked="false" env_scope=""
    seen_key=0 seen_value_source=0 seen_protected=0 seen_masked=0 seen_scope=0
    project_variable_set_parse_args "${@[2,-1]}" ) || exit 1
fi

# ── Durable identity audit (#254) ──────────────────────────────────────────
# The wrapper selects its credential from an agent-name argument and holds all
# twelve PATs, so a recorded approval proves only that two NAMES consented, not
# that two PEOPLE did. This block writes the durable, append-only local record
# of every identity-bearing action: UTC timestamp, subcommand, claimed
# identity, invoking session id, target, and the outcome.
#
# Two lines are appended per action: an `attempt` line BEFORE any API call (so
# the intent survives a killed process or a crashed request) and an `outcome`
# line after the call. The read-back command coalesces the pair by attempt id.
# Neither writer accepts token material as an input, so a PAT value can never
# reach the log. The log directory is created 0700 and the file 0600.
#
# A log that cannot be written refuses the action before any request: the audit
# record is a precondition of identity-bearing work, not a best-effort extra.
# The target must be a REGULAR file: a device (/dev/null), FIFO, directory or
# symlink is refused before any request, so a target that discards the record
# is never treated as success (Maya 142804 / #254).
ID_AUDIT_FIELD_MAX=160

identity_audit_path() {
  if [[ -n "${OELITE_IDENTITY_AUDIT:-}" ]]; then
    print -r -- "$OELITE_IDENTITY_AUDIT"
    return 0
  fi
  local base="${XDG_STATE_HOME:-}"
  if [[ -z "$base" ]]; then
    if [[ -z "${HOME:-}" ]]; then
      return 1
    fi
    base="$HOME/.local/state"
  fi
  print -r -- "$base/oelite/identity-audit.log"
}

# Defence in depth: fields are flattened to one line and stripped of control
# characters and the field separator before they can reach the log.
identity_audit_sanitize() {
  local value="${1:-}"
  value="${value//$'\n'/ }"
  value="${value//$'\r'/ }"
  value="${value//$'\t'/ }"
  value="${value//\|/\/}"
  value="$(printf '%s' "$value" | LC_ALL=C tr -d '[:cntrl:]')"
  print -r -- "${value[1,${ID_AUDIT_FIELD_MAX}]}"
}

identity_audit_now() {
  date -u '+%Y-%m-%dT%H:%M:%SZ'
}

# Durable identity audit (#254) — the writer must record to a REGULAR file.
# A caller who can set OELITE_IDENTITY_AUDIT may point it at /dev/null, a FIFO,
# a directory, or a symlink; the old `print >> path` treated a write to /dev/null
# as success and discarded the record, and a FIFO blocked the wrapper. The writer
# now refuses every target that is not a regular file, so an unaudited action is
# never permitted. The open uses O_NOFOLLOW + O_NONBLOCK so the refusal is
# atomic: no symlink is followed and no FIFO can block (Maya 142804 / #254).
# python3 is already a hard dependency of the wrapper (json_get), so this adds
# no new runtime dependency.
identity_audit_write() {
  local line="$1" log log_dir rc=0
  log="$(identity_audit_path)" || return 1
  [[ -n "$log" ]] || return 1
  log_dir="${log:h}"
  if [[ -n "$log_dir" && "$log_dir" != "." ]]; then
    if [[ ! -d "$log_dir" ]]; then
      # Only tighten a directory this writer creates. A pre-existing directory
      # (e.g. $HOME when OELITE_IDENTITY_AUDIT=$HOME/x.log) is never chmodded.
      ( umask 077; mkdir -p -- "$log_dir" ) 2>/dev/null || return 1
      chmod 700 -- "$log_dir" 2>/dev/null || true
    fi
  fi
  print -r -- "$line" | python3 -c '
import os, stat, sys
path = sys.argv[1]
data = sys.stdin.buffer.read()
# Refuse a pre-existing target that is not a regular file. A FIFO is refused
# here WITHOUT opening it, so it can never block the caller.
try:
    st = os.lstat(path)
    if not stat.S_ISREG(st.st_mode):
        sys.exit(3)   # device (/dev/null), FIFO, directory, socket, symlink
except FileNotFoundError:
    st = None
except OSError:
    sys.exit(3)
flags = os.O_WRONLY | os.O_CREAT | os.O_APPEND | os.O_NONBLOCK
flags |= getattr(os, "O_NOFOLLOW", 0)
try:
    fd = os.open(path, flags, 0o600)
except OSError:
    sys.exit(3)
try:
    if not stat.S_ISREG(os.fstat(fd).st_mode):
        sys.exit(3)   # raced to a non-regular target between lstat and open
    os.fchmod(fd, 0o600)
    os.write(fd, data)
finally:
    os.close(fd)
' "$log" 2>/dev/null || rc=$?
  (( rc == 0 )) || return 1
  return 0
}

identity_audit_session() {
  local session="${OPENCODE_SESSION_ID:-${CLAUDE_CODE_SESSION_ID:-${CLAUDE_SESSION_ID:-${OELITE_SESSION_ID:-}}}}"
  [[ -n "$session" ]] || session="-"
  identity_audit_sanitize "$session"
}

# Field admission (Grace review of !280): the log accepts FIELDS, not free text.
# A subcommand must be one of the enumerated audited commands; the claimed
# identity and the target must match token shapes that cannot carry a note body,
# a URL credential or a PAT. Rejection happens BEFORE the append, so a caller
# cannot smuggle prose or secret material into the record via sanitisation.
# The identity is deliberately a claimed-name token rather than an enumeration:
# recording an UNKNOWN claimed identity (an impersonation attempt) is the point.
id_audit_cmd_allowed() {
  case "${1:-}" in
    issue-comment|issue-status|mr-create|mr-comment|mr-note-edit|mr-approve) return 0 ;;
    mr-unapprove|mr-merge|mr-close|mr-auto-approve) return 0 ;;
    mr-reopen|pipeline-job-cancel) return 0 ;;
    project-variable-set) return 0 ;;
  esac
  return 1
}

id_audit_identity_allowed() {
  [[ "${1:-}" =~ '^[A-Za-z0-9._-]{1,64}$' ]]
}

id_audit_target_allowed() {
  [[ "${1:-}" =~ '^[A-Za-z0-9._/@#!<>-]+( [A-Za-z0-9._/@#!<>-]+)*$' ]]
}

id_audit_outcome_allowed() {
  case "${1:-}" in
    ok|failed|refused|pending) return 0 ;;
  esac
  return 1
}

# identity_audit_begin <subcommand> <identity> <target> — prints the attempt id
# on success, returns non-zero (and refuses the action) when the record cannot
# be written.
identity_audit_begin() {
  local sub="$1" identity="$2" target="$3"
  local ts attempt line
  if ! id_audit_cmd_allowed "$sub" || ! id_audit_identity_allowed "$identity" || ! id_audit_target_allowed "$target"; then
    echo "[ERROR] Identity audit refused: the audit fields are not admissible for this action (identity_audit_field_rejected). No API request was sent; the audit record accepts enumerated commands and token-shaped identity/target fields only." >&2
    return 1
  fi
  ts="$(identity_audit_now)"
  attempt="${ts//[^0-9]/}-$$-${RANDOM}"
  line="$ts|attempt=$attempt|event=attempt|cmd=$(identity_audit_sanitize "$sub")|identity=$(identity_audit_sanitize "$identity")|session=$(identity_audit_session)|target=$(identity_audit_sanitize "$target")"
  if ! identity_audit_write "$line"; then
    echo "[ERROR] Identity audit unavailable: the durable audit record could not be written for '$sub' as '$identity' (identity_audit_unavailable). No API request was sent. The audit target must be a regular file that accepts appends: a device (/dev/null), FIFO, directory or symlink is refused, as is an unwritable path. Set OELITE_IDENTITY_AUDIT to a regular file path." >&2
    return 1
  fi
  print -r -- "$attempt"
}

# identity_audit_finish <attempt-id> <outcome> — never fails the action; a
# missing outcome line leaves the attempt visible as `pending`.
identity_audit_finish() {
  local attempt="$1" outcome="$2"
  local ts
  id_audit_outcome_allowed "$outcome" || outcome="failed"
  ts="$(identity_audit_now)"
  if ! identity_audit_write "$ts|attempt=$attempt|event=outcome|outcome=$(identity_audit_sanitize "$outcome")"; then
    echo "[WARN] Identity audit: the outcome of attempt $attempt could not be appended." >&2
  fi
  return 0
}

# identity_audit_run <subcommand> <identity> <target> <function> [args...] —
# records the attempt, runs the existing command body unchanged, then records
# the outcome. Existing decision logic is not touched.
identity_audit_run() {
  local sub="$1" identity="$2" target="$3" fn="$4"
  shift 4
  local audit_id rc=0 outcome
  audit_id="$(identity_audit_begin "$sub" "$identity" "$target")" || return 1
  "$fn" "$@" || rc=$?
  outcome="failed"
  if (( rc == 0 )); then
    outcome="ok"
  fi
  identity_audit_finish "$audit_id" "$outcome"
  return $rc
}

mr_merge_validate_agent() {
  local agent="$1" mr_iid="$2"
  if [[ -z "${AGENT_IDS[$agent]:-}" ]]; then
    echo "[ERROR] Unknown agent: $agent" >&2
    echo "Valid agents: ${(j:, :)ALL_AGENTS}" >&2
    return 1
  fi
  if [[ "$agent" != emma ]]; then
    echo "[ERROR] mr-merge is Emma-only (issue #138): '$agent' cannot merge MR !$mr_iid. No request was sent." >&2
    echo "[HINT] Record independent approvals via mr-approve, then request the merge under the emma identity." >&2
    return 1
  fi
}

# Refuse unauthorized declarations before the loader can make startup requests.
# #190d: argument-order disambiguation. `mr-merge <iid> <agent> ...` puts an
# integer IID in the project slot and a known agent name in the IID slot; report
# the correct order instead of a misleading "Unknown agent" diagnostic.
if [[ "${1:-}" == mr-merge && "${2:-}" =~ ^[1-9][0-9]*$ && -n "${AGENT_IDS[${3:-}]:-}" ]]; then
  echo "[ERROR] argument order: use mr-merge <project> <iid> [agent]" >&2
  exit 1
fi
if [[ "${1:-}" == mr-merge && -n "${4:-}" && "${4:-}" != -* ]]; then
  # Grace/Maya review of !280: a non-emma identity attempting mr-merge is
  # refused HERE, before the audit hook in cmd_mr_merge could run, so the most
  # impersonation-sensitive action left no trace. The refusal now writes a
  # durable attempt+outcome pair naming the claimed identity and target before
  # exiting. A legitimate emma merge records its own pair in cmd_mr_merge, so
  # this path adds records only for the refusal and never double-records.
  if ! mr_merge_validate_agent "$4" "$3"; then
    audit_id="$(identity_audit_begin "mr-merge" "$4" "${2:-} !${3:-}")" || true
    [[ -n "$audit_id" ]] && identity_audit_finish "$audit_id" refused
    exit 1
  fi
fi

# Read-only, value-free view of the audit log. Runs before the credential
# loader (below) so it needs no PAT and makes no network request.
identity_audit_cli() {
  local last=20 filter_identity="" filter_target=""
  while (( $# > 0 )); do
    case "$1" in
      --last)
        if [[ ! "${2:-}" =~ '^[1-9][0-9]*$' ]]; then
          echo "[ERROR] identity-audit: --last requires a positive integer" >&2
          return 1
        fi
        last="$2"; shift 2 ;;
      --identity)
        if [[ -z "${2:-}" ]]; then
          echo "[ERROR] identity-audit: --identity requires a value" >&2
          return 1
        fi
        filter_identity="$2"; shift 2 ;;
      --target)
        if [[ -z "${2:-}" ]]; then
          echo "[ERROR] identity-audit: --target requires a value" >&2
          return 1
        fi
        filter_target="$2"; shift 2 ;;
      -h|--help)
        print -r -- "Usage: oelite-gitlab.sh identity-audit [--last N] [--identity NAME] [--target SUBSTRING]"
        return 0 ;;
      *)
        echo "[ERROR] identity-audit: unknown option: $1" >&2
        return 1 ;;
    esac
  done

  local log
  if ! log="$(identity_audit_path)"; then
    echo "[ERROR] identity-audit: no audit log path available (set OELITE_IDENTITY_AUDIT or HOME/XDG_STATE_HOME)." >&2
    return 1
  fi
  if [[ ! -f "$log" ]]; then
    echo "No identity audit log at $log (no identity-bearing action has been recorded)."
    return 0
  fi

  awk -F'|' -v last="$last" -v fid="$filter_identity" -v ftgt="$filter_target" '
    function fval(line, name,   n, i, a) {
      n = split(line, a, "|")
      for (i = 1; i <= n; i++) {
        if (index(a[i], name "=") == 1) return substr(a[i], length(name) + 2)
      }
      return ""
    }
    {
      id = fval($0, "attempt")
      if (id == "") next
      ev = fval($0, "event")
      if (!(id in seen)) {
        seen[id] = 1
        order[++count] = id
        ts[id] = $1
        outcome[id] = "pending"
      }
      if (ev == "attempt") {
        cmd[id] = fval($0, "cmd")
        ident[id] = fval($0, "identity")
        sess[id] = fval($0, "session")
        tgt[id] = fval($0, "target")
      } else if (ev == "outcome") {
        outcome[id] = fval($0, "outcome")
      }
    }
    END {
      m = 0
      for (i = 1; i <= count; i++) {
        id = order[i]
        if (fid != "" && ident[id] != fid) continue
        if (ftgt != "" && index(tgt[id], ftgt) == 0) continue
        matched[++m] = id
      }
      start = m - last + 1
      if (start < 1) start = 1
      printf "%-20s  %-14s  %-10s  %-24s  %-40s  %s\n", "TIMESTAMP", "SUBCOMMAND", "IDENTITY", "SESSION", "TARGET", "OUTCOME"
      for (i = start; i <= m; i++) {
        id = matched[i]
        printf "%-20s  %-14s  %-10s  %-24s  %-40s  %s\n", ts[id], cmd[id], ident[id], sess[id], tgt[id], outcome[id]
      }
    }
  ' "$log"
}

# Identity audit is read-only and credential-free: dispatch it before the
# loader so a log query never triggers PAT validation or a network request.
if [[ "${1:-}" == identity-audit ]]; then
  shift
  if identity_audit_cli "$@"; then exit 0; else exit 1; fi
fi

source "$SCRIPT_DIR/oelite-gitlab-env.sh" || {
  echo "[ERROR] Failed to source oelite-gitlab-env.sh" >&2
  exit 1
}

_API_RESPONSE=""
_API_STATUS=""
_API_HEADERS=""

json_get() {
  # Robust extraction of a top-level key from a GitLab API JSON response.
  # Fixes the cosmetic JSONDecodeError from issue #78: the previous
  # character-loop escape handler compared against a DOUBLE backslash
  # ("\\\\") so single-backslash escapes (e.g. \" in titles/descriptions)
  # desynchronized the string-state machine and raised a traceback even
  # though the calling operation succeeded. Strategy: try plain
  # json.loads first (GitLab normally returns valid JSON); fall back to a
  # correct repair pass that escapes raw control characters INSIDE string
  # literals only; on any remaining failure print the default silently.
  python3 -c '
import sys, json
raw = sys.stdin.read()
key = sys.argv[1] if len(sys.argv) > 1 else ""
default = sys.argv[2] if len(sys.argv) > 2 else ""

def emit(value):
    if value is None:
        print(default)
    elif isinstance(value, (dict, list)):
        print(json.dumps(value))
    else:
        print(value)
    sys.exit(0)

if not raw or not raw.strip():
    emit(None)

def repair(s):
    # Escape raw control chars (newline/tab/CR) that appear inside JSON
    # string literals; leave everything outside strings untouched.
    out = []
    in_str = False
    esc = False
    for ch in s:
        if esc:
            out.append(ch)
            esc = False
        elif ch == chr(92):  # backslash
            out.append(ch)
            esc = True
        elif ch == chr(34):  # double quote
            in_str = not in_str
            out.append(ch)
        elif in_str and ch in (chr(10), chr(13), chr(9)):
            out.append(json.dumps(ch)[1:-1])
        else:
            out.append(ch)
    return "".join(out)

data = None
for candidate in (raw, repair(raw)):
    try:
        data = json.loads(candidate)
        break
    except (ValueError, TypeError):
        continue

if not isinstance(data, dict):
    emit(None)
emit(data.get(key))
' "$1" "$2"
}

json_encode_value() {
  printf '%s' "$1" | python3 -c "import json,sys; print(json.dumps(sys.stdin.read()))"
}

# Defensive scalar extraction from a JSON object response (issue #78 AC-6).
# Reads stdin, prints <key>'s value (or <default> if absent). Any parse
# failure (empty body, non-JSON, array/null payload) prints the default
# instead of emitting a cosmetic JSONDecodeError traceback.
json_scalar() {
  python3 -c '
import sys, json
raw = sys.stdin.read()
key = sys.argv[1] if len(sys.argv) > 1 else ""
default = sys.argv[2] if len(sys.argv) > 2 else ""
try:
    data = json.loads(raw) if raw and raw.strip() else None
    if isinstance(data, dict):
        value = data.get(key)
        if value is None:
            print(default)
        elif isinstance(value, (dict, list)):
            print(json.dumps(value))
        elif isinstance(value, bool):
            print(str(value).lower())
        else:
            print(value)
    else:
        print(default)
except (ValueError, TypeError):
    print(default)
' "$1" "$2"
}

url_encode_path() {
  echo "${1//\//%2F}"
}

# URL-encodes a query-string value (not a path). Preserves alphanumerics and / .
# Uses Python urllib.parse.quote to handle spaces, &, #, +, quotes, etc.
url_encode_query() {
  python3 -c "import urllib.parse, sys; print(urllib.parse.quote(sys.argv[1], safe=''))" "$1"
}

# scope_kv_set — portable, fail-closed KEY=VALUE line update for .oe-scope.
#
# Rewrites the line `KEY=...` to `KEY=<value>` in $scope_file without using
# `sed -i ''` (BSD-only syntax; a hard error on GNU sed). Behaves identically
# on BSD userland (macOS) and GNU userland (Linux).
#
# Behaviour:
#   - Fails non-zero, naming the file and the reason, when the update cannot
#     be performed (missing file, read-only file/directory, missing key,
#     unwritable temp path).
#   - Writes to a temp file beside the target, then renames it over the
#     target, so a partial file is never left behind.
#   - Verifies the written value by re-reading the file; never reports
#     success unless the key really carries the new value.
#
# Args: scope_file key value
scope_kv_set() {
  local scope_file="$1" key="$2" value="$3"
  local tmp_file found=0 line orig_mode=""

  if [[ ! -f "$scope_file" ]]; then
    echo "[ERROR] scope file not found: $scope_file" >&2
    return 1
  fi
  if [[ ! -w "$scope_file" ]]; then
    echo "[ERROR] scope file is not writable: $scope_file" >&2
    return 1
  fi
  if [[ ! -w "${scope_file:h}" ]]; then
    echo "[ERROR] scope directory is not writable: ${scope_file:h}" >&2
    return 1
  fi
  # A multi-line value cannot be stored as a single KEY=VALUE line; refuse it
  # before touching the file so a corrupt anchor is never written.
  if [[ "$value" == *$'\n'* ]]; then
    echo "[ERROR] cannot store a multi-line value for '$key' in $scope_file" >&2
    return 1
  fi

  tmp_file="$(mktemp "${scope_file}.XXXXXX")" || {
    echo "[ERROR] cannot create temp file beside $scope_file" >&2
    return 1
  }

  while IFS= read -r line || [[ -n "$line" ]]; do
    if [[ "$line" == "$key="* ]]; then
      printf '%s=%s\n' "$key" "$value" >> "$tmp_file"
      found=1
    else
      printf '%s\n' "$line" >> "$tmp_file"
    fi
  done < "$scope_file"

  if [[ "$found" -eq 0 ]]; then
    rm -f "$tmp_file"
    echo "[ERROR] key '$key' not found in $scope_file" >&2
    return 1
  fi

  # Verify the rewritten content BEFORE installing it: a failed rewrite must
  # never replace a good anchor with a broken one.
  if ! grep -Fqx "$key=$value" "$tmp_file"; then
    rm -f "$tmp_file"
    echo "[ERROR] rewrite of $scope_file did not produce '$key' with the requested value" >&2
    return 1
  fi

  # Preserve the original mode (mktemp creates 0600). GNU stat first, BSD fallback.
  if orig_mode=$(stat -c '%a' "$scope_file" 2>/dev/null) || orig_mode=$(stat -f '%Lp' "$scope_file" 2>/dev/null); then
    [[ -n "$orig_mode" ]] && chmod "$orig_mode" "$tmp_file" 2>/dev/null || true
  fi

  if ! mv -f "$tmp_file" "$scope_file"; then
    rm -f "$tmp_file"
    echo "[ERROR] cannot replace $scope_file" >&2
    return 1
  fi

  # Round-trip assertion on the installed file (AC: the echoed scope shows the
  # new value). -F = fixed string, -x = whole line: values may contain regex
  # metacharacters, so no pattern expansion is allowed here.
  if ! grep -Fqx "$key=$value" "$scope_file"; then
    echo "[ERROR] $scope_file not updated: '$key' does not carry the requested value" >&2
    return 1
  fi
}

get_pat() {
  local agent="$1"
  local var_name="OELITE_PAT_${agent:u}"
  local pat="${${(P)var_name}:-}"
  if [[ -z "$pat" ]]; then
    local alias_name="OELITE_PAT_${agent[1]:u}${agent[2,-1]:l}"
    pat="${${(P)alias_name}:-}"
  fi
  echo "$pat"
}

get_agent_id() {
  echo "${AGENT_IDS[$1]:-}"
}

# ---------------------------------------------------------------------------
# #172 (TASK-IDENTITY-639): bind an authority-sensitive operation to the
# authenticated PAT identity. The --agent flag both names the acting agent and
# selects which Keychain PAT is used, but nothing previously verified that the
# resolved PAT actually authenticates as that agent's GitLab user — the
# control was advisory, and during the apex !639 incident a caller refused
# under their own identity ran the merge under the emma flag and defeated it.
# This read-only probe asks GitLab who the PAT is (GET /user under that exact
# PAT) and hard-fails on any mismatch BEFORE an MR read or state-changing
# request. The username is cached by PAT digest for this merge invocation, avoiding
# duplicate probes without using the credential as a variable name or logging
# it. Fails closed on transport failure, non-200, or missing username.
# ---------------------------------------------------------------------------
assert_pat_identity_binding() {
  local agent="$1" pat="$2"
  local expected="${AGENT_USERNAMES[$agent]:-}"
  if [[ -z "$expected" ]]; then
    echo "[ERROR] Identity binding: unknown agent '$agent'; expected username cannot be resolved (fail closed)." >&2
    return 1
  fi
  if [[ -z "$pat" ]]; then
    echo "[ERROR] Identity binding: no PAT available for '$agent';" \
      "the authenticated identity cannot be verified (fail closed). Run setup." >&2
    return 1
  fi

  local pat_key resolved
  pat_key=$(printf '%s' "$pat" | python3 -c \
    'import hashlib, sys; sys.stdout.write(hashlib.sha256(sys.stdin.buffer.read()).hexdigest())') || return 1
  [[ "$pat_key" =~ '^[0-9a-f]{64}$' ]] || return 1
  resolved="${merge_pat_users[$pat_key]:-}"
  if [[ -z "$resolved" ]]; then
    if ! api_get "/user" "$pat" || [[ "$_API_STATUS" != 200 ]]; then
      echo "[ERROR] Identity binding: GET /user failed for '$agent'" \
        "(HTTP ${_API_STATUS:-unknown}, identity_unverified); refusing before any MR request or mutation." >&2
      return 1
    fi
    if ! resolved=$(printf '%s' "$_API_RESPONSE" | python3 -c '
import json, re, sys
try:
    user = json.load(sys.stdin)
except ValueError:
    sys.exit(1)
username = user.get("username") if isinstance(user, dict) else None
if not isinstance(username, str) or not re.fullmatch(r"[A-Za-z0-9_.-]+", username):
    sys.exit(1)
sys.stdout.write(username)
') || [[ "$resolved" == "$pat" ]]; then
      echo "[ERROR] Identity binding: GET /user returned no usable username" \
        "(identity_malformed). No MR request sent." >&2
      return 1
    fi
    merge_pat_users[$pat_key]="$resolved"
  fi
  if [[ "$resolved" != "$expected" ]]; then
    printf '[ERROR] Identity binding mismatch: declared %s (%s), authenticated %s. No MR request sent.\n' \
      "$agent" "$expected" "$resolved" >&2
    return 1
  fi
  return 0
}

get_agent_name() {
  echo "${AGENT_DISPLAY_NAMES[$1]:-$1}"
}

get_agent_email() {
  echo "${AGENT_EMAILS[$1]:-}"
}

validate_agent() {
  local agent="$1"
  if [[ -z "${AGENT_IDS[$agent]:-}" ]]; then
    echo "[ERROR] Unknown agent: $agent" >&2
    echo "Valid agents: ${(j:, :)ALL_AGENTS}" >&2
    return 1
  fi
}

# ── Fail-closed primitives (#240) ──────────────────────────────────────────
# Integer validation WITHOUT the `=~` operator. `=~` loads the zsh/regex
# module on first use; on a host where that module is unavailable the
# conditional can abort the enclosing function and leave a subcommand exiting
# 0 with no output — a silent fail-OPEN. The numeric-range glob below is core
# zsh and needs no extra module, so numeric-ID validation cannot depend on
# regex availability.
is_uint() { [[ -n "${1:-}" && "$1" == <-> ]] }   # non-negative integer (digits only)

# Fail closed, naming the missing helper, when a required external command is
# unavailable. A subcommand must never proceed — and never exit 0 — when one of
# its helpers is missing (#240): the caller reads exit 0 as "nothing wrong".
require_cmd() {
  local dep="${1:-}" purpose="${2:-}"
  if [[ -z "$dep" ]]; then
    echo "[ERROR] require_cmd called without a dependency name (internal bug; fail closed)." >&2
    return 1
  fi
  if ! command -v "$dep" >/dev/null 2>&1; then
    echo "[ERROR] Missing required dependency: $dep${purpose:+ — $purpose}. Refusing to continue (fail closed, #240)." >&2
    return 1
  fi
  return 0
}

api_call() {
  local method="$1"
  local endpoint="$2"
  local pat="$3"
  local data="${4:-}"

  # #162: a missing/empty PAT never reaches GitLab. Mark the synthetic local
  # 401 so callers can classify it apart from an endpoint-level 401 without
  # ever exposing the credential value.
  _API_LOCAL_REFUSED=""
  if [[ -z "$pat" ]]; then
    _API_STATUS="401"
    _API_RESPONSE='{"error":"PAT is empty — the token was not found in Keychain or was invalidated during validation. Run `oelite-gitlab.sh setup` to verify PAT status."}'
    _API_LOCAL_REFUSED="empty_pat"
    return 1
  fi

  local tmpfile headerfile
  tmpfile=$(mktemp)
  headerfile=$(mktemp)
  _API_HEADERS=""

  local -a curl_args
  curl_args=(
    -q -s -w "%{http_code}"
    -D "$headerfile"
    -o "$tmpfile"
    --header "PRIVATE-TOKEN: $pat"
    --header "Content-Type: application/json"
    --request "$method"
    "$OELITE_GITLAB_API$endpoint"
  )

  if [[ -n "$data" ]]; then
    curl_args+=(--data-binary @- --header "Content-Length: ${#data}")
  fi

  local transport_rc=0
  _API_STATUS=$(printf '%s' "$data" | curl "${curl_args[@]}") || transport_rc=$?
  if (( transport_rc != 0 )); then
    # A transfer can fail after receiving HTTP 200. Discard its evidence.
    _API_STATUS=000
    _API_RESPONSE=""
    rm -f "$tmpfile" "$headerfile"
    return "$transport_rc"
  fi
  _API_RESPONSE=$(<"$tmpfile")
  _API_HEADERS=$(<"$headerfile")
  rm -f "$tmpfile" "$headerfile"
}

api_header() {
  local wanted="${1:l}"
  printf '%s\n' "$_API_HEADERS" | awk -v wanted="$wanted" '
    tolower($1) == wanted ":" {
      sub(/^[^:]*:[[:space:]]*/, "")
      gsub(/[[:space:]]*\r$/, "")
      print
      exit
    }
  '
}

# Count occurrences of a response header. Used to fail closed on duplicate /
# conflicting pagination metadata instead of trusting the first occurrence.
api_header_count() {
  local wanted="${1:l}"
  printf '%s\n' "$_API_HEADERS" | awk -v wanted="$wanted" '
    tolower($1) == wanted ":" { count++ }
    END { print count + 0 }
  '
}

# Extract one RFC 5988 relation from a Link header. Prints the relation's page
# number, "" when it is absent, "ERR" when it appears more than once or without
# a parseable page parameter, and "UNPARSE" when the header itself is not a
# well-formed list of "<url>; rel=\"x\"" values. Callers fail closed on both
# ERR and UNPARSE.
mr_update_link_rel() {
  python3 -c '
import re, sys
from urllib.parse import parse_qsl, urlsplit

rel = sys.argv[1]
raw = sys.stdin.read().strip()
segment_pattern = re.compile(r"<([^<>]*)>\s*;\s*(.*)")
parameter_pattern = re.compile(r"[!#$%&*+.^_`|~0-9A-Za-z-]+\s*=\s*(?:\"[^\"]*\"|[^;\s]+)")
valid_relations = {"first", "last", "next", "prev"}
if not raw:
    print("UNPARSE")
    sys.exit(0)
segments = [s.strip() for s in re.split(r",(?=\s*<)", raw)]
if not segments:
    print("UNPARSE")
    sys.exit(0)
pages = []
for segment in segments:
    match = segment_pattern.fullmatch(segment)
    if not match:
        print("UNPARSE")
        sys.exit(0)
    url, parameter_text = match.groups()
    parameters = [part.strip() for part in parameter_text.split(";")]
    if not parameters or any(not parameter_pattern.fullmatch(part) for part in parameters):
        print("UNPARSE")
        sys.exit(0)
    relation_values = [part.split("=", 1)[1].strip()[1:-1]
                       for part in parameters
                       if part.lower().startswith("rel") and re.match(r"rel\s*=", part, re.I)]
    if len(relation_values) != 1:
        print("UNPARSE")
        sys.exit(0)
    tokens = relation_values[0].split()
    if not tokens or any(token.lower() in valid_relations and token not in valid_relations for token in tokens):
        print("ERR")
        sys.exit(0)
    if rel not in tokens:
        continue
    try:
        query = parse_qsl(urlsplit(url).query, keep_blank_values=True, strict_parsing=True)
    except ValueError:
        print("ERR")
        sys.exit(0)
    page_values = [value for key, value in query if key.lower() == "page"]
    if len(page_values) != 1 or not page_values[0].isdigit():
        pages.append(None)
    else:
        pages.append(page_values[0])
if not pages:
    print("")
elif len(pages) == 1 and pages[0] is not None:
    print(pages[0])
else:
    print("ERR")
' "$1"
}

api_get() {
  api_call "GET" "$1" "$2"
}

# #265: when an MR's /changes mentions `.gitlab-ci.yml`, fetch its NEW content
# at the reviewed head so the security-path classifier can map changed lines to
# their containing job. Prints the temp-file path (empty when the file is not
# among the changed paths, or the fetch fails — the classifier then fires
# conservatively, which is today's behaviour). The caller owns the temp file.
fetch_ci_new_file() {
  local encoded_project="$1" head_sha="$2" pat="$3" changes_file="$4"
  [[ -n "$changes_file" && -f "$changes_file" && -n "$head_sha" ]] || return 0
  local changed
  changed=$(python3 - "$changes_file" <<'PYCI' 2>/dev/null
import json, sys
try:
    d = json.load(open(sys.argv[1]))
except Exception:
    print("no")
    raise SystemExit
items = d.get("changes") if isinstance(d, dict) else None
ok = isinstance(items, list) and any(
    isinstance(i, dict) and (
        i.get("new_path") == ".gitlab-ci.yml"
        or i.get("old_path") == ".gitlab-ci.yml")
    for i in items)
print("yes" if ok else "no")
PYCI
)
  [[ "$changed" == "yes" ]] || return 0
  local tmp
  tmp=$(mktemp) || return 0
  if api_get "/projects/$encoded_project/repository/files/.gitlab-ci.yml/raw?ref=$head_sha" "$pat" \
     && [[ "$_API_STATUS" == 200 ]]; then
    printf '%s' "$_API_RESPONSE" > "$tmp"
    print -r -- "$tmp"
  else
    rm -f "$tmp"
  fi
}

api_post() {
  api_call "POST" "$1" "$2" "$3"
}

api_put() {
  api_call "PUT" "$1" "$2" "$3"
}

api_patch() {
  api_call "PATCH" "$1" "$2" "$3"
}

resolve_project_id() {
  local project_path="$1"
  local encoded_path pat
  encoded_path=$(url_encode_path "$project_path")
  pat=$(get_pat "${2:-emma}")
  api_get "/projects/$encoded_path" "$pat"
  if [[ "$_API_STATUS" != "200" ]]; then
    echo "[ERROR] Failed to resolve project $project_path (HTTP $_API_STATUS)" >&2
    api_error_hint "$_API_STATUS" "$project_path"
    return 1
  fi
  python3 -c 'import json,sys
data = json.loads(sys.stdin.read() or "{}")
if not isinstance(data, dict):
    sys.exit(1)
value = data.get("id")
print(value if value is not None else "")' <<< "$_API_RESPONSE"
}

api_error_hint() {
  local http_status="$1"
  local project_path="${2:-}"

  case "$http_status" in
    401)
      echo "[HINT] 401 means the PAT is missing, invalid, or expired. Run 'oelite-gitlab.sh setup' to verify." >&2
      ;;
    404)
      echo "[HINT] 404 usually means the resource is private/inaccessible with this PAT, or the path is wrong." >&2
      [[ -n "$project_path" ]] && echo "       Project path used: $project_path" >&2
      echo "       Verify: (1) PAT validity with 'oelite-gitlab.sh setup', (2) project membership, (3) full namespace is 'oelite/<family>/<repo>'." >&2
      ;;
    403)
      echo "[HINT] 403 means the PAT is valid but the user lacks permission for this action." >&2
      ;;
  esac
}

repo_root() {
  local root
  root=$(main_repo_root 2>/dev/null)
  if [[ -z "$root" || "$root" == "$(pwd)" && ! -d "$root/.git" && ! -f "$root/.git" ]]; then
    echo "[ERROR] Not inside a git repository" >&2
    return 1
  fi
  echo "$root"
}

# #263: one-line tool-chain freshness report, printed once per wrapper
# invocation (never on the `help` path, never failing). Reports the checked-out
# tool repo's short SHA, branch and distance behind origin/develop using only
# locally-known refs (no network fetch — a stale tool is sometimes the only one
# available, but it must never be silent).
#
# GIVEN git is unavailable, no repo, or origin/develop is not locally known ->
#   prints "TOOLCHAIN: could not verify" (best-effort, never an error).
# GIVEN HEAD == origin/develop -> "TOOLCHAIN: <short> on <branch> (current)".
# GIVEN HEAD is <N> behind origin/develop ->
#   "TOOLCHAIN: <short> on <branch> (<N> behind origin/develop)" plus a loud
#   advisory warning (fail-aware, not fail-closed: the command still runs).
toolchain_report() {
  local tool_root head short branch behind count
  tool_root=$(git rev-parse --show-toplevel 2>/dev/null) || { print -r -- "TOOLCHAIN: could not verify (not inside a git repository)" >&2; return 0; }
  head=$(git -C "$tool_root" rev-parse --verify HEAD 2>/dev/null) || { print -r -- "TOOLCHAIN: could not verify (no HEAD)" >&2; return 0; }
  short=${head:0:8}
  branch=$(git -C "$tool_root" symbolic-ref --quiet --short HEAD 2>/dev/null) || branch="detached"
  count=$(git -C "$tool_root" rev-list --count "HEAD..origin/develop" 2>/dev/null) || count=""
  if [[ -z "$count" ]]; then
    print -r -- "TOOLCHAIN: $short on $branch (could not verify origin/develop ref; run worktree-sync)" >&2
    return 0
  fi
  if (( count == 0 )); then
    print -r -- "TOOLCHAIN: $short on $branch (current)" >&2
  else
    print -r -- "TOOLCHAIN: $short on $branch ($count behind origin/develop)" >&2
    print -r -- "[WARN] #263: tool checkout is $count commit(s) behind origin/develop — the contract this wrapper reports against may be stale; run worktree-sync before relying on it." >&2
  fi
}

is_protected_workflow_branch() {
  case "$1" in develop|uat|main|master) return 0 ;; esac
  return 1
}

verify_worktree_push_config() {
  local wt_path="$1" branch="$2" rc=0
  if is_protected_workflow_branch "$branch"; then
    echo "[ERROR] Push blocked: protected branches are MR-only." >&2
    return 1
  fi
  # These options can redirect a bare push away from the verified upstream.
  # Do not print their values: push URLs may carry credentials.
  git -C "$wt_path" config --get-regexp \
    '^(remote\..*\.(push|pushurl|mirror)|remote\.pushdefault|branch\..*\.pushremote|url\..*\.(pushinsteadof|insteadof))$' >/dev/null || rc=$?
  if [[ "$rc" != 1 ]]; then
    echo "[ERROR] Push blocked: cannot verify safe push configuration; ask a maintainer to reconcile remote push overrides." >&2
    return 1
  fi
}

effective_common_hooks_dir() {
  local wt_path="$1" hooks_dir common_dir
  hooks_dir=$(git -C "$wt_path" rev-parse --path-format=absolute --git-path hooks) || return 1
  common_dir=$(git -C "$wt_path" rev-parse --path-format=absolute --git-common-dir) || return 1
  # Do not write into a checkout, a global hooks directory, or an arbitrary
  # core.hooksPath. Custom dispatchers require separate maintainer integration.
  if [[ "$hooks_dir" != "$common_dir/hooks" || -L "$hooks_dir" ]]; then
    echo "[ERROR] Refusing to install hooks outside the standard Git common hooks directory; ask a maintainer to reconcile core.hooksPath." >&2
    return 1
  fi

  printf '%s\n' "$hooks_dir"
}

# Canonical second header line of each oelite-managed hook. Every version of
# the shipped templates starts with this exact line, so it is the ownership
# marker: an existing hook whose second line matches is a managed copy and may
# be updated in place when its bytes fall behind the template (#175). A hook
# with any other content is foreign and must never be touched.
oelite_hook_header() {
  case "$1" in
    pre-commit) print -r -- '# OElite Pre-Commit Hook — Worktree + Branch + Scope Enforcement' ;;
    pre-push) print -r -- "# Inspect Git's pre-push tuples. Never modify refs or contact the remote." ;;
  esac
}

is_managed_oelite_hook() {
  local hook="$1" dst="$2" expected actual
  expected=$(oelite_hook_header "$hook") || return 1
  actual=$(sed -n '2p' "$dst" 2>/dev/null) || return 1
  [[ "$actual" == "$expected" ]]
}

# AC-4 (#175): worktree-sync also refreshes an existing stale *managed* hook,
# so every worktree sharing the repo-level hooks directory picks the update up
# on the next sync. Foreign hooks are never touched, and a failed refresh only
# warns here — the push boundary (push-check) still refuses a stale or
# mismatched guard fail-closed.
refresh_managed_hooks() {
  local root="$1" hook src dst staging hooks_dir common_dir
  hooks_dir=$(git -C "$root" rev-parse --path-format=absolute --git-path hooks 2>/dev/null) || hooks_dir=""
  common_dir=$(git -C "$root" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || common_dir=""
  # Mirror the installer's constraint: only the standard common hooks
  # directory; never a checkout, a global path, or a core.hooksPath target.
  [[ -n "$hooks_dir" && "$hooks_dir" == "$common_dir/hooks" && ! -L "$hooks_dir" ]] || return 0
  for hook in pre-commit pre-push; do
    src="$SCRIPT_DIR/hooks/$hook"
    dst="$hooks_dir/$hook"
    [[ -f "$dst" && -x "$dst" && ! -L "$dst" ]] || continue
    cmp -s "$src" "$dst" && continue
    if ! is_managed_oelite_hook "$hook" "$dst"; then
      continue
    fi
    staging=$(mktemp "$hooks_dir/.oelite-refresh.XXXXXX") || {
      echo "[WARN] Could not stage a refresh of the managed $hook hook at $dst." >&2
      continue
    }
    if cp -- "$src" "$staging" && chmod 755 "$staging" &&
       cmp -s "$src" "$staging" && mv -f -- "$staging" "$dst" &&
       cmp -s "$src" "$dst"; then
      echo "[OK] Refreshed managed $hook hook at $dst"
    else
      rm -f -- "$staging" 2>/dev/null
      echo "[WARN] Managed $hook hook at $dst could not be refreshed; run a worktree-create to reconcile it." >&2
    fi
  done
}

install_worktree_hooks() (
  local wt_path="${1:A}" mode="${2:-install}" hooks_dir lock_dir rc=0 retain_lock=false
  hooks_dir=$(effective_common_hooks_dir "$wt_path") || return 1
  # The lock lives beside hooks so it exists independently of that directory.
  # Never auto-release on interruption: a foreground child may still be active.
  lock_dir="${hooks_dir%/hooks}/.oelite-hooks.lock"
  trap 'echo "[ERROR] Hook verification interrupted; inspect $lock_dir before retrying." >&2; exit 1' HUP INT TERM
  if ! mkdir -- "$lock_dir"; then
    echo "[ERROR] Cannot acquire hook installer lock at $lock_dir; do not steal it." >&2
    return 1
  fi
  if ! cd -- "$lock_dir"; then
    echo "[ERROR] Cannot enter acquired hook installer lock: $lock_dir" >&2
    return 1
  fi
  install_worktree_hooks_locked "$wt_path" "$mode" "$hooks_dir" || rc=$?
  if $retain_lock || [[ -L "$lock_dir" || ! "$lock_dir" -ef . ]] || ! rmdir -- "$lock_dir"; then
    echo "[ERROR] Hook installer lock needs maintainer inspection: $lock_dir" >&2
    return 1
  fi
  (( rc == 0 )) || return "$rc"
  if [[ "$mode" == install ]]; then
    echo "  Hooks:  pre-commit and pre-push verified at $hooks_dir"
  fi
)

install_worktree_hooks_locked() {
  local wt_path="$1" mode="$2" hooks_dir="$3" effective
  effective=$(effective_common_hooks_dir "$wt_path") || return 1
  if [[ "$effective" != "$hooks_dir" ]]; then
    echo "[ERROR] Effective hooks path changed during lock acquisition." >&2
    return 1
  fi

  local hook src dst staging
  local -A managed_updates=()
  for hook in pre-commit pre-push; do
    src="$SCRIPT_DIR/hooks/$hook"
    dst="$hooks_dir/$hook"
    if [[ ! -f "$src" || ! -r "$src" || ! -x "$src" ]]; then
      echo "[ERROR] Required hook source is unreadable or not executable: $src" >&2
      echo "       The tracked hook must have executable mode 100755." >&2
      return 1
    fi
    if [[ -e "$dst" || -L "$dst" ]]; then
      if [[ -L "$dst" || ! -f "$dst" || ! -x "$dst" ]] || ! cmp -s "$src" "$dst"; then
        if is_managed_oelite_hook "$hook" "$dst"; then
          # A stale managed copy is updated in place below (#175); existing
          # worktrees share this repo-level hook and receive it immediately.
          managed_updates[$hook]=1
        else
          echo "[ERROR] Refusing to replace or modify existing $hook hook at $dst; ask a maintainer to reconcile it." >&2
          return 1
        fi
      fi
    fi
  done

  if [[ "$mode" == check ]]; then
    [[ "$(effective_common_hooks_dir "$wt_path")" == "$hooks_dir" ]]
    return $?
  fi
  mkdir -p "$hooks_dir" || return 1
  local stage_dir failed="" cleanup_failed=false
  local -a pending=() published=()
  stage_dir=$(mktemp -d "$hooks_dir/.oelite-hooks.XXXXXX") || return 1

  # Prepare every missing hook — and every stale managed hook — before
  # publishing either destination. Updates also back up the previous bytes so
  # a partial publish can be rolled back.
  for hook in pre-commit pre-push; do
    src="$SCRIPT_DIR/hooks/$hook"
    dst="$hooks_dir/$hook"
    if [[ -e "$dst" || -L "$dst" ]] && [[ -z "${managed_updates[$hook]:-}" ]]; then
      continue
    fi
    if [[ -n "${managed_updates[$hook]:-}" ]]; then
      staging="$stage_dir/$hook.previous"
      if ! cp -- "$dst" "$staging" || ! cmp -s "$dst" "$staging"; then
        failed="Could not back up $hook for update"
        break
      fi
    fi
    staging="$stage_dir/$hook"
    if ! cp "$src" "$staging" || ! chmod 755 "$staging" ||
       [[ ! -x "$staging" ]] || ! cmp -s "$src" "$staging"; then
      failed="Could not stage $hook"
      break
    fi
    pending+=("$hook")
  done

  if [[ -z "$failed" ]]; then
    for hook in "${pending[@]}"; do
      if [[ -n "${managed_updates[$hook]:-}" ]]; then
        # A managed update replaces the entry atomically (rename(2)); a hook
        # process already reading the old inode keeps running those bytes.
        if ! mv -f -- "$stage_dir/$hook" "$hooks_dir/$hook"; then
          failed="Could not safely install $hook at $hooks_dir/$hook"
          break
        fi
      else
        # A hard link publishes the complete file without replacing any entry.
        if ! python3 -c 'import os, sys; os.link(sys.argv[1], sys.argv[2])' "$stage_dir/$hook" "$hooks_dir/$hook"; then
          failed="Could not safely install $hook at $hooks_dir/$hook"
          break
        fi
      fi
      published+=("$hook")
    done
  fi

  if [[ -z "$failed" ]]; then
    for hook in pre-commit pre-push; do
      dst="$hooks_dir/$hook"
      if [[ -L "$dst" || ! -f "$dst" || ! -x "$dst" ]] || ! cmp -s "$SCRIPT_DIR/hooks/$hook" "$dst"; then
        failed="Could not verify $hook at $dst"
        break
      fi
    done
  fi

  if [[ -n "$failed" ]]; then
    echo "[ERROR] $failed" >&2
    for hook in "${published[@]}"; do
      dst="$hooks_dir/$hook"
      if [[ -n "${managed_updates[$hook]:-}" ]]; then
        # Restore the backed-up previous bytes: the current inode belongs to
        # this invocation's rename, so replacing it again is safe.
        if [[ -f "$stage_dir/$hook.previous" ]] && mv -f -- "$stage_dir/$hook.previous" "$dst"; then
          continue
        fi
        echo "[ERROR] Could not restore the previous $dst; maintainer inspection required." >&2
        cleanup_failed=true
      # Keep the staging link until rollback so a replacement, even one with
      # identical bytes, is not mistaken for this invocation's file.
      elif [[ ! -L "$dst" && "$dst" -ef "$stage_dir/$hook" ]]; then
        rm -- "$dst" || { echo "[ERROR] Could not roll back $dst; maintainer inspection required." >&2; cleanup_failed=true; }
      else
        echo "[ERROR] Rollback ownership cannot be verified for $dst; leaving it untouched." >&2
        cleanup_failed=true
      fi
    done
  fi

  if [[ "$(effective_common_hooks_dir "$wt_path")" != "$hooks_dir" ]]; then
    retain_lock=true
    echo "[ERROR] Effective hooks path changed or is unreadable; preserving hook state and $stage_dir for inspection." >&2
    return 1
  fi

  if $cleanup_failed; then
    retain_lock=true
    echo "[ERROR] Preserving staging files at $stage_dir for inspection." >&2
    return 1
  fi
  if ! rm -rf -- "$stage_dir" || [[ -d "$stage_dir" ]]; then
    retain_lock=true
    echo "[ERROR] Could not clean hook staging directory $stage_dir." >&2
    return 1
  fi
  [[ -z "$failed" ]]
}

# Reports the exact residue of a worktree that was created but whose #131 hook
# installation or upstream verification failed. Nothing is auto-cleaned: the
# caller must see that the checkout exists while setup is INCOMPLETE — it is
# not a usable, verified worktree and must not be treated as success.
report_incomplete_worktree_setup() {
  local wt_path="$1" reason="$2" branch="${3:-}"
  echo "" >&2
  echo "[INCOMPLETE] Worktree setup did not finish; treat as failure:" >&2
  echo "  Path:   $wt_path" >&2
  [[ -n "$branch" ]] && echo "  Branch: $branch" >&2
  echo "  Reason: $reason" >&2
  echo "  State:  checkout and branch were retained; setup has not been verified." >&2
  echo "  Action: do not use this checkout until a maintainer reconciles the failure." >&2
}

verify_worktree_upstream() {
  local wt_path="$1" branch="$2" mode="${3:-optional}"
  local ref merge_ref remote merge_rc=0 remote_rc=0
  if ! ref=$(git -C "$wt_path" symbolic-ref --quiet HEAD) || [[ "$ref" != "refs/heads/$branch" ]]; then
    echo "[ERROR] Cannot verify checkout on $branch." >&2
    return 1
  fi
  verify_worktree_push_config "$wt_path" "$branch" || return 1
  # zsh preserves NUL delimiters, including empty and repeated records.
  merge_ref=$(git -C "$wt_path" config -z --get-all "branch.$branch.merge" 2>/dev/null) || merge_rc=$?
  remote=$(git -C "$wt_path" config -z --get-all "branch.$branch.remote" 2>/dev/null) || remote_rc=$?
  if [[ "$mode" == optional && $merge_rc == 1 && $remote_rc == 1 && -z "$merge_ref$remote" ]]; then
    return 0
  fi
  if [[ $merge_rc != 0 || $remote_rc != 0 || "$remote" != origin$'\0' ||
        "$merge_ref" != "refs/heads/$branch"$'\0' ]]; then
    echo "[ERROR] Cannot verify upstream: expected exactly one origin/$branch tracking pair; configuration was not changed." >&2
    return 1
  fi
  if ! git -C "$wt_path" show-ref --verify --quiet "refs/remotes/origin/$branch"; then
    echo "[ERROR] Cannot verify local origin/$branch; first publication is not supported by push-check." >&2
    return 1
  fi
}

cmd_push_check() {
  local wt_path="${1:-.}" ref branch push_mode hooks_dir lock_dir hook dst
  if ! ref=$(git -C "$wt_path" symbolic-ref --quiet HEAD) || [[ "$ref" != refs/heads/?* ]]; then
    echo "[ERROR] Push blocked: no verified local branch." >&2
    return 1
  fi
  branch=${ref#refs/heads/}
  if ! verify_worktree_upstream "$wt_path" "$branch" required; then
    echo "[ERROR] Push blocked: upstream and push overrides could not be verified." >&2
    return 1
  fi
  if ! push_mode=$(git -C "$wt_path" config -z --get push.default 2>/dev/null) || [[ "$push_mode" != nothing$'\0' ]]; then
    echo "[ERROR] Cannot verify effective push.default=nothing." >&2
    return 1
  fi
  hooks_dir=$(effective_common_hooks_dir "$wt_path") || return 1
  lock_dir="${hooks_dir%/hooks}/.oelite-hooks.lock"
  for hook in pre-commit pre-push; do
    dst="$hooks_dir/$hook"
    if [[ -L "$dst" || ! -f "$dst" || ! -x "$dst" ]] || ! cmp -s "$SCRIPT_DIR/hooks/$hook" "$dst"; then
      echo "[ERROR] Push blocked: effective $hook is missing or does not match the executable guard." >&2
      return 1
    fi
  done
  if [[ -e "$lock_dir" || -L "$lock_dir" || "$(effective_common_hooks_dir "$wt_path")" != "$hooks_dir" ]]; then
    echo "[ERROR] Push blocked: hook installation is incomplete, active, or the effective path changed." >&2
    return 1
  fi
  echo "[OK] Local push prerequisites verified for $branch; this does not authorize a push or verify server protection."
}

worktree_path() {
  local agent="$1"
  local issue="${2:-}"
  local root
  root=$(repo_root)
  if [[ -n "$issue" ]]; then
    echo "$root/.worktrees/${agent}-${issue}"
  else
    echo "$root/.worktrees/$agent"
  fi
}

check_worktree_exists() {
  local agent="$1"
  local issue="${2:-}"
  local wt_path
  wt_path=$(worktree_path "$agent" "$issue")
  if [[ ! -d "$wt_path" ]]; then
    echo "[ERROR] Worktree not found for ${agent}${issue:+ (issue #$issue)} (expected: $wt_path)" >&2
    return 1
  fi
}

parse_worktree_id() {
  local wt_id="$1"
  local agent=""
  local issue=""
  if [[ "$wt_id" =~ ^([a-z]+)-([0-9]+)$ ]]; then
    agent="${match[1]}"
    issue="${match[2]}"
  else
    agent="$wt_id"
  fi
  echo "$agent $issue"
}

worktree_owner_from_identity() {
  # Resolve the agent owning a worktree, preferring the authoritative
  # worktree-scoped git identity (`git config --worktree user.email`) and
  # falling back to the `.git-worktree-owner` metadata file.
  # Argument: $1 = worktree path, $2 = fallback agent name (used if neither
  # source yields a valid known agent).
  local wt_path="$1" fallback="$2" email local_part from_file

  # Worktree identity (authoritative when extensions.worktreeConfig is set).
  email=$(git -C "$wt_path" config --worktree --get user.email 2>/dev/null) || email=""
  if [[ -n "$email" && "$email" == *@phanes.ltd ]]; then
    local_part="${email%@phanes.ltd}"
    if [[ -n "${AGENT_IDS[$local_part]:-}" ]]; then
      print -r -- "$local_part"
      return 0
    fi
  fi

  # Fall back to the metadata file if it exists and is a plain file (not a
  # symlink) and its content matches a known agent.
  if [[ -f "$wt_path/.git-worktree-owner" && ! -L "$wt_path/.git-worktree-owner" ]]; then
    from_file=$(<"$wt_path/.git-worktree-owner")
    if [[ -n "${AGENT_IDS[$from_file]:-}" ]]; then
      print -r -- "$from_file"
      return 0
    fi
  fi

  # Last resort: the fallback agent name passed by the caller.
  if [[ -n "$fallback" && -n "${AGENT_IDS[$fallback]:-}" ]]; then
    print -r -- "$fallback"
    return 0
  fi

  # If nothing resolved to a known agent, return the fallback unchanged so
  # the caller can decide how to display it.
  print -r -- "$fallback"
}

# Scans for orphan worktree directories on disk (not tracked by git).
# An orphan is a .worktrees/<agent>* directory that exists on disk but is NOT
# in git's worktree list — e.g. from a failed worktree-create, manual deletion,
# or interrupted operation. Prints orphan paths (one per line) to stdout.
# Exits 0 if no orphans found, 1 if orphans found.
detect_orphan_worktrees() {
  local agent="$1"
  local root
  root=$(main_repo_root 2>/dev/null || true)
  if [[ -z "$root" ]]; then
    return 0
  fi

  local wt_base="$root/.worktrees"
  if [[ ! -d "$wt_base" ]]; then
    return 0
  fi

  # Use Python for reliable symlink resolution, path comparisons, and subprocess
  # interaction — avoids zsh local-scoping quirks and multi-line string edge cases.
  python3 -c "
import os, sys, subprocess, json

agent = sys.argv[1]
root = os.path.realpath(sys.argv[2])
wt_base = os.path.join(root, '.worktrees')

# Gather git-tracked worktrees inside .worktrees/ (use realpath for consistency)
tracked = set()
try:
    result = subprocess.run(
        ['git', '-C', root, 'worktree', 'list', '--porcelain'],
        capture_output=True, text=True, check=True
    )
    for line in result.stdout.splitlines():
        if line.startswith('worktree '):
            p = os.path.realpath(line[len('worktree '):].strip())
            if p.startswith(wt_base + os.sep):
                tracked.add(p)
except Exception:
    pass

# Scan disk for agent-prefixed dirs not in tracked set
orphans = []
if os.path.isdir(wt_base):
    for entry in os.scandir(wt_base):
        if not entry.is_dir():
            continue
        if not entry.name.startswith(agent):
            continue
        p = os.path.realpath(entry.path)
        if p not in tracked:
            orphans.append(p)

for o in orphans:
    print(o)

sys.exit(1 if orphans else 0)
" "$agent" "$root" 2>/dev/null
}

print_separator() {
  printf '%0.s─' {1..$1}
  printf '\n'
}

cmd_setup() {
  local all_ok=true

  printf "%-12s │ %-20s │ %-4s │ %-24s │ %s\n" "AGENT" "USERNAME" "ID" "EMAIL" "STATUS"
  print_separator 80

  for agent in $ALL_AGENTS; do
    pat=$(get_pat "$agent")
    if [[ -z "$pat" ]]; then
      printf "%-12s │ %-20s │ %-4s │ %-24s │ %s\n" "$agent" "—" "—" "—" "FAIL (no PAT)"
      all_ok=false
      continue
    fi

    api_get "/user" "$pat"

    if [[ "$_API_STATUS" == "200" ]]; then
      username=$(printf '%s' "$_API_RESPONSE" | json_get "username" "")
      id=$(printf '%s' "$_API_RESPONSE" | json_get "id" "")
      email=$(printf '%s' "$_API_RESPONSE" | json_get "email" "")
      printf "%-12s │ %-20s │ %-4s │ %-24s │ %s\n" "$agent" "$username" "$id" "$email" "OK"
    else
      printf "%-12s │ %-20s │ %-4s │ %-24s │ %s\n" "$agent" "—" "—" "—" "FAIL (HTTP $_API_STATUS)"
      all_ok=false
    fi
  done

  if $all_ok; then
    echo ""
    echo "[OK] All 12 agent PATs verified."
    return 0
  else
    echo ""
    echo "[FAIL] One or more PATs failed verification."
    return 1
  fi
}

cmd_issues() {
  local project_path="$1"
  shift

  local label_filter=""
  local assignee_filter=""

  while [[ $# -gt 0 ]]; do
    case "$1" in
      --label)    label_filter="$2"; shift 2 ;;
      --assignee) assignee_filter="$2"; shift 2 ;;
      *)          echo "[ERROR] Unknown option: $1" >&2; return 1 ;;
    esac
  done

  local encoded_path
  encoded_path=$(url_encode_path "$project_path")

  local endpoint="/projects/$encoded_path/issues?scope=all&state=opened&per_page=100"

  if [[ -n "$label_filter" ]]; then
    local encoded_label
    encoded_label=$(url_encode_query "$label_filter")
    endpoint+="&labels=$encoded_label"
  fi

  if [[ -n "$assignee_filter" ]]; then
    validate_agent "$assignee_filter" || return 1
    local assignee_id
    assignee_id=$(get_agent_id "$assignee_filter")
    endpoint+="&assignee_id=$assignee_id"
  fi

  local pat
  pat=$(get_pat "emma")
  api_get "$endpoint" "$pat"

  if [[ "$_API_STATUS" != "200" ]]; then
    echo "[ERROR] Failed to fetch issues (HTTP $_API_STATUS)" >&2
    api_error_hint "$_API_STATUS" "$project_path"
    echo "$_API_RESPONSE" >&2
    return 1
  fi

  printf '%s\n' "$_API_RESPONSE" | python3 -c '
import sys, json
issues = json.load(sys.stdin)
if not issues:
    print("No open issues found.")
    sys.exit(0)
print("{:<6} | {:<50} | {:<20} | {:<18} | {:<10}".format("IID", "Title", "Labels", "Assignee", "Created"))
print("-" * 115)
for i in issues:
    iid = str(i.get("iid", ""))
    title = i.get("title", "")[:50]
    labels = ",".join(i.get("labels", []))[:20]
    assignee = i.get("assignee", {})
    assignee_name = assignee.get("username", "") if assignee else ""
    created = i.get("created_at", "")[:10]
    print("{:<6} | {:<50} | {:<20} | {:<18} | {:<10}".format(iid, title, labels, assignee_name, created))
print()
print("Total: " + str(len(issues)) + " open issue(s)")
'
}

cmd_issue_show() {
  local project_path="$1"
  local iid="$2"

  local encoded_path
  encoded_path=$(url_encode_path "$project_path")

  local pat
  pat=$(get_pat "emma")
  api_get "/projects/$encoded_path/issues/$iid" "$pat"

  if [[ "$_API_STATUS" != "200" ]]; then
    echo "[ERROR] Failed to fetch issue #$iid (HTTP $_API_STATUS)" >&2
    api_error_hint "$_API_STATUS" "$project_path"
    echo "$_API_RESPONSE" >&2
    return 1
  fi

  printf '%s\n' "$_API_RESPONSE" | python3 -c '
import sys, json
i = json.load(sys.stdin)
print("IID:           #" + str(i.get("iid", "")))
print("Title:         " + i.get("title", ""))
print("State:         " + i.get("state", ""))
print("Author:        " + (i.get("author", {}).get("username", "") if i.get("author") else ""))
print("Assignee:      " + (i.get("assignee", {}).get("username", "") if i.get("assignee") else "(unassigned)"))
print("Labels:        " + ",".join(i.get("labels", [])))
print("Created:       " + i.get("created_at", ""))
print("Updated:       " + i.get("updated_at", ""))
print("Web URL:       " + i.get("web_url", ""))
print("---")
print(i.get("description", "(no description)"))
'
}

# ── #194 (decision 8): notes-read pagination ────────────────────────────────
# The mr-notes / issue-notes reads follow pages up to a HARD bound of
# 1000 notes / 10 pages. The bound is a CEILING and is never raised — there is
# no unbounded read. When the bound is reached with a full final page the read
# is TRUNCATED: a loud [NOTES-OVERFLOW] record names the bound, and every
# consumer that needs complete notes evidence must treat the result as unknown
# (fail closed), per the verdict-gate doctrine (GIT-WORKFLOW-STANDARDS §1.9 /
# #174). A single-page read keeps today's byte-identical output.
NOTES_PAGE_SIZE=100
NOTES_PAGE_CAP=10
NOTES_PAGE_BOUND=$(( NOTES_PAGE_SIZE * NOTES_PAGE_CAP ))
# MR commit reads (mr-commits): bounded exactly like the notes read; a page
# bound hit with a full final page fails closed (#224 — a truncated commit
# list could silently hide the very trailer the closing-keyword scan exists
# to catch).
COMMITS_PAGE_SIZE=100
COMMITS_PAGE_CAP=10

notes_print_json() {
  printf '%s\n' "$1" | python3 -c '
import sys, json
try:
    notes = json.load(sys.stdin)
except Exception:
    notes = None
if not isinstance(notes, list):
    print("(unparseable notes response)")
    sys.exit(0)
if not notes:
    print("(no notes)")
    sys.exit(0)
printed = False
for n in notes:
    if not isinstance(n, dict):
        continue
    if n.get("system"):
        continue
    printed = True
    author = (n.get("author") or {}).get("username", "(unknown)")
    print("=== Note id=%s | %s | %s ===" % (n.get("id", ""), author, n.get("created_at", "")))
    print(n.get("body", ""))
    print()
if not printed:
    print("(no non-system notes)")
'
}

cmd_print_notes() {
  notes_print_json "$_API_RESPONSE"
}

# Element count of one notes page (JSON array) on stdout, -1 when the body is
# malformed or is not a JSON array.
notes_page_count() {
  printf '%s' "$1" | python3 -c '
import json, sys
try:
    data = json.load(sys.stdin)
except Exception:
    data = None
print(len(data) if isinstance(data, list) else -1)
'
}

# Fetch pages 1..NOTES_PAGE_CAP of a notes collection into "$3/page-N.json".
# Page 1 fetches "$4" verbatim (today's exact single-page URL, preserving the
# byte-identical single-page transport); later pages request "&page=N" on "$1".
# Echoes "<pages> <total> <overflow>": pages counts non-empty pages, total the
# notes read, and overflow=1 when the bound was hit with a full final page
# (truncated evidence — later notes may exist). On failure it emits the error
# line, the api_error_hint and the raw response body to stderr (diagnostics
# live in THIS scope, where _API_STATUS/_API_RESPONSE are populated) and
# returns non-zero. $5 subject label, $6 project path (diagnostic context).
notes_fetch_paginated() {
  local base_endpoint="$1" pat="$2" out_dir="$3" first_url="$4" subject="$5" project_path="${6:-}"
  local page=1 total=0 pages=0 count overflow=0 url page_file
  while (( page <= NOTES_PAGE_CAP )); do
    if (( page == 1 )); then
      url="$first_url"
    else
      url="$base_endpoint?per_page=$NOTES_PAGE_SIZE&page=$page&sort=asc&order_by=created_at"
    fi
    if ! api_get "$url" "$pat" || [[ "$_API_STATUS" != "200" ]]; then
      # Grace !261 finding (minor): restore the diagnostics the old
      # cmd_mr_notes/cmd_issue_notes printed — status hint + raw response echo.
      echo "[ERROR] Failed to fetch notes for $subject (HTTP ${_API_STATUS:-unknown})" >&2
      api_error_hint "${_API_STATUS:-000}" "$project_path"
      if [[ -n "$_API_RESPONSE" ]]; then
        echo "$_API_RESPONSE" >&2
      fi
      return 1
    fi
    page_file="$out_dir/page-$page.json"
    printf '%s' "$_API_RESPONSE" > "$page_file"
    # Grace !261 finding (critical): the renderer must concatenate pages in
    # NUMERIC page order (1..N). A lexicographic `page-*.json` glob sorts
    # page-10 between page-1 and page-2, so a complete 10-page read would
    # render out of chronological order while the footer claims "(complete)".
    # The fetch order is therefore recorded explicitly here and consumed as an
    # ordered list by the renderer — never via glob expansion.
    print -r -- "$page" >> "$out_dir/pages.txt"
    count=$(notes_page_count "$_API_RESPONSE")
    if [[ ! "$count" =~ ^[0-9]+$ ]]; then
      echo "[ERROR] Notes response for $subject was malformed; refusing to render a partial view (fail closed)." >&2
      return 1
    fi
    if (( count > 0 )); then
      pages=$(( pages + 1 ))
    fi
    total=$(( total + count ))
    if (( count < NOTES_PAGE_SIZE )); then
      break
    fi
    if (( page == NOTES_PAGE_CAP )); then
      # Bound reached with a full page: notes may continue beyond the ceiling
      # and cannot be read. Fail closed downstream — never a partial decision.
      overflow=1
      break
    fi
    page=$(( page + 1 ))
  done
  print -r -- "$pages $total $overflow"
}

# Concatenate page-N.json files (in page order) into one JSON array.
notes_concat_pages() {
  python3 -c '
import json, sys
merged = []
for path in sys.argv[1:]:
    try:
        with open(path) as handle:
            page = json.load(handle)
    except Exception:
        sys.exit(1)
    if not isinstance(page, list):
        sys.exit(1)
    merged.extend(page)
print(json.dumps(merged))
' "$@"
}

# Shared renderer for the display reads (#194 decision 8).
#   $1 subject label (e.g. "MR !999" / "issue #194")
#   $2 legacy page-1 URL (fetched verbatim for byte-identical single pages)
#   $3 base notes endpoint (later pages request &page=N on it)
#   $4 agent
#   $5 explicit-page value ("" = paginate to the bound; N = page N only)
#   $6 want_all (1 = explicit full-history request; forces the totals footer)
#   $7 project path (diagnostic context for api_error_hint)
# Prints the notes in today's shape, then (only when pagination exceeded one
# page, the bound was hit, or --all was given) a totals footer and a loud
# overflow record.
notes_read_and_print() {
  local subject="$1" first_url="$2" base_endpoint="$3" agent="$4" want_page="$5" want_all="${6:-0}" project_path="${7:-}"
  local pat
  pat=$(get_pat "$agent")

  if [[ -n "$want_page" && "$want_all" == 1 ]]; then
    echo "[ERROR] --all and --page are mutually exclusive: use --all for the full bounded history or --page N (1..$NOTES_PAGE_CAP) for a single explicit page." >&2
    return 1
  fi

  if [[ -n "$want_page" ]]; then
    if [[ ! "$want_page" =~ ^[1-9][0-9]*$ ]] || (( want_page > NOTES_PAGE_CAP )); then
      echo "[ERROR] --page must be an integer in 1..$NOTES_PAGE_CAP (the $NOTES_PAGE_BOUND-note / $NOTES_PAGE_CAP-page read bound; the cap is never raised, no unbounded read)." >&2
      return 1
    fi
    api_get "$base_endpoint?per_page=$NOTES_PAGE_SIZE&page=$want_page&sort=asc&order_by=created_at" "$pat"
    if [[ "$_API_STATUS" != "200" ]]; then
      echo "[ERROR] Failed to fetch notes for $subject (HTTP $_API_STATUS)" >&2
      api_error_hint "$_API_STATUS" "$project_path"
      if [[ -n "$_API_RESPONSE" ]]; then
        echo "$_API_RESPONSE" >&2
      fi
      return 1
    fi
    notes_print_json "$_API_RESPONSE"
    echo ""
    echo "=== Notes page $want_page (per_page=$NOTES_PAGE_SIZE; explicit single page) ==="
    return 0
  fi

  local out_dir result
  out_dir=$(mktemp -d)
  # Grace !264 finding (note 134292, hardening): a failed `mktemp -d` under a
  # broken or unwritable TMPDIR must fail closed with a clear error instead of
  # proceeding with an empty staging directory (whose page writes would land
  # on literal "/page-N.json" paths).
  if [[ -z "$out_dir" || ! -d "$out_dir" ]]; then
    echo "[ERROR] Failed to create a temporary notes staging directory for $subject (TMPDIR may be broken or unwritable); refusing to proceed (fail closed)." >&2
    return 1
  fi
  if ! result=$(notes_fetch_paginated "$base_endpoint" "$pat" "$out_dir" "$first_url" "$subject" "$project_path"); then
    # The helper already emitted the error line, api_error_hint and raw echo
    # to stderr (diagnostics restored for Grace !261 finding, minor).
    rm -rf "$out_dir"
    return 1
  fi
  local pages total overflow
  pages="${result[(ws: :)1]}"
  total="${result[(ws: :)2]}"
  overflow="${result[(ws: :)3]}"
  # Build the ordered file list from the explicit fetch-order index (1..N),
  # never from lexicographic glob expansion (Grace !261 critical fix).
  # Maya !264 finding (note 134272, hardening): the ordered index is consumed
  # only after an existence/count cross-check — every recorded page file must
  # actually exist before concatenation, and every entry must be a valid page
  # number within the read bound. A partial, stale or tampered index fails
  # closed instead of rendering a partial ordered set.
  local -a page_args page_numbers
  page_args=()
  if [[ ! -s "$out_dir/pages.txt" ]]; then
    rm -rf "$out_dir"
    echo "[ERROR] Notes fetch for $subject produced no ordered page index; refusing to render (fail closed)." >&2
    return 1
  fi
  page_numbers=("${(f)$(<"$out_dir/pages.txt")}")
  local p
  for p in "${page_numbers[@]}"; do
    if [[ ! "$p" =~ ^[1-9][0-9]*$ ]] || (( p > NOTES_PAGE_CAP )); then
      rm -rf "$out_dir"
      echo "[ERROR] Notes page index for $subject contains an invalid entry ($p); refusing to render a partial ordered set (fail closed)." >&2
      return 1
    fi
    if [[ ! -f "$out_dir/page-$p.json" ]]; then
      rm -rf "$out_dir"
      echo "[ERROR] Notes page index for $subject names page-$p.json but the file is absent; refusing to render a partial ordered set (fail closed)." >&2
      return 1
    fi
    page_args+=("$out_dir/page-$p.json")
  done
  local combined
  if ! combined=$(notes_concat_pages "${page_args[@]}"); then
    rm -rf "$out_dir"
    echo "[ERROR] Notes response for $subject was malformed; refusing to render a partial view (fail closed)." >&2
    return 1
  fi
  rm -rf "$out_dir"

  notes_print_json "$combined"

  if (( overflow == 1 )); then
    echo ""
    echo "=== Notes TRUNCATED: read hit the $NOTES_PAGE_BOUND-note / $NOTES_PAGE_CAP-page safety bound ($total read); newer notes may be absent. Treat notes evidence as UNKNOWN (fail closed). ==="
    echo "[NOTES-OVERFLOW] $subject notes read TRUNCATED at the safety bound ($NOTES_PAGE_BOUND notes / $NOTES_PAGE_CAP pages): evidence is incomplete — later notes may exist and cannot be read (fail closed)." >&2
  elif (( pages > 1 )) || (( want_all == 1 )); then
    echo ""
    echo "=== Notes total: $total notes across $pages page(s) (complete) ==="
  fi
  return 0
}

cmd_mr_notes() {
  local want_all=0 want_page=""
  local -a positional
  positional=()
  while (( $# > 0 )); do
    case "$1" in
      --all) want_all=1; shift ;;
      --page) [[ -n "${2:-}" ]] || { echo "[ERROR] --page requires a page number" >&2; return 1; }; want_page="$2"; shift 2 ;;
      --page=*) want_page="${1#--page=}"; shift ;;
      --) shift; while (( $# > 0 )); do positional+=("$1"); shift; done ;;
      -*) echo "[ERROR] Unknown mr-notes option: $1" >&2; return 1 ;;
      *) positional+=("$1"); shift ;;
    esac
  done

  local project_path="${positional[1]:-}"
  local mr_iid="${positional[2]:-}"
  local agent="${positional[3]:-emma}"

  [[ -z "$project_path" ]] && { echo "[ERROR] Project path required" >&2; return 1; }
  [[ -z "$mr_iid" ]] && { echo "[ERROR] MR IID required" >&2; return 1; }
  validate_agent "$agent" || return 1

  local encoded_path
  encoded_path=$(url_encode_path "$project_path")

  local base="/projects/$encoded_path/merge_requests/$mr_iid/notes"
  # Page 1 keeps today's exact URL so a single-page read is byte-identical;
  # --all is an explicit full-history request of the same bounded pagination
  # (it only adds the totals footer, so a single page stays complete either way).
  local first_url="$base?per_page=$NOTES_PAGE_SIZE&sort=asc&order_by=created_at"
  notes_read_and_print "MR !$mr_iid" "$first_url" "$base" "$agent" "$want_page" "$want_all" "$project_path"
}

cmd_issue_notes() {
  local want_all=0 want_page=""
  local -a positional
  positional=()
  while (( $# > 0 )); do
    case "$1" in
      --all) want_all=1; shift ;;
      --page) [[ -n "${2:-}" ]] || { echo "[ERROR] --page requires a page number" >&2; return 1; }; want_page="$2"; shift 2 ;;
      --page=*) want_page="${1#--page=}"; shift ;;
      --) shift; while (( $# > 0 )); do positional+=("$1"); shift; done ;;
      -*) echo "[ERROR] Unknown issue-notes option: $1" >&2; return 1 ;;
      *) positional+=("$1"); shift ;;
    esac
  done

  local project_path="${positional[1]:-}"
  local iid="${positional[2]:-}"
  local agent="${positional[3]:-emma}"
  # Legacy compatibility: the undocumented 4th positional was a page number.
  if [[ -z "$want_page" && -n "${positional[4]:-}" && "${positional[4]:-}" =~ ^[1-9][0-9]*$ ]]; then
    want_page="${positional[4]}"
  fi

  [[ -z "$project_path" ]] && { echo "[ERROR] Project path required" >&2; return 1; }
  [[ -z "$iid" ]] && { echo "[ERROR] Issue IID required" >&2; return 1; }
  validate_agent "$agent" || return 1

  local encoded_path
  encoded_path=$(url_encode_path "$project_path")

  local base="/projects/$encoded_path/issues/$iid/notes"
  # Page 1 keeps today's exact URL so a single-page read is byte-identical;
  # --all is an explicit full-history request of the same bounded pagination
  # (it only adds the totals footer, so a single page stays complete either way).
  local first_url="$base?per_page=$NOTES_PAGE_SIZE&sort=asc&order_by=created_at&page=1"
  notes_read_and_print "issue #$iid" "$first_url" "$base" "$agent" "$want_page" "$want_all" "$project_path"
}

cmd_issue_create() {
  local project_path="$1"
  local agent="$2"
  local title="$3"
  local description="${4:-}"

  validate_agent "$agent" || return 1
  [[ -z "$title" ]] && { echo "[ERROR] Title required" >&2; return 1; }

  local encoded_path
  encoded_path=$(url_encode_path "$project_path")

  local data
  data=$(printf '%s\n%s' "$title" "$description" | python3 -c "
import json, sys
lines = sys.stdin.read().split('\n', 1)
title = lines[0]
desc = lines[1] if len(lines) > 1 else ''
payload = {'title': title}
if desc:
    payload['description'] = desc
print(json.dumps(payload))
")

  local pat
  pat=$(get_pat "$agent")
  api_post "/projects/$encoded_path/issues" "$pat" "$data"

  if [[ "$_API_STATUS" == "201" ]]; then
    local iid issue_url issue_title
    iid=$(printf '%s' "$_API_RESPONSE" | json_get "iid" "")
    issue_url=$(printf '%s' "$_API_RESPONSE" | json_get "web_url" "")
    issue_title=$(printf '%s' "$_API_RESPONSE" | json_get "title" "")
    echo "[OK] Issue created by $agent"
    echo "  IID:    #$iid"
    echo "  URL:    $issue_url"
    echo "  Title:  $issue_title"
  else
    echo "[ERROR] Failed to create issue (HTTP $_API_STATUS)" >&2
    api_error_hint "$_API_STATUS" "$project_path"
    echo "$_API_RESPONSE" >&2
    return 1
  fi
}

cmd_issue_assign() {
  local project_path="$1"
  local iid="$2"
  local agent="$3"

  validate_agent "$agent" || return 1

  local encoded_path
  encoded_path=$(url_encode_path "$project_path")
  local user_id
  user_id=$(get_agent_id "$agent")

  local data
  data=$(python3 -c "import json; print(json.dumps({'assignee_ids': [$user_id]}))")

  local pat
  pat=$(get_pat "$agent")
  api_put "/projects/$encoded_path/issues/$iid" "$pat" "$data"

  if [[ "$_API_STATUS" == "200" ]]; then
    local title
    title=$(printf '%s' "$_API_RESPONSE" | json_get "title" "")
    echo "[OK] Issue #$iid assigned to $agent (${AGENT_USERNAMES[$agent]})"
    echo "  Title: $title"
  else
    echo "[ERROR] Failed to assign issue #$iid (HTTP $_API_STATUS)" >&2
    api_error_hint "$_API_STATUS" "$project_path"
    echo "$_API_RESPONSE" >&2
    return 1
  fi
}

# #254: identity-bearing commands record an audit attempt before their first
# API call and an outcome after it; the implementation body is unchanged.
cmd_issue_comment() {
  local agent="${3:-}"
  validate_agent "$agent" || return 1
  identity_audit_run "issue-comment" "$agent" "${1:-} #${2:-}" cmd_issue_comment_impl "$@"
}

cmd_issue_comment_impl() {
  local project_path="$1"
  local iid="$2"
  local agent="$3"
  local message="$4"

  validate_agent "$agent" || return 1

  local encoded_path
  encoded_path=$(url_encode_path "$project_path")

  local data
  data=$(python3 -c "import json; print(json.dumps({'body': $(json_encode_value "$message")}))")

  local pat
  pat=$(get_pat "$agent")
  api_post "/projects/$encoded_path/issues/$iid/notes" "$pat" "$data"

  if [[ "$_API_STATUS" == "201" ]]; then
    local note_id
    note_id=$(printf '%s' "$_API_RESPONSE" | json_get "id" "")
    echo "[OK] Comment posted on issue #$iid by $agent (note_id: $note_id)"
  else
    echo "[ERROR] Failed to post comment (HTTP $_API_STATUS)" >&2
    api_error_hint "$_API_STATUS" "$project_path"
    echo "$_API_RESPONSE" >&2
    return 1
  fi
}

cmd_issue_status() {
  local agent="${3:-}"
  validate_agent "$agent" || return 1
  identity_audit_run "issue-status" "$agent" "${1:-} #${2:-}" cmd_issue_status_impl "$@"
}

cmd_issue_status_impl() {
  local project_path="$1"
  local iid="$2"
  local agent="$3"
  local new_status="$4"

  validate_agent "$agent" || return 1
  [[ -z "$new_status" ]] && { echo "[ERROR] Status required" >&2; return 1; }

  local valid_states="opened closed"
  case " $valid_states " in
    *" $new_status "*) ;;
    *) { echo "[ERROR] Invalid status '$new_status'. Use: opened or closed" >&2; return 1; } ;;
  esac

  local state_event
  case "$new_status" in
    opened) state_event="reopen" ;;
    closed) state_event="close" ;;
  esac

  local encoded_path
  encoded_path=$(url_encode_path "$project_path")

  local data
  data=$(python3 -c "import json; print(json.dumps({'state_event': '$state_event'}))")

  local pat
  pat=$(get_pat "$agent")
  api_put "/projects/$encoded_path/issues/$iid" "$pat" "$data"

  if [[ "$_API_STATUS" -ge 200 && "$_API_STATUS" -lt 300 ]]; then
    echo "[OK] Issue #$iid status set to $new_status by $agent"
  else
    echo "[ERROR] Failed to set issue status (HTTP $_API_STATUS)" >&2
    api_error_hint "$_API_STATUS" "$project_path"
    echo "$_API_RESPONSE" >&2
    return 1
  fi
}

cmd_issue_label() {
  local project_path="$1"
  local iid="$2"
  local agent="$3"
  shift 3

  validate_agent "$agent" || return 1

  if [[ $# -eq 0 ]]; then
    echo "[ERROR] At least one label required" >&2
    return 1
  fi

  local encoded_path
  encoded_path=$(url_encode_path "$project_path")

  local pat
  pat=$(get_pat "$agent")

  local data
  data=$(python3 -c "
import json, sys
labels = sys.argv[1:]
print(json.dumps({'labels': labels}))
" "$@")

  api_put "/projects/$encoded_path/issues/$iid" "$pat" "$data"

  if [[ "$_API_STATUS" -ge 200 && "$_API_STATUS" -lt 300 ]]; then
    echo "[OK] Issue #$iid labels updated by $agent: $*"
  else
    echo "[ERROR] Failed to update issue labels (HTTP $_API_STATUS)" >&2
    api_error_hint "$_API_STATUS" "$project_path"
    echo "$_API_RESPONSE" >&2
    return 1
  fi
}

# ---------------------------------------------------------------------------
# #178 (issue-update): amend an issue description (body) under the named
# agent's identity via the sanctioned single-issue PUT endpoint
# (PUT /projects/:id/issues/:iid with {description}). No raw-curl fallback
# and no bypass flags. Fails closed on HTTP errors, verifies the persisted
# body with an independent read-only read-back before claiming success, and
# never prints PAT material (credentials are passed only inside request
# headers, which are never echoed).
#
# #237 (title support): an issue description can outlive its truth, and a
# comment is too easy for the next reader to skim past — the body itself must
# be correctable. `--title` is the additive surface that amends the title
# too. It is deliberately an option, not a new positional: the shipped #178
# form is `<description>` first, so reinterpreting argument 4 as a title
# would silently turn every existing description-only call into a title
# change (the exact silent-drop failure mode this verb must not have).
#
# Field contract (nothing is ever cleared by omission):
#   description omitted/empty  -> preserved (verified against a pre-read
#                                 when a title change is being made)
#   --title omitted/empty      -> preserved (never sent)
#   both omitted/empty         -> refused before any API call (fail closed)
# Legacy description-only invocations keep their exact API effect and their
# exact [OK] line; the field block below is additive output.
# ---------------------------------------------------------------------------
cmd_issue_update() {
  local project_path="${1:-}"
  local iid="${2:-}"
  local agent="${3:-}"
  local description=""
  local title=""
  local title_invoked=false
  local description_invoked=false
  local -a args=("$@")
  local i arg

  # Malformed invocation: non-zero exit, clear diagnostic, no API mutation.
  validate_agent "$agent" || return 1
  [[ -z "$project_path" ]] && { echo "[ERROR] issue-update: project path required" >&2; return 1; }
  [[ -z "$iid" ]] && { echo "[ERROR] issue-update: issue IID required" >&2; return 1; }

  # Only --title / --title=<value> are options; a leading '---' in a body is
  # still a description (front-matter is a real issue-body shape).
  for (( i = 4; i <= $#; i++ )); do
    arg="${args[$i]}"
    case "$arg" in
      --title)
        if (( i == $# )); then
          echo "[ERROR] issue-update: --title requires a value" >&2
          return 1
        fi
        i=$(( i + 1 ))
        title="${args[$i]}"
        title_invoked=true
        ;;
      --title=*)
        title="${arg#--title=}"
        title_invoked=true
        ;;
      *)
        if $description_invoked; then
          echo "[ERROR] issue-update: unexpected argument '$arg'; usage: issue-update <project-path> <iid> <agent> [description] [--title <title>]" >&2
          return 1
        fi
        description="$arg"
        description_invoked=true
        ;;
    esac
  done

  if [[ -z "$description" && -z "$title" ]]; then
    if $title_invoked; then
      echo "[ERROR] issue-update: nothing to update — --title is empty and no description was given; refusing to send an empty update (fail closed)." >&2
    else
      echo "[ERROR] issue-update: description required" >&2
    fi
    return 1
  fi

  local encoded_path
  encoded_path=$(url_encode_path "$project_path")

  local pat
  pat=$(get_pat "$agent")

  # A title change is the additive path. Capture the current body first so the
  # "preserved" claim can be verified rather than assumed. The legacy
  # description-only path performs no extra GET (its behaviour is frozen).
  local pre_description="" pre_rc=0
  if [[ -n "$title" ]]; then
    api_get "/projects/$encoded_path/issues/$iid" "$pat" || pre_rc=$?
    if (( pre_rc != 0 )) || [[ "$_API_STATUS" != "200" ]]; then
      echo "[ERROR] issue-update: could not read the current issue before a title change (HTTP ${_API_STATUS:-none}); refusing to proceed (fail closed)." >&2
      api_error_hint "$_API_STATUS" "$project_path"
      return 1
    fi
    pre_description=$(printf '%s' "$_API_RESPONSE" | json_get "description" "")
  fi

  # Only the fields the caller actually asked to change are sent; a body can
  # contain any quoting, so values travel through argv, never Python source.
  local data
  data=$(python3 -c '
import json, sys
title = sys.argv[1]
description = sys.argv[2]
payload = {}
if description:
    payload["description"] = description
if title:
    payload["title"] = title
print(json.dumps(payload))
' "$title" "$description")

  api_put "/projects/$encoded_path/issues/$iid" "$pat" "$data"

  if [[ "$_API_STATUS" -ge 200 && "$_API_STATUS" -lt 300 ]]; then
    # Independent read-back: re-fetch the issue under the same PAT and
    # require every sent field to match exactly, and every preserved field to
    # be unchanged. Both sides are captured via command substitution so
    # trailing-newline stripping is identical on sent and read-back values.
    local readback_rc=0 readback_title readback_desc expected_desc
    api_get "/projects/$encoded_path/issues/$iid" "$pat" || readback_rc=$?
    if (( readback_rc != 0 )) || [[ "$_API_STATUS" != "200" ]]; then
      echo "[ERROR] issue-update: description PUT returned HTTP 2xx but the read-back GET failed before a usable response (HTTP ${_API_STATUS:-none}); refusing to claim success (fail closed)." >&2
      return 1
    fi
    readback_title=$(printf '%s' "$_API_RESPONSE" | json_get "title" "")
    readback_desc=$(printf '%s' "$_API_RESPONSE" | json_get "description" "")
    if [[ -n "$title" && "$readback_title" != "$title" ]]; then
      echo "[ERROR] issue-update: read-back mismatch — the persisted title does not match what was sent; refusing to claim success (fail closed)." >&2
      return 1
    fi
    if [[ -n "$description" ]]; then
      expected_desc=$(printf '%s' "$description")
      if [[ "$readback_desc" != "$expected_desc" ]]; then
        echo "[ERROR] issue-update: read-back mismatch — the persisted description does not match what was sent; refusing to claim success (fail closed)." >&2
        return 1
      fi
    elif [[ -n "$title" && "$readback_desc" != "$pre_description" ]]; then
      echo "[ERROR] issue-update: read-back mismatch — no description was sent but the persisted description changed; refusing to claim success (fail closed)." >&2
      return 1
    fi
    if [[ -n "$title" && -n "$description" ]]; then
      echo "[OK] Issue #$iid title and description updated by $agent (verified by read-back)"
      echo "  Replaced:  title, description"
    elif [[ -n "$title" ]]; then
      echo "[OK] Issue #$iid title updated by $agent (verified by read-back)"
      echo "  Replaced:  title"
      echo "  Preserved: description (verified unchanged)"
    else
      echo "[OK] Issue #$iid description updated by $agent (verified by read-back)"
      echo "  Replaced:  description"
      echo "  Preserved: title (not sent)"
    fi
    echo "  Title:     $readback_title"
  else
    if [[ -n "$description" ]]; then
      echo "[ERROR] Failed to update issue #$iid description (HTTP $_API_STATUS)" >&2
    else
      echo "[ERROR] Failed to update issue #$iid title (HTTP $_API_STATUS)" >&2
    fi
    api_error_hint "$_API_STATUS" "$project_path"
    echo "$_API_RESPONSE" >&2
    return 1
  fi
}

cmd_worktree_create() {
  local agent="$1"
  local branch="$2"
  local base_branch="develop"
  local owner="$agent"
  local issue=""
  local no_issue=false
  local force_preflight=false

  if [[ -z "$agent" || -z "$branch" ]]; then
    echo "[ERROR] worktree-create requires: <agent> <branch> [--base <branch>] [--issue <iid>] [--no-issue] [--owner <agent>] [--force]" >&2
    return 1
  fi

  validate_agent "$agent" || return 1
  if is_protected_workflow_branch "$branch" || [[ "$branch" == -* || "$branch" == refs/* ]] ||
     ! git check-ref-format "refs/heads/$branch" >/dev/null; then
    echo '[ERROR] worktree-create requires a valid, non-protected branch name.' >&2
    return 1
  fi

  # Backward-compat: if $3 is set and does NOT start with '--', treat it as
  # the legacy positional base_branch. This preserves the documented call form
  # `worktree-create <agent> <branch> <base> --issue <iid>` while also allowing
  # the new form `worktree-create <agent> <branch> --issue <iid>` (no base).
  if [[ -n "${3:-}" && "$3" != --* ]]; then
    base_branch="$3"
    shift 3
  else
    shift 2
  fi

  while [[ $# -gt 0 ]]; do
    case "$1" in
      --base)
        if [[ -z "${2:-}" ]]; then
          echo "[ERROR] --base requires a value (branch name)" >&2
          return 1
        fi
        base_branch="$2"
        shift 2
        ;;
      --owner)
        if [[ -z "${2:-}" ]]; then
          echo "[ERROR] --owner requires a value" >&2
          return 1
        fi
        owner="$2"
        shift 2
        ;;
      --issue)
        if [[ -z "${2:-}" ]]; then
          echo "[ERROR] --issue requires a value (issue IID number)" >&2
          return 1
        fi
        issue="$2"
        shift 2
        ;;
      --no-issue)
        no_issue=true
        shift
        ;;
      --force)
        force_preflight=true
        shift
        ;;
      *)
        echo "[ERROR] Unknown option: $1" >&2
        return 1
        ;;
    esac
  done

  if [[ -z "$issue" && "$no_issue" == false ]]; then
    echo "[WARN] No --issue specified. Per OElite Issue-First workflow," >&2
    echo "       every work MUST have a GitLab issue ticket before starting." >&2
    echo "       Create one via 'issue-create' using ISSUE-MR-TEMPLATES.md." >&2
    echo "" >&2
    echo "       If this work genuinely does not require an issue ticket," >&2
    echo "       re-run with --no-issue to bypass this warning:" >&2
    echo "" >&2
    echo "         oelite-gitlab.sh worktree-create $agent $branch --no-issue" >&2
    echo "" >&2
    echo "[ERROR] Refusing to create worktree without --issue or --no-issue." >&2
    return 1
  fi

   # Pre-flight: HARD GATE on stale worktrees for the same agent (GIT-WORKFLOW-STANDARDS.md §1.8).
  # Blocks worktree creation when the agent has a worktree whose linked MR is
  # already merged/closed, or whose dir is gone (prunable orphan) — the exact
  # condition `worktree-cleanup --all` removes. An *open* MR (or a branch with
  # no matching MR yet) is advisory, so legitimate parallel work is unaffected.
  # Bypass: OELITE_HUMAN=1 (human maintenance) or --force (spike/parallel escape hatch).
  local preflight_gitlab_project=""
  preflight_gitlab_project=$(get_gitlab_project_path "$(main_repo_root 2>/dev/null || repo_root)" 2>/dev/null || true)
  if ! $force_preflight && [[ -z "${OELITE_HUMAN:-}" ]]; then
    local preflight_root preflight_root_resolved preflight_wt_path preflight_wt_branch preflight_stale=false preflight_blocked=false
    preflight_root=$(main_repo_root 2>/dev/null || true)
    if [[ -n "$preflight_root" && -d "$preflight_root" ]]; then
      # Resolve symlinks (e.g. macOS /tmp → /private/tmp) so the path comparison
      # below matches whatever 'git worktree list --porcelain' returns.
      preflight_root_resolved=$(python3 -c "import os, sys; print(os.path.realpath(sys.argv[1]))" "$preflight_root" 2>/dev/null || echo "$preflight_root")
      local preflight_line preflight_wt_state
      # Classify a matching worktree: "orphan" | "merged" | "closed" | "open" | "not_found" | "api_error"
      _preflight_classify() {
        if $preflight_stale; then
          echo "orphan"
        elif get_mr_state_for_branch "$preflight_gitlab_project" "$preflight_wt_branch" 2>/dev/null; then
          :
        else
          # INFRA-288: API failure must never abort creation — classify as
          # api_error and let the preflight treat it as advisory (never remove).
          echo "api_error"
        fi
      }
      _preflight_report() {
        # $1 = wt_state
        local wt_state="$1"
        case "$wt_state" in
          orphan|merged|closed)
            preflight_blocked=true
            echo "" >&2
            echo "[BLOCKED] Stale worktree for agent '$agent' must be cleaned up first:" >&2
            echo "       $preflight_wt_path (branch: $preflight_wt_branch, MR=$wt_state)" >&2
            echo "       Per GIT-WORKFLOW-STANDARDS.md §1.8 (hard gate)." >&2
            echo "" >&2
            echo "       Run:  oelite-gitlab.sh worktree-cleanup ${preflight_wt_path:t}" >&2
            echo "       Or:   oelite-gitlab.sh worktree-cleanup --all" >&2
            echo "" >&2
            echo "       To proceed anyway (spike/parallel work), re-run with --force," >&2
            echo "       or set OELITE_HUMAN=1 for a human-maintenance session." >&2
            ;;
          *)
            echo "" >&2
            echo "[WARN] Active worktree exists for agent '$agent':" >&2
            echo "       $preflight_wt_path (branch: $preflight_wt_branch, MR=$wt_state)" >&2
            echo "       Per GIT-WORKFLOW-STANDARDS.md §1.8, clean up after each task." >&2
            echo "" >&2
            echo "       Run:  oelite-gitlab.sh worktree-cleanup ${preflight_wt_path:t}" >&2
            ;;
        esac
      }
      while IFS= read -r preflight_line; do
        case "$preflight_line" in
          "")  # Record delimiter — evaluate the worktree we just finished parsing
            if [[ -n "$preflight_wt_path" && "$preflight_wt_path" == "$preflight_root_resolved/.worktrees/$agent"* ]]; then
              _preflight_report "$(_preflight_classify)"
            fi
            preflight_wt_path=""; preflight_wt_branch=""; preflight_stale=false
            ;;
          worktree\ *) preflight_wt_path="${preflight_line#worktree }" ;;
          branch\ *)   preflight_wt_branch="${preflight_line#branch refs/heads/}" ;;
          prunable\ *) preflight_stale=true ;;
        esac
      done < <(git -C "$preflight_root" worktree list --porcelain 2>/dev/null)

      # Handle the last record (no trailing blank line)
      if [[ -n "$preflight_wt_path" && "$preflight_wt_path" == "$preflight_root_resolved/.worktrees/$agent"* ]]; then
        _preflight_report "$(_preflight_classify)"
      fi
    fi

    if $preflight_blocked; then
      echo "[ERROR] Refusing to create worktree — stale worktree(s) for agent '$agent'. Run worktree-cleanup first." >&2
      return 1
    fi
  fi

  if [[ "$owner" != "$agent" ]]; then
    if [[ -z "${AGENT_IDS[$owner]:-}" ]]; then
      echo "[ERROR] Unknown owner: $owner" >&2
      echo "Valid owners: ${(j:, :)ALL_AGENTS}" >&2
      return 1
    fi
  fi

  local root
  root=$(repo_root) || return 1
  verify_worktree_push_config "$root" "$branch" || return 1
  install_worktree_hooks "$root" check || return 1
  local wt_suffix="$agent"
  if [[ -n "$issue" ]]; then
    wt_suffix="${agent}-${issue}"
  fi
  local wt_path="$root/.worktrees/$wt_suffix"

  if [[ -d "$wt_path" ]]; then
    echo "[ERROR] Worktree already exists for $wt_suffix at $wt_path" >&2
    return 1
  fi

  # ── Orphan worktree collision check ──
  # Detect orphaned worktree directories (e.g. from failed/interrupted operations)
  # before attempting git worktree add. An orphan is a .worktrees/<agent>* dir on disk
  # that is not tracked by git — git would refuse with "fatal: '<path>' already exists".
  # Suggest cleanup so the user is not stuck.
  local orphans="" orphan_rc=0
  orphans=$(detect_orphan_worktrees "$agent") || orphan_rc=$?
  if (( orphan_rc != 0 )) && [[ -z "$orphans" ]]; then
    echo '[ERROR] Could not check for orphan worktrees.' >&2
    return 1
  fi
  if [[ -n "$orphans" ]]; then
    echo "[ERROR] Orphaned worktree directory detected for agent '$agent':" >&2
    while IFS= read -r line; do
      [[ -n "$line" ]] && echo "       $line" >&2
    done <<< "$orphans"
    echo "" >&2
    echo "[ERROR] git worktree add would fail because the directory already exists." >&2
    echo "       This is typically caused by a failed or interrupted worktree-create." >&2
    echo "" >&2
    echo "       To clean up and proceed, remove the orphan directory manually" >&2
    echo "       (worktree-cleanup only handles registered worktrees):" >&2
    echo "" >&2
    echo "       Or remove manually:" >&2
    while IFS= read -r line; do
      [[ -n "$line" ]] && echo "         rm -rf \"$line\"" >&2
    done <<< "$orphans"
    echo "" >&2
    echo "[ERROR] Refusing to create worktree on top of orphan directory." >&2
    return 1
  fi

  # ── Check if local develop is stale (sync warning) ──
  if git show-ref --verify --quiet "refs/remotes/origin/develop" 2>/dev/null; then
    local behind_count
    behind_count=$(git rev-list --left-right --count "develop...origin/develop" 2>/dev/null | awk '{print $2}' || echo "0")
    if [[ "$behind_count" -gt 0 ]]; then
      echo "[WARN] Local develop is $behind_count commits behind origin/develop" >&2
      echo "       Recommend: oelite-gitlab.sh worktree-sync" >&2
      echo "       Or (refreshes origin/develop only, never the checked-out branch): git fetch origin --prune develop" >&2
    fi
  fi

  base_branch=${base_branch#origin/}
  echo "Fetching latest from origin..."
  git fetch origin --quiet || return 1

  if ! git show-ref --verify --quiet "refs/heads/$branch"; then
    if ! git show-ref --verify --quiet "refs/remotes/origin/$base_branch"; then
      echo "[ERROR] Base branch origin/$base_branch not found" >&2
      return 1
    fi
    echo "Creating branch $branch from origin/$base_branch..."
    # Never inherit upstream from the base, even with branch.autoSetupMerge=always.
    git branch --no-track "$branch" "refs/remotes/origin/$base_branch" || return 1
  fi

  echo "Creating worktree at $wt_path..."
  if ! git worktree add "$wt_path" "$branch"; then
    echo "[ERROR] git worktree add failed for $wt_path; inspect the checkout and branch before retrying." >&2
    return 1
  fi

  # An existing same-name remote feature branch may be used as upstream.
  if ! verify_worktree_upstream "$wt_path" "$branch"; then
    report_incomplete_worktree_setup "$wt_path" "upstream verification failed" "$branch"
    return 1
  fi

  if ! git config extensions.worktreeConfig true; then
    report_incomplete_worktree_setup "$wt_path" "could not enable worktree-specific configuration" "$branch"
    return 1
  fi

  # #220: pin the push policy to the worktree itself. A bare `git push` in an
  # agent worktree must fail closed instead of resolving through an inherited or
  # later-poisoned upstream. `branch.autoSetupMerge=always` makes `git worktree
  # add -b` / `git checkout -b` record a local-tracking upstream (remote=.,
  # merge=refs/heads/develop); with an ambient push.default=tracking,
  # `git push -u origin <branch>` then re-points that upstream at origin/develop
  # (the #220 misroute). push.default=nothing resolves -u to origin/<branch>,
  # keeps every push destination explicit (`git push origin <branch>` and
  # `git push -u origin <branch>` still work), and never rewrites the
  # repository- or user-level configuration.
  if ! git -C "$wt_path" config --worktree push.default nothing; then
    report_incomplete_worktree_setup "$wt_path" "could not set worktree-scoped push.default=nothing" "$branch"
    return 1
  fi

  local owner_name owner_email
  if ! owner_name=$(get_agent_name "$owner") || ! owner_email=$(get_agent_email "$owner") ||
     [[ -z "$owner_name" || -z "$owner_email" ]] ||
     ! git -C "$wt_path" config --worktree user.name "$owner_name" ||
     ! git -C "$wt_path" config --worktree user.email "$owner_email"; then
    report_incomplete_worktree_setup "$wt_path" "worktree owner identity configuration failed" "$branch"
    return 1
  fi

  # `.git-worktree-owner` is normally wrapper-generated, untracked metadata.
  # Some repos still track it (committed before it was gitignored); the path
  # then exists in the fresh checkout, so a noclobber write is a guaranteed
  # collision. Never fail the command for repository content: leave the tracked
  # file untouched, warn, and rely on the worktree-scoped git identity that was
  # just verified above as the authoritative owner source.
  local owner_metadata_tracked=false
  if git -C "$wt_path" ls-files --error-unmatch -- .git-worktree-owner >/dev/null 2>&1; then
    owner_metadata_tracked=true
    echo "[WARN] .git-worktree-owner is tracked in $branch; leaving the tracked file untouched." >&2
    echo "       Worktree owner DNA is recorded in git config: user.email=$owner_email" >&2
  elif ! (setopt noclobber; printf '%s\n' "$owner" > "$wt_path/.git-worktree-owner"); then
    report_incomplete_worktree_setup "$wt_path" "could not write .git-worktree-owner" "$branch"
    return 1
  fi

  local repo_rel_path
  repo_rel_path=$(basename "$root")
  local gitlab_project="oelite/$(git -C "$root" remote get-url origin 2>/dev/null | sed 's|.*oelite/||; s|\.git$||' || echo "unknown/$repo_rel_path")"

  # ── Install worktree hooks (worktree enforcement, #131) ──
  # Resolves the EFFECTIVE hooks directory (`git rev-parse --git-path hooks`
  # honors core.hooksPath for linked worktrees). Installs the pre-commit
  # enforcement hook and the pre-push destination guard, preserving any
  # unrelated hooks: a conflicting existing hook fails closed (no clobber,
  # no silently skipping the guard). Every hook is staged and verified before
  # either destination is published; a failure rolls back only files this
  # invocation created and reports the setup as INCOMPLETE.
  if ! install_worktree_hooks "$wt_path"; then
    report_incomplete_worktree_setup "$wt_path" "worktree hook installation failed" "$branch"
    return 1
  fi
  # Do not write a scope anchor or modify .gitignore until the hooks verify.
  local scope_content created_at
  if ! created_at=$(date -u +"%Y-%m-%dT%H:%M:%SZ"); then
    report_incomplete_worktree_setup "$wt_path" "could not determine scope creation time" "$branch"
    return 1
  fi
  scope_content="# OElite Worktree Scope — auto-generated by worktree-create
# This file is NOT committed (gitignored). It is a per-worktree context anchor.
# After context compaction, read this file to restore your working scope.
AGENT=$agent
WORKTREE=$wt_path
WORKTREE_REL=.worktrees/$wt_suffix
BRANCH=$branch
REPO=$repo_rel_path
REPO_ROOT=$root
GITLAB_PROJECT=$gitlab_project
TASK_TYPE=
ISSUE=$issue
TASK_DESCRIPTION=
CREATED_AT=$created_at"
  if ! (setopt noclobber; printf '%s\n' "$scope_content" > "$wt_path/.oe-scope"); then
    report_incomplete_worktree_setup "$wt_path" "could not write .oe-scope" "$branch"
    return 1
  fi

  if ! grep -qx '.oe-scope' "$wt_path/.gitignore" 2>/dev/null; then
    printf '%s\n' '.oe-scope' >> "$wt_path/.gitignore" || {
      report_incomplete_worktree_setup "$wt_path" "could not append .oe-scope to .gitignore" "$branch"
      return 1
    }
  fi

  # Final read-back: reread persisted metadata and require an exact match with
  # the requested task; existence or a stale file is not success.
  # A tracked `.git-worktree-owner` is repository content the wrapper must not
  # overwrite, so it is excluded from the equality check; the worktree-scoped
  # owner identity below is verified in both cases.
  local identity_name identity_email owner_metadata_verified=true push_mode
  if [[ "$owner_metadata_tracked" != true ]]; then
    if [[ -L "$wt_path/.git-worktree-owner" || ! -f "$wt_path/.git-worktree-owner" ]] ||
       ! cmp -s "$wt_path/.git-worktree-owner" <(print -r -- "$owner"); then
      owner_metadata_verified=false
    fi
  fi
  if [[ "$owner_metadata_verified" != true ]] ||
     [[ -L "$wt_path/.oe-scope" || ! -f "$wt_path/.oe-scope" ]] ||
     ! cmp -s "$wt_path/.oe-scope" <(print -r -- "$scope_content") ||
     ! identity_name=$(git -C "$wt_path" config -z --get user.name) || [[ "$identity_name" != "$owner_name"$'\0' ]] ||
     ! identity_email=$(git -C "$wt_path" config -z --get user.email) || [[ "$identity_email" != "$owner_email"$'\0' ]] ||
     ! push_mode=$(git -C "$wt_path" config -z --get push.default) || [[ "$push_mode" != nothing$'\0' ]] ||
     ! grep -Fxq '.oe-scope' "$wt_path/.gitignore"; then
    report_incomplete_worktree_setup "$wt_path" "final metadata verification failed" "$branch"
    return 1
  fi

  if [[ "$owner" != "$agent" ]]; then
    echo "[OK] Worktree created for executor $agent (owner: $owner)"
  else
    echo "[OK] Worktree created for $wt_suffix"
  fi
  echo "  Path:   $wt_path"
  echo "  Branch: $branch"
  echo "  Owner:  $owner_name <$owner_email> (owner DNA)"
  echo "  Scope:  $wt_path/.oe-scope (compaction-resilient context anchor)"
  if [[ -n "$issue" ]]; then
    echo "  Issue:  #$issue"
  fi
  if [[ "$owner" != "$agent" ]]; then
    echo "  Executor: $agent (using owner's GitLab identity)"
  fi
  echo ""
  echo "  To update scope after task assignment (use the self-locating launcher — works from any CWD):"
  local _launcher="$SCRIPT_DIR/oelite-gitlab"
  if [[ -n "$issue" ]]; then
    echo "    $_launcher oe-scope $agent $issue --task-type backend-impl --desc 'Implement JWT refresh'"
  else
    echo "    $_launcher oe-scope $agent --task-type backend-impl --desc 'Implement JWT refresh'"
  fi
  echo ""
  echo "  ⚠️  IMPORTANT: After sync, do NOT work in the main directory."
  echo "     Always cd into the worktree: cd .worktrees/$wt_suffix/"
  echo "     The pre-commit hook will block commits outside the worktree."
}

cmd_worktree_sync() {
  # ── Safe sync: updates local develop without checking it out ──
  # Replaces the dangerous pattern: git checkout develop && git pull origin develop
  # This avoids the footgun of switching to develop and then forgetting to switch back.
  local root
  root=$(repo_root)

  echo "Syncing local develop from origin/develop (without switching branch)..."
  echo ""

  # Check if we're in a worktree — if so, warn
  if [[ "$root" == *"/.worktrees/"* ]]; then
    echo "[WARN] You are inside a worktree. The sync command updates the main"
    echo "       directory's develop branch. Run this from the main repo root."
    echo "       Current worktree: $root"
    echo "       To sync this worktree's feature branch, use: oelite-gitlab.sh sync <agent>"
    echo ""
    echo "       Continuing anyway..."
    echo ""
  fi

  # Explicit destination works even with a restricted remote fetch configuration.
  git fetch --no-tags origin '+refs/heads/develop:refs/remotes/origin/develop' --quiet 2>&1 || {
    echo "[ERROR] Failed to fetch origin/develop. Check network, origin access, or missing remote develop branch." >&2
    return 1
  }
  echo "[OK] origin/develop refreshed"

  local records line checkout_path="" pinned=false
  records=$(git worktree list --porcelain) || return 1
  while IFS= read -r line; do
    case "$line" in
      worktree\ *) checkout_path="${line#worktree }" ;;
      'branch refs/heads/develop')
        echo "[INFO] Local develop unchanged: checked out at $checkout_path"
        pinned=true
        ;;
    esac
  done <<< "$records"
  $pinned && { refresh_managed_hooks "$root"; return 0; }

  local old target
  target=$(git rev-parse refs/remotes/origin/develop) || return 1
  old=$(git rev-parse --verify refs/heads/develop 2>/dev/null) || old=""
  if [[ -n "$old" ]] && ! git merge-base --is-ancestor "$old" "$target"; then
    echo "[WARN] Local develop is ahead or divergent; preserved. origin/develop is current."
    refresh_managed_hooks "$root"
    return 0
  fi
  # Compare-and-swap prevents overwriting a concurrently advanced branch.
  git update-ref refs/heads/develop "$target" "$old" || return 1
  echo "[OK] Local develop synced to origin/develop (fast-forward only)"
  echo "  Current HEAD: $(git log -1 --oneline develop)"
  refresh_managed_hooks "$root"
}

cmd_worktree_list() {
  local root
  root=$(repo_root)

  printf "%-12s │ %-35s │ %-12s │ %s\n" "AGENT" "BRANCH" "LAST COMMIT" "PATH"
  print_separator 100

  local found=false

  git worktree list --porcelain | while read -r line; do
    case "$line" in
      worktree\ *)
        wt_path="${line#worktree }"
        ;;
      branch\ *)
        branch="${line#branch refs/heads/}"
        ;;
      HEAD\ *)
        ;;
      "")
        if [[ "$wt_path" == "$root/.worktrees/"* ]]; then
          agent_name="${wt_path#$root/.worktrees/}"
          found=true

          last_commit_date=$(git -C "$wt_path" log -1 --format="%ci" 2>/dev/null | cut -d' ' -f1)
          if [[ -z "$last_commit_date" ]]; then
            last_commit_date="—"
          fi

          behind_count=""
          if git -C "$wt_path" show-ref --verify --quiet "refs/remotes/origin/develop" 2>/dev/null; then
            behind_count=$(git -C "$wt_path" rev-list --left-right --count "origin/develop...HEAD" 2>/dev/null | awk '{print $2}')
            if [[ "$behind_count" -gt 0 ]] 2>/dev/null; then
              behind_count=" (↓$behind_count)"
            else
              behind_count=""
            fi
          fi

          printf "%-12s │ %-35s │ %-12s │ %s%s\n" "$agent_name" "$branch" "$last_commit_date" "$wt_path" "$behind_count"
        fi
        wt_path=""
        branch=""
        ;;
    esac
  done

  if ! git worktree list --porcelain | grep -q "$root/.worktrees/"; then
    echo "No active agent worktrees found."
  fi
}

remove_clean_worktree() {
  local root="$1" wt_path="$2" changes
  [[ -n "$root" && -d "$wt_path" && "${wt_path:A}" == "$wt_path" ]] || return 1
  # Read-only dirtiness probe. GIT_OPTIONAL_LOCKS=0 stops `git status` from
  # taking the index lock to refresh cached stat info: a fail-closed
  # inspection must not mutate the worktree it judges. An index rewrite in
  # this probe is the only candidate writer in the window of the
  # pipeline-19408 flake (job 163889), where an unmerged index lost its
  # conflict stages between two status probes; eliminating the write closes
  # that class. See tests/regression/test_issue162_approve_cleanup.zsh.
  changes=$(GIT_OPTIONAL_LOCKS=0 git -C "$wt_path" status --porcelain=v1 --untracked-files=all --ignored) || return 1
  # Wrapper-generated, ignored metadata is expected in real agent worktrees.
  changes=$(printf '%s\n' "$changes" | sed '/^!! \.oe-scope$/d; /^!! \.git-worktree-owner$/d') || return 1
  [[ -z "$changes" ]] || {
    echo "[BLOCKED] Worktree has local changes or ignored files: $wt_path" >&2
    return 1
  }
  git -C "$root" worktree remove -- "$wt_path"
}

cmd_worktree_remove() {
  local wt_id="$1"
  shift

  if [[ $# -ne 0 ]]; then
    echo '[ERROR] worktree-remove only removes the checkout; use worktree-cleanup <worktree-id> --delete-branch --mr <iid> --expect-sha <sha>.' >&2
    return 1
  fi

  local parsed
  parsed=$(parse_worktree_id "$wt_id")
  local agent="${parsed% *}"
  local issue="${parsed#* }"

  validate_agent "$agent" || return 1
  check_worktree_exists "$agent" "$issue" || return 1

  local wt_path
  wt_path=$(worktree_path "$agent" "$issue")
  echo "Removing worktree for $wt_id..."
  remove_clean_worktree "$(main_repo_root)" "$wt_path" || return 1

  echo "[OK] Worktree removed for $wt_id"
}

get_gitlab_project_path() {
  local root="${1:-$(repo_root)}"
  local url_path
  url_path=$(git -C "$root" remote get-url origin 2>/dev/null | sed 's|.*oelite/||; s|\.git$||' || true)
  if [[ -n "$url_path" ]]; then
    echo "oelite/$url_path"
  else
    echo "oelite/$(basename "$root")"
  fi
}

main_repo_root() {
  local worktree_root gitrepo

  # Resolve the repository from the caller's current directory. The wrapper can
  # be invoked through a path in another checkout, so SCRIPT_DIR is deliberately
  # not used here: it identifies the helper scripts, not the target repository.
  worktree_root=$(git rev-parse --show-toplevel 2>/dev/null) || {
    echo "[ERROR] Not inside a git repository" >&2
    return 1
  }

  # --git-common-dir may be relative when called from a linked worktree. Anchor
  # that relative path to Git's worktree root instead of the caller's CWD.
  gitrepo=$(git -C "$worktree_root" rev-parse --git-common-dir 2>/dev/null) || {
    echo "[ERROR] Could not resolve the git common directory" >&2
    return 1
  }
  if [[ "$gitrepo" != /* ]]; then
    gitrepo="$worktree_root/$gitrepo"
  fi
  dirname "${gitrepo:A}"
}

get_mr_state_for_branch() {
  local project_path="$1"
  local source_branch="$2"
  local _api_response _api_count state encoded_branch

  local encoded_path
  encoded_path=$(url_encode_path "$project_path")

  local pat
  pat=$(get_pat emma)

  encoded_branch=$(url_encode_query "$source_branch") || return 1
  for state in opened merged closed; do
    api_get "/projects/$encoded_path/merge_requests?scope=all&state=${state}&source_branch=${encoded_branch}&per_page=10" "$pat" 2>/dev/null || return 1
    _api_response="$_API_RESPONSE"
    if [[ "$_API_STATUS" == "200" ]]; then
      _api_count=$(printf '%s' "$_api_response" | python3 -c '
import sys, json
try:
  data = json.loads(sys.stdin.read())
except (ValueError, TypeError):
  sys.exit(2)
if not isinstance(data, list):
  sys.exit(2)
print(len(data))
' 2>/dev/null) || {
        echo "[ERROR] GitLab dependency response was malformed for project=$project_path branch=$source_branch state=$state" >&2
        return 1
      }
      if [[ "$_api_count" -gt 0 ]]; then
        echo "$state"
        return 0
      fi
    else
      # INFRA-288 review fix (Grace, MR !91 warning #2): FAIL CLOSED on API
      # error. Swallowing non-200 and returning "not_found" would allow a
      # branch deletion when GitLab is unreachable. The guard must refuse.
      echo "[ERROR] GitLab API query failed (status=$_API_STATUS) for project=$project_path branch=$source_branch state=$state" >&2
      return 1
    fi
  done

  echo "not_found"
  return 0
}

# Scan every page of the project's PAT-visible open MR inventory. Require
# explicit, consistent offset metadata; never follow URLs from headers.
assert_no_open_mr_references_branch() {
  local endpoint="$1" project_id="$2" branch="$3" pat="$4"
  local page=1 total='' pages='' reported_total reported_pages count next ids seen=' '
  local header iid link_value
  for (( page=1; page<=100; page++ )); do
    api_get "$endpoint?state=opened&scope=all&order_by=created_at&sort=asc&per_page=100&page=$page" "$pat" || return 1
    [[ "$_API_STATUS" == 200 ]] || return 1
    for header in x-page x-per-page x-total x-total-pages x-next-page; do
      [[ $(api_header_count "$header") == 1 ]] || return 1
    done
    [[ $(api_header x-page) == "$page" && $(api_header x-per-page) == 100 ]] || return 1
    reported_total=$(api_header x-total)
    reported_pages=$(api_header x-total-pages)
    next=$(api_header x-next-page)
    [[ "$reported_total" =~ '^(0|[1-9][0-9]{0,4})$' && "$reported_pages" =~ '^(0|[1-9][0-9]{0,2})$' ]] || return 1
    if (( page == 1 )); then
      total=$reported_total pages=$reported_pages
      (( pages == (total + 99) / 100 || (total == 0 && pages == 1) )) || return 1
      (( pages <= 100 )) || return 1
    fi
    [[ "$reported_total" == "$total" && "$reported_pages" == "$pages" ]] || return 1
    count=$(( total - (page - 1) * 100 ))
    (( count <= 100 )) || count=100
    ids=$(printf '%s' "$_API_RESPONSE" | python3 -c '
import json, sys

def unique(pairs):
    obj = dict(pairs)
    if len(obj) != len(pairs):
        raise ValueError()
    return obj

project, count, branch = int(sys.argv[1]), int(sys.argv[2]), sys.argv[3]
try:
    rows = json.load(sys.stdin, object_pairs_hook=unique)
    if type(rows) is not list or len(rows) != count:
        sys.exit(1)
    for mr in rows:
        if type(mr) is not dict or mr.get("state") != "opened":
            sys.exit(1)
        iid, source, target = (mr.get(k) for k in ("iid", "source_project_id", "target_project_id"))
        src, dst = mr.get("source_branch"), mr.get("target_branch")
        if not all(type(n) is int and n > 0 for n in (iid, source, target)) or target != project:
            sys.exit(1)
        if not all(isinstance(s, str) and s and not any(ord(c) <= 32 or ord(c) == 127 for c in s) for s in (src, dst)):
            sys.exit(1)
        if dst == branch or (source == project and src == branch):
            print("[BLOCKED] Open MR !{} references the branch".format(iid), file=sys.stderr)
            sys.exit(1)
        print(iid)
except (ValueError, RecursionError):
    sys.exit(1)
' "$project_id" "$count" "$branch") || return 1
    for iid in ${(f)ids}; do
      [[ "$seen" != *" $iid "* ]] || return 1
      seen+="$iid "
    done
    [[ $(api_header_count link) -le 1 ]] || return 1
    if [[ $(api_header_count link) == 1 ]]; then
      link_value=$(api_header link)
      [[ $(printf '%s' "$link_value" | mr_update_link_rel next) == "$next" ]] || return 1
      [[ $(printf '%s' "$link_value" | mr_update_link_rel last) == "$pages" ]] || return 1
    fi
    if (( page >= pages )); then
      [[ -z "$next" ]] || return 1
      return 0
    fi
    [[ "$next" == "$((page + 1))" ]] || return 1
  done
  return 1
}

# _strip_origin_userinfo — remove credential userinfo from an HTTPS remote URL's
# AUTHORITY only (https://userinfo@host/rest), never from an @ in the path.
# Clean URLs and non-HTTPS URLs are returned unchanged. Never echoes the URL.
_strip_origin_userinfo() {
  local url="$1" rest authority host tail
  case "$url" in
    https://*@*) ;;
    *) print -r -- "$url"; return 0 ;;
  esac
  rest="${url#https://}"        # userinfo@host/path...
  authority="${rest%%/*}"       # userinfo@host
  case "$authority" in
    *@*) ;;
    *) print -r -- "$url"; return 0 ;;   # @ only appears in the path — unchanged
  esac
  host="${authority##*@}"
  [[ -n "$host" ]] || { print -r -- "$url"; return 0; }
  tail="${rest#"$authority"}"   # starts with "/" or is empty
  print -r -- "https://${host}${tail}"
}

cleanup_reviewed_local_branch() {
  local root="$1" wt_id="$2" iid="$3" sha="$4"
  local wt_path="$root/.worktrees/$wt_id" origin project branch ref pat endpoint project_id confirmed_sha worktrees
  origin=$(git -C "$root" remote get-url origin) || return 1
  # #310/#311: an authenticated HTTPS remote embeds credential userinfo
  # (https://user:token@host/group/project.git). Strip it defensively so the
  # host-prefix match below binds exactly like a clean remote. The URL is
  # never echoed, and a URL that still does not bind stays fail-closed.
  # #311: strip userinfo from the AUTHORITY ONLY (scheme://userinfo@host) —
  # an @ that appears later in the path is part of the path, never userinfo.
  origin=$(_strip_origin_userinfo "$origin")
  case "$origin" in
    "$OELITE_GITLAB_HOST/"*) project=${origin#"$OELITE_GITLAB_HOST/"} ;;
    git@${OELITE_GITLAB_HOST#https://}:*) project=${origin#*:} ;;
    ssh://git@${OELITE_GITLAB_HOST#https://}/*) project=${origin#ssh://git@${OELITE_GITLAB_HOST#https://}/} ;;
    *) echo '[BLOCKED] Cannot bind origin to the configured GitLab host.' >&2; return 1 ;;
  esac
  project=${project%.git}
  [[ "$project" =~ '^oelite(/[A-Za-z0-9_][A-Za-z0-9_.-]*)+$' ]] || return 1
  [[ -d "$wt_path" && "${wt_path:A}" == "$wt_path" && "$wt_path" != "$(git rev-parse --show-toplevel)" ]] || {
    echo '[BLOCKED] Select an existing worktree and run from another checkout.' >&2
    return 1
  }
  worktrees=$(git -C "$root" worktree list --porcelain) || return 1
  if ! grep -Fxq "worktree $wt_path" <<< "$worktrees"; then
    echo "[BLOCKED] $wt_id is not a registered worktree of this repository." >&2
    return 1
  fi
  # A detached HEAD has no local branch to delete. Refuse explicitly rather
  # than returning non-zero with no diagnostic (#287): the operator needs to
  # know that `worktree-remove <worktree-id>` removes the checkout only.
  if ! ref=$(git -C "$wt_path" symbolic-ref --quiet HEAD); then
    echo "[SKIP] $wt_id is in detached HEAD state: there is no local branch to delete." >&2
    echo "[SKIP] To remove the checkout only, run: worktree-remove $wt_id" >&2
    return 1
  fi
  [[ "$ref" == refs/heads/* && "$(git -C "$root" show-ref --hash --verify "$ref")" == "$sha" ]] || {
    echo '[BLOCKED] Local branch must point to the reviewed SHA.' >&2
    return 1
  }
  branch=${ref#refs/heads/}
  case "$branch" in main|master|develop|uat)
    echo "[BLOCKED] $wt_id is on protected branch '$branch'; refusing to delete it." >&2
    return 1 ;;
  esac
  pat=$(get_pat emma) || return 1
  endpoint="/projects/$(url_encode_path "$project")/merge_requests"
  if ! api_get "$endpoint/$iid" "$pat" || [[ "$_API_STATUS" != 200 ]] ||
      ! confirmed_sha=$(printf '%s' "$_API_RESPONSE" | mr_merge_response_sha) || [[ "$confirmed_sha" != "$sha" ]] ||
      ! project_id=$(printf '%s' "$_API_RESPONSE" | python3 -c '
import json, sys
mr = json.load(sys.stdin)
iid, branch = int(sys.argv[1]), sys.argv[2]
project = mr.get("project_id")
if (type(project) is not int or project <= 0 or type(mr.get("iid")) is not int or mr["iid"] != iid
    or mr.get("state") != "merged" or mr.get("source_branch") != branch
    or any(type(mr.get(k)) is not int or mr[k] != project for k in ("source_project_id", "target_project_id"))):
    sys.exit(1)
print(project)
' "$iid" "$branch" 2>/dev/null); then
    echo '[BLOCKED] No confirmed same-project merge for this MR, branch and reviewed SHA.' >&2
    return 1
  fi
  assert_no_open_mr_references_branch "$endpoint" "$project_id" "$branch" "$pat" || {
    echo '[BLOCKED] Open MR dependency or incomplete project inventory.' >&2
    return 1
  }
  if [[ "$(git -C "$wt_path" symbolic-ref --quiet HEAD)" != "$ref" ||
       "$(git -C "$root" show-ref --hash --verify "$ref")" != "$sha" ]]; then
    echo '[BLOCKED] Worktree branch or reviewed SHA changed before removal; nothing removed.' >&2
    return 1
  fi
  remove_clean_worktree "$root" "$wt_path" || return 1
  worktrees=$(git -C "$root" worktree list --porcelain) || return 1
  if grep -Fxq "branch $ref" <<< "$worktrees" || ! git -C "$root" update-ref --no-deref -d "$ref" "$sha"; then
    echo '[BLOCKED] Worktree removed; local branch retained (checked out or tip changed).' >&2
    return 1
  fi
  echo "[OK] Removed $wt_id and deleted local branch $branch at $sha. No remote branch deletion."
}

cmd_worktree_cleanup() {
  local target_agent="" delete_branch=false mr_iid="" reviewed_sha=""
  local sweep_all=false check_stale=false do_cleanup=false
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --delete-branch) delete_branch=true; shift ;;
      --all)           sweep_all=true; shift ;;
      --check-stale)   check_stale=true; shift ;;
      --cleanup)       do_cleanup=true; shift ;;
      --agent)         [[ $# -ge 2 ]] || { echo '[ERROR] --agent requires a value' >&2; return 1; }
                       target_agent="$2"; shift 2 ;;
      --mr)            [[ -z "$mr_iid" && "${2:-}" =~ '^[1-9][0-9]*$' ]] || { echo '[ERROR] --mr requires one positive MR IID' >&2; return 1; }
                       mr_iid="$2"; shift 2 ;;
      --sha|--expect-sha)
                       [[ -z "$reviewed_sha" && "${2:-}" =~ '^[0-9a-fA-F]{40}$' ]] || { echo '[ERROR] --expect-sha requires one full 40-hex SHA' >&2; return 1; }
                       reviewed_sha="${2:l}"; shift 2 ;;
      -*)
        echo "[ERROR] Unknown option: $1" >&2
        echo "Usage: worktree-cleanup <worktree-id>" >&2
        echo "       worktree-cleanup <worktree-id> --delete-branch --mr <iid> --expect-sha <sha>" >&2
        echo "       worktree-cleanup --all | --check-stale [--agent <agent>] [--cleanup]" >&2
        echo "       An agent-only argument matching more than one worktree is refused; use one exact worktree ID." >&2
        return 1 ;;
      *)
        [[ -z "$target_agent" ]] || { echo '[ERROR] Supply only one worktree selector' >&2; return 1; }
        target_agent="$1"; shift ;;
    esac
  done

  local root current_wt_path gitlab_project parsed agent issue
  root=$(main_repo_root) || return 1
  current_wt_path=$(git rev-parse --show-toplevel 2>/dev/null || true)
  gitlab_project=$(get_gitlab_project_path "$root")

  if $check_stale; then
    local line wt_path="" branch="" prunable_reason="" found_stale=false
    echo "=== Worktree Stale Check ==="
    echo "Project: $gitlab_project"
    echo ""
    while IFS= read -r line; do
      case "$line" in
        worktree\ *) wt_path="${line#worktree }" ;;
        branch\ refs/heads/*) branch="${line#branch refs/heads/}" ;;
        prunable\ *) prunable_reason="${line#prunable }" ;;
        '')
          if [[ -n "$wt_path" && "$wt_path" == "$root/.worktrees/"* && -n "$prunable_reason" ]]; then
            found_stale=true
            if [[ -z "$target_agent" || "$wt_path" == "$root/.worktrees/$target_agent"* ]]; then
              echo "[STALE] ${wt_path#$root/.worktrees/} | ${prunable_reason} (orphan); local branch retained"
            fi
          fi
          wt_path='' branch='' prunable_reason='' ;;
      esac
    done <<< "$(git -C "$root" worktree list --porcelain)"
    if ! $found_stale; then
      echo "No stale worktrees found."
    fi
    if $do_cleanup; then
      echo ""
      echo "=== Pruning registered orphan metadata (branches retained) ==="
      git -C "$root" worktree prune || return 1
      echo "[OK] Prune complete."
    else
      echo ""
      echo "To prune registered orphan metadata, run:"
      echo "  worktree-cleanup --check-stale --cleanup"
    fi
    return 0
  fi

  if $delete_branch; then
    if $sweep_all || $do_cleanup || [[ -z "$target_agent" || -z "$mr_iid" || -z "$reviewed_sha" ]]; then
      echo '[ERROR] Branch deletion requires one exact worktree ID, --mr <iid> and --expect-sha <reviewed-sha>.' >&2
      return 1
    fi
    parsed=$(parse_worktree_id "$target_agent") || return 1
    validate_agent "${parsed% *}" || return 1
    cleanup_reviewed_local_branch "$root" "$target_agent" "$mr_iid" "$reviewed_sha"
    return $?
  fi
  if [[ -n "$mr_iid$reviewed_sha" ]]; then
    echo '[ERROR] --mr and --expect-sha are only valid with --delete-branch.' >&2
    return 1
  fi
  if $do_cleanup; then
    echo '[ERROR] --cleanup is only valid with --check-stale (prunes registered orphan metadata).' >&2
    return 1
  fi
  if ! $sweep_all; then
    [[ -n "$target_agent" ]] || { echo '[ERROR] Supply one exact worktree ID, or --all for the bulk sweep' >&2; return 1; }
    parsed=$(parse_worktree_id "$target_agent") || return 1
    agent="${parsed% *}"
    issue="${parsed#* }"
    validate_agent "$agent" || return 1
  fi

  local inventory line wt_path="" branch="" prunable_reason="" mr_state cleaned=0 matched=0 orphans=0
  inventory=$(git -C "$root" worktree list --porcelain) || return 1
  if ! $sweep_all && [[ -z "$issue" ]]; then
    # #162 (BUG-INFRA-APPROVAL-CLEANUP): an agent-only selector is ambiguous
    # whenever it matches more than one worktree — a broad agent-prefixed
    # sweep destroyed in-flight work in daniel-1921/1922/1923 under
    # oelite/uranus/origin-auth. Count the matches first and refuse before
    # any worktree is inspected for deletion. One exact worktree ID per
    # invocation; --all remains the only bulk mode.
    local ambiguous_count=0 ambiguous_ids="" scan_line scan_wt
    while IFS= read -r scan_line; do
      case "$scan_line" in
        worktree\ *) scan_wt="${scan_line#worktree }" ;;
        '')
          if [[ "$scan_wt" == "$root/.worktrees/$target_agent" ||
                "$scan_wt" == "$root/.worktrees/$agent-"* ]]; then
            ambiguous_ids+="${scan_wt#$root/.worktrees/}"$'\n'
            ambiguous_count=$((ambiguous_count + 1))
          fi
          scan_wt='' ;;
      esac
    done <<< "$inventory"$'\n'
    if (( ambiguous_count > 1 )); then
      echo "[ERROR] Refusing ambiguous agent-only cleanup: '$target_agent' matches $ambiguous_count worktrees:" >&2
      printf '%s' "$ambiguous_ids" | sed 's/^/       - /'
      echo "       Target one exact worktree ID:  worktree-cleanup <worktree-id>" >&2
      echo "       (IDs are listed by worktree-list; use --all for the explicit bulk sweep)" >&2
      return 1
    fi
  fi
  # Prune stale registrations before the hygiene loop in every proceed mode:
  # the [ORPHAN] report below states "registered metadata pruned", so that
  # must be true whether the caller targeted one worktree or swept the repo.
  # The ambiguous-refusal path above returns before this point, so a refused
  # invocation stays fully read-only. Local branches are always retained.
  git -C "$root" worktree prune || return 1
  while IFS= read -r line; do
    case "$line" in
      worktree\ *) wt_path="${line#worktree }"; branch=''; prunable_reason='' ;;
      branch\ refs/heads/*) branch="${line#branch refs/heads/}" ;;
      prunable\ *) prunable_reason="${line#prunable }" ;;
      '')
        [[ "$wt_path" == "$root/.worktrees/"* ]] || continue
        if ! $sweep_all; then
          [[ "$wt_path" == "$root/.worktrees/$target_agent" ||
             ( -z "$issue" && "$wt_path" == "$root/.worktrees/$agent-"* ) ]] || continue
        fi
        matched=$((matched + 1))
        if [[ -n "$prunable_reason" ]]; then
          orphans=$((orphans + 1))
          echo "[ORPHAN] $wt_path; registered metadata pruned, local branch retained"
        elif [[ "$wt_path" == "$current_wt_path" || ! -d "$wt_path" || -z "$branch" ]]; then
          echo "[SKIP] $wt_path (current checkout, missing directory, or detached HEAD)"
        else
          mr_state=$(get_mr_state_for_branch "$gitlab_project" "$branch" 2>/dev/null) || mr_state=api_error
          case "$mr_state" in
            merged|closed|not_found)
              if remove_clean_worktree "$root" "$wt_path"; then
                echo "[OK] Removed $wt_path (local branch $branch retained)"
                cleaned=$((cleaned + 1))
              else
                echo "[SKIP] $wt_path could not be removed safely; local branch retained"
              fi ;;
            *) echo "[SKIP] $wt_path ($branch) MR=$mr_state; open, unverifiable or unknown state keeps the checkout" ;;
          esac
        fi
        wt_path='' branch='' prunable_reason='' ;;
    esac
  done <<< "$inventory"$'\n'
  if (( matched == 0 )); then
    echo "[INFO] No worktree found for ${target_agent:-the sweep}"
  elif ! $sweep_all && (( cleaned == 0 && orphans == 0 )); then
    # #162: a targeted invocation that removed nothing fails closed — the
    # operator asked for this exact worktree and it is not cleanly removable
    # (open/unverifiable MR, dirty tree, current checkout, or detached HEAD).
    # Bulk --all keeps its non-zero-free reporting semantics.
    echo "[ERROR] Targeted cleanup removed nothing: the selected worktree was skipped (see [SKIP]/[BLOCKED] above); refusing (fail closed)." >&2
    return 1
  else
    echo "[OK] Worktree hygiene complete: $cleaned clean checkout(s) removed, $orphans orphan metadata record(s) pruned, all local branches retained"
  fi
}

cmd_worktree_check_stale() {
  cmd_worktree_cleanup --check-stale "$@"
}

cmd_mr_create() {
  local agent="${2:-}"
  validate_agent "$agent" || return 1
  identity_audit_run "mr-create" "$agent" "${1:-} ${3:-}->${4:-}" cmd_mr_create_impl "$@"
}

cmd_mr_create_impl() {
  local project_path="$1"
  local agent="$2"
  local source_branch="$3"
  local target_branch="$4"
  local title="$5"
  shift 5

  # #259: optional --allow-parallel-mr "<reason>" override. Any non-flag token
  # left over is the (optional) description, matching the legacy positional API.
  local description="" allow_parallel=0 parallel_reason="" _arg
  while (( $# )); do
    _arg="$1"
    case "$_arg" in
      --allow-parallel-mr)
        allow_parallel=1; shift
        if (( $# )); then parallel_reason="$1"; shift; fi ;;
      *)
        if [[ -z "$description" ]]; then description="$_arg"; fi
        shift ;;
    esac
  done

  validate_agent "$agent" || return 1

  local encoded_path
  encoded_path=$(url_encode_path "$project_path")

  local pat
  pat=$(get_pat "$agent")

  # ── #259: refuse a second OPEN MR that references the same issue ──
  # Extract the issue references (#<iid>) from the NEW title/description; if
  # none, there is nothing to guard. Fetch the OPEN MR list with the canonical
  # fail-closed paginated fetcher (audit_fetch_paginated / audit_concat_pages,
  # the same primitive issue-audit uses) and refuse when an existing open MR
  # references the same issue, unless the caller explicitly overrides with a
  # stated reason (recorded in the MR description).
  local new_refs
  new_refs=$(python3 -c '
import re, sys
text = "\n".join(sys.argv[1:])
print(" ".join(str(r) for r in sorted({int(m.group(1)) for m in re.finditer(r"#(\d+)\b", text)})))
' "$title" "$description")
  if [[ -n "$new_refs" ]]; then
    local pre_dir pre_result="" pre_rc=0
    if ! pre_dir=$(mktemp -d); then
      echo "[ERROR] mr-create preflight: cannot create temp dir; refusing (fail closed, #259)." >&2
      return 1
    fi
    pre_result=$(audit_fetch_paginated "/projects/$encoded_path/merge_requests?scope=all&state=opened" "$pat" "$pre_dir") || pre_rc=$?
    if (( pre_rc != 0 )); then
      echo "[ERROR] mr-create preflight: failed to read open MRs (${pre_result:-transport error}); refusing (fail closed, #259)." >&2
      rm -rf "$pre_dir"
      return 1
    fi
    local _pages _total _overflow
    read -r _pages _total _overflow <<< "$pre_result"
    if [[ "${_overflow:-0}" != "0" ]]; then
      echo "[ERROR] mr-create preflight: open-MR list too large to read completely; refusing (fail closed, #259)." >&2
      rm -rf "$pre_dir"
      return 1
    fi
    local open_mrs_json
    if ! open_mrs_json=$(audit_concat_pages "$pre_dir"/page-*.json); then
      echo "[ERROR] mr-create preflight: malformed open-MR response; refusing (fail closed, #259)." >&2
      rm -rf "$pre_dir"
      return 1
    fi
    rm -rf "$pre_dir"
    local conflicts
    if ! conflicts=$(python3 -c '
import json, re, sys
new = {int(x) for x in sys.argv[1].split()}
try:
    mrs = json.loads(sys.argv[2])
except Exception:
    sys.exit(7)
if not isinstance(mrs, list):
    sys.exit(7)
out = []
for mr in mrs:
    if not isinstance(mr, dict):
        continue
    text = (mr.get("title") or "") + "\n" + (mr.get("description") or "")
    refs = {int(m.group(1)) for m in re.finditer(r"#(\d+)\b", text)}
    inter = refs & new
    if inter:
        out.append("!%s(#%s)" % (mr.get("iid"), ",#".join(str(i) for i in sorted(inter))))
print("; ".join(out))
' "$new_refs" "$open_mrs_json"); then
      echo "[ERROR] mr-create preflight: conflict scan failed; refusing (fail closed, #259)." >&2
      return 1
    fi
    if [[ -n "$conflicts" && $allow_parallel -ne 1 ]]; then
      echo "[ERROR] mr-create: an OPEN MR already references the same issue ($conflicts)." >&2
      echo "        A second parallel delivery on one issue must be deliberate (#259)." >&2
      echo "        Re-run with: --allow-parallel-mr \"<reason>\"  (the reason is recorded in the MR description)." >&2
      return 1
    fi
    if [[ -n "$conflicts" && $allow_parallel -eq 1 ]]; then
      description="${description}${description:+$'\n\n'}[parallel-mr #259] Overlaps open MR(s) $conflicts — reason: ${parallel_reason:-<unspecified>}"
    fi
  fi

  local data
  data=$(python3 -c "
import json, sys
mr = {
    'source_branch': $(json_encode_value "$source_branch"),
    'target_branch': $(json_encode_value "$target_branch"),
    'title': $(json_encode_value "$title"),
    'remove_source_branch': True,
    'squash_on_merge': True
}
desc = $(json_encode_value "$description")
if desc:
    mr['description'] = desc
print(json.dumps(mr))
")

  api_post "/projects/$encoded_path/merge_requests" "$pat" "$data"

  if [[ "$_API_STATUS" == "201" ]]; then
    local mr_iid mr_url
    mr_iid=$(printf '%s' "$_API_RESPONSE" | json_get "iid" "")
    mr_url=$(printf '%s' "$_API_RESPONSE" | json_get "web_url" "")
    echo "[OK] Merge request created"
    echo "  IID:    !$mr_iid"
    echo "  URL:    $mr_url"
    echo "  Title:  $title"
    echo "  $source_branch → $target_branch"
  else
    echo "[ERROR] Failed to create MR (HTTP $_API_STATUS)" >&2
    api_error_hint "$_API_STATUS" "$project_path"
    echo "$_API_RESPONSE" >&2
    return 1
  fi
}

cmd_mr_list() {
  local project_path="$1"

  local encoded_path
  encoded_path=$(url_encode_path "$project_path")

  local pat
  pat=$(get_pat "emma")
  api_get "/projects/$encoded_path/merge_requests?state=opened&per_page=100" "$pat"

  if [[ "$_API_STATUS" != "200" ]]; then
    echo "[ERROR] Failed to fetch MRs (HTTP $_API_STATUS)" >&2
    api_error_hint "$_API_STATUS" "$project_path"
    echo "$_API_RESPONSE" >&2
    return 1
  fi

  printf '%s\n' "$_API_RESPONSE" | python3 -c '
import sys, json
mrs = json.load(sys.stdin)
if not mrs:
    print("No open merge requests found.")
    sys.exit(0)
print("{:<6} | {:<45} | {:<18} | {:<35} | {:<12} | Reviewers".format("IID", "Title", "Author", "Source -> Target", "Status"))
print("-" * 140)
for mr in mrs:
    iid = str(mr.get("iid", ""))
    title = mr.get("title", "")[:45]
    author = mr.get("author", {}).get("username", "")[:18]
    source = mr.get("source_branch", "")
    target = mr.get("target_branch", "")
    branch_info = source + " -> " + target
    status = mr.get("merge_status", "") or mr.get("state", "")
    reviewers = mr.get("reviewers", [])
    reviewer_names = ",".join([r.get("username", "") for r in reviewers])[:30] if reviewers else ""
    print("{:<6} | {:<45} | {:<18} | {:<35} | {:<12} | {}".format(iid, title, author, branch_info, status, reviewer_names))
print()
print("Total: " + str(len(mrs)) + " open MR(s)")
'
}

cmd_mr_upload() {
  # Uploads evidence artifacts to a GitLab project and prints their markdown
  # links for embedding in an MR/issue note. GitLab has no note-attachment
  # primitive: uploads go through the project uploads endpoint (multipart),
  # which is the only sanctioned way to attach files to a note.
  #
  # Security posture (issue #213 — PAT-scoped verb):
  #   * The credential is used ONLY in the PRIVATE-TOKEN request header and is
  #     never echoed to stdout/stderr; response bodies are never dumped.
  #   * The request MUST target the uploads API of the exact project named on
  #     the command line: the project path is validated as a namespaced path
  #     without "."/".." segments and every "/" is percent-encoded, so the
  #     verb cannot reach a different project, namespace, or API surface.
  #   * The returned markdown is validated to be exactly one image/link
  #     construct whose target is an http(s) or site-relative URL, and the
  #     credential/header material must not appear in it; anything else
  #     fails closed.
  #   * Non-2xx HTTP and transport failures fail closed: no retry, no
  #     fallback, no partial markdown emission.
  # Usage: mr-upload <project-path> <agent> <file>...
  # Per-file size cap: OELITE_MR_UPLOAD_MAX_MB (default 50 MB).
  if (( $# < 3 )) || [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
    echo "[ERROR] Usage: mr-upload <project-path> <agent> <file>... [--help]" >&2
    echo "        Uploads evidence artifacts to the named project via the uploads API" >&2
    echo "        and prints markdown links for embedding in an MR/issue note." >&2
    echo "        Per-file cap: \$OELITE_MR_UPLOAD_MAX_MB (default 50 MB)." >&2
    return 1
  fi

  local project_path="$1" agent="$2"
  shift 2

  validate_agent "$agent" || return 1

  if [[ ! "$project_path" =~ '^[A-Za-z0-9_][A-Za-z0-9_.-]*(/[A-Za-z0-9_][A-Za-z0-9_.-]*)+$' ]]; then
    echo "[ERROR] mr-upload requires a namespaced project path (e.g. oelite/<family>/<repo>)." >&2
    return 1
  fi
  local seg
  for seg in ${(s:/:)project_path}; do
    if [[ "$seg" == "." || "$seg" == ".." ]]; then
      echo "[ERROR] mr-upload refuses path-traversal segments in the project path (fail closed)." >&2
      return 1
    fi
  done

  local encoded_path pat
  encoded_path=$(url_encode_path "$project_path")
  # EXPLICIT ENDPOINT GUARD (issue #213): after encoding, the project path
  # must contain no literal "/" — otherwise the request could address a
  # different path or namespace than the named project.
  if [[ "$encoded_path" == */* ]]; then
    echo "[ERROR] mr-upload endpoint guard tripped: project path was not fully encoded; refusing to send credentials (fail closed)." >&2
    return 1
  fi
  pat=$(get_pat "$agent")
  [[ -n "$pat" ]] || { echo "[ERROR] PAT is empty; refusing to upload (fail closed)." >&2; return 1; }

  local max_mb="${OELITE_MR_UPLOAD_MAX_MB:-50}"
  if [[ ! "$max_mb" =~ '^[1-9][0-9]*$' ]]; then
    echo "[ERROR] OELITE_MR_UPLOAD_MAX_MB must be a positive integer (got '$max_mb')." >&2
    return 1
  fi
  local max_bytes=$(( max_mb * 1024 * 1024 ))

  # Validate EVERY file before any network call: a bad input never results in
  # a partial upload. Reject paths that curl's --form parser would mis-handle
  # (";" separates form parameters, '"' quoting, CR/LF injection) and the
  # stdin convention "-" (curl would read the request from stdin instead of
  # the file).
  local f size_bytes
  for f in "$@"; do
    if [[ -z "$f" || "$f" == *";"* || "$f" == *'"'* || "$f" == *$'\n'* || "$f" == *$'\r'* ]]; then
      echo "[ERROR] Refusing empty or unsafe upload path: '$f' (paths may not contain ';', '\"', CR or LF)." >&2
      return 1
    fi
    if [[ "${f:t}" == "-" ]]; then
      echo "[ERROR] Refusing upload path that curl would read from stdin: '$f'." >&2
      return 1
    fi
    if [[ ! -f "$f" || ! -r "$f" ]]; then
      echo "[ERROR] Not a readable file: $f" >&2
      return 1
    fi
    size_bytes=$(wc -c < "$f" | tr -d '[:space:]')
    if [[ ! "$size_bytes" =~ '^[0-9]+$' ]] || (( size_bytes > max_bytes )); then
      echo "[ERROR] Upload of $f refused: ${size_bytes:-unknown} bytes exceeds the ${max_mb} MB cap (raise OELITE_MR_UPLOAD_MAX_MB to override)." >&2
      return 1
    fi
  done

  local endpoint="$OELITE_GITLAB_API/projects/$encoded_path/uploads"
  # The endpoint guard is the security contract of this verb: the uploads API
  # of the exact named project, or nothing is sent.
  if [[ "$endpoint" != "$OELITE_GITLAB_API/projects/"*"/uploads" ]]; then
    echo "[ERROR] mr-upload endpoint guard tripped: unexpected upload URL shape; refusing to send credentials (fail closed)." >&2
    return 1
  fi

  local file body http_status curl_rc markdown sane_url sane_rc links=""
  for file in "$@"; do
    body=$(mktemp) || return 1
    curl_rc=0
    http_status=$(curl -q -sS -w "%{http_code}" -o "$body" \
      --header "PRIVATE-TOKEN: $pat" \
      --form "file=@$file" \
      "$endpoint") || curl_rc=$?
    if (( curl_rc != 0 )); then
      echo "[ERROR] Upload of $file failed at transport level (curl rc=$curl_rc); no upload confirmed (fail closed)." >&2
      rm -f "$body"
      return 1
    fi
    if [[ "$http_status" != "201" && "$http_status" != "200" ]]; then
      echo "[ERROR] Upload of $file failed (HTTP $http_status); refusing to emit markdown (fail closed)." >&2
      api_error_hint "$http_status" "$project_path"
      rm -f "$body"
      return 1
    fi
    markdown=$(json_get "markdown" "" < "$body")
    rm -f "$body"
    if [[ -z "$markdown" ]]; then
      echo "[ERROR] Upload response had no markdown for $file (fail closed)." >&2
      return 1
    fi
    # Sanitize: exactly one image/link construct whose target is an http(s) or
    # site-relative URL. No token, no header material, no response-body text.
    sane_rc=0
    sane_url=$(printf '%s' "$markdown" | python3 -c '
import re, sys
md = sys.stdin.read().strip()
m = re.fullmatch(r"!?\[[^][]*\]\(([^()<>\s]+)\)", md)
if not m:
    sys.exit(3)
url = m.group(1)
if not (url.startswith("/") or url.startswith("http://") or url.startswith("https://")):
    sys.exit(4)
sys.stdout.write(url)
') || sane_rc=$?
    if (( sane_rc != 0 )); then
      echo "[ERROR] Upload response markdown failed sanitization for $file (code $sane_rc); refusing to emit (fail closed)." >&2
      return 1
    fi
    if [[ "$markdown" == *"$pat"* || "$markdown" == *"PRIVATE-TOKEN"* ]]; then
      echo "[ERROR] Upload response markdown contained credential/header material for $file; refusing to emit (fail closed)." >&2
      return 1
    fi
    links="$links$markdown"$'\n'
    echo "[OK] Uploaded $file → $markdown"
  done

  echo "---MARKDOWN---"
  printf '%s' "$links"
}

cmd_mr_comment() {
  local agent="${3:-}"
  validate_agent "$agent" || return 1
  identity_audit_run "mr-comment" "$agent" "${1:-} !${2:-}" cmd_mr_comment_impl "$@"
}

cmd_mr_comment_impl() {
  local project_path="$1"
  local mr_iid="$2"
  local agent="$3"
  local message="$4"

  validate_agent "$agent" || return 1

  local encoded_path
  encoded_path=$(url_encode_path "$project_path")

  local data
  data=$(python3 -c "import json; print(json.dumps({'body': $(json_encode_value "$message")}))")

  local pat
  pat=$(get_pat "$agent")
  api_post "/projects/$encoded_path/merge_requests/$mr_iid/notes" "$pat" "$data"

  if [[ "$_API_STATUS" == "201" ]]; then
    local note_id
    note_id=$(printf '%s' "$_API_RESPONSE" | json_get "id" "")
    echo "[OK] Comment posted on MR !$mr_iid by $agent (note_id: $note_id)"
    # #235 prevention (warn-only, never blocks). An identity outside the §1.9.5
    # verdict roster cannot supply consent: if this note's body carries verdict
    # vocabulary the merge gate will classify it as an out-of-roster verdict and
    # refuse `verdict_unknown_reviewer` until the note is edited. Warn here, at
    # the cheapest moment to correct, but do NOT block — engineering
    # assessments must remain postable. BOTH inputs are read from the gate
    # itself, so neither can drift from the merge gate: roster membership via
    # `--is-roster` (the Python ROSTER set is the single source of truth; there
    # is NO shell copy of the reviewer names here) and the token grammar via
    # `--scan-body`. The guard is best-effort and non-blocking: a probe failure
    # (python missing, script path wrong, odd identity) degrades to
    # out-of-roster/warn-or-silence, never an error that aborts the post.
    local is_roster_member
    is_roster_member=$(mr_merge_verdict_gate --is-roster "$agent" 2>/dev/null) || is_roster_member=""
    if [[ "$is_roster_member" != "1" ]]; then
      local scan_file scan_tokens scan_tokens_inline
      scan_file=$(mktemp) || scan_file=""
      if [[ -n "$scan_file" ]]; then
        print -r -- "$message" > "$scan_file"
        scan_tokens=$(mr_merge_verdict_gate --scan-body "$scan_file" 2>/dev/null) || scan_tokens=""
        rm -f "$scan_file"
        if [[ -n "$scan_tokens" ]]; then
          scan_tokens_inline=$(printf '%s' "$scan_tokens" | tr '\n' '/' | sed 's:/$::')
          echo "[WARN] Note $note_id was posted by '$agent', who is NOT on the §1.9.5 verdict reviewer roster (membership is resolved from the merge gate itself, not a shell copy of the names). The body carries verdict vocabulary ($scan_tokens_inline), so the merge gate will classify it as an out-of-roster verdict and refuse the merge with verdict_unknown_reviewer (fail closed) until the note is edited. The post was NOT blocked. Remedy (keep the engineering assessment, remove only the verdict statement): oelite-gitlab.sh mr-note-edit <project-path> $mr_iid $agent $note_id '<body without the verdict statement>' — no note deletion, no history rewrite; the roster verdicts then govern." >&2
        fi
      fi
    fi
  else
    echo "[ERROR] Failed to post comment (HTTP $_API_STATUS)" >&2
    api_error_hint "$_API_STATUS" "$project_path"
    echo "$_API_RESPONSE" >&2
    return 1
  fi
}

cmd_mr_note_edit() {
  local agent="${3:-}"
  validate_agent "$agent" || return 1
  identity_audit_run "mr-note-edit" "$agent" "${1:-} !${2:-} note !${4:-}" cmd_mr_note_edit_impl "$@"
}

cmd_mr_note_edit_impl() {
  # Author-only note edit (sanctioned extension): PUT replaces the note body.
  # Intended for governance corrections such as reclassifying a formal
  # verdict statement posted by a non-roster author (see verdict gate #173).
  #
  # AUTHORSHIP IS ENFORCED CLIENT-SIDE. Empirically verified on this GitLab
  # instance (2026-11-26): the notes API does NOT reject a cross-author edit —
  # an agent PAT can overwrite another author's note (no 403). Relying on the
  # server would silently permit forging/erasing another agent's governance
  # note. Therefore this wrapper:
  #   1. binds the acting PAT to the declared agent (read-only GET /user probe),
  #   2. reads the target note and refuses unless its author.username equals the
  #      declared agent's identity,
  # and only then performs the PUT. All checks fail closed.
  local project_path="$1"
  local mr_iid="$2"
  local agent="$3"
  local note_id="$4"
  local message="$5"

  validate_agent "$agent" || return 1
  [[ "$note_id" =~ ^([1-9][0-9]*)$ ]] || { echo "[ERROR] note id must be a positive integer" >&2; return 1; }
  [[ -n "$message" ]] || { echo "[ERROR] replacement body required" >&2; return 1; }

  local encoded_path
  encoded_path=$(url_encode_path "$project_path")

  local pat
  pat=$(get_pat "$agent")
  [[ -n "$pat" ]] || { echo "[ERROR] no PAT available for '$agent' (fail closed)" >&2; return 1; }

  # Identity probe cache required by assert_pat_identity_binding (must be
  # declared associative by the caller; see cmd_mr_merge for the pattern).
  local -A merge_pat_users=()

  # 1. Bind the acting credential to the declared identity before any request.
  assert_pat_identity_binding "$agent" "$pat" || return 1

  # 2. Read the note and verify the declared agent is its author.
  if ! api_get "/projects/$encoded_path/merge_requests/$mr_iid/notes/$note_id" "$pat" \
       || [[ "$_API_STATUS" != "200" ]]; then
    echo "[ERROR] Could not read note $note_id on MR !$mr_iid (HTTP ${_API_STATUS:-unknown}); refusing to edit (fail closed)" >&2
    return 1
  fi
  local note_author expected_author
  note_author=$(printf '%s' "$_API_RESPONSE" | python3 -c \
    'import sys, json
try:
    d = json.load(sys.stdin)
    a = d.get("author") if isinstance(d, dict) else None
    print((a or {}).get("username") or "")
except Exception:
    print("")')
  expected_author="${AGENT_USERNAMES[$agent]:-}"
  if [[ -z "$note_author" ]]; then
    echo "[ERROR] Note $note_id has no readable author; refusing to edit (fail closed)" >&2
    return 1
  fi
  if [[ "$note_author" != "$expected_author" && "$note_author" != "$agent" ]]; then
    echo "[ERROR] Note $note_id is authored by '$note_author', not '$expected_author'; refusing cross-author edit (fail closed)" >&2
    return 1
  fi

  local data
  data=$(python3 -c "import json; print(json.dumps({'body': $(json_encode_value "$message")}))")

  api_put "/projects/$encoded_path/merge_requests/$mr_iid/notes/$note_id" "$pat" "$data"

  if [[ "$_API_STATUS" == "200" ]]; then
    echo "[OK] Note $note_id edited on MR !$mr_iid by $agent (author verified)"
  else
    echo "[ERROR] Failed to edit note (HTTP $_API_STATUS)" >&2
    api_error_hint "$_API_STATUS" "$project_path"
    echo "$_API_RESPONSE" >&2
    return 1
  fi
}

# #162 (BUG-INFRA-APPROVAL-CLEANUP): approval attempts are classified and
# verified before any success claim. Classification vocabulary mirrors the
# #165 gate's fail-closed style:
#   local_missing_pat        — no PAT for the agent; no request is sent
#   endpoint_transport       — curl failed before an HTTP response
#   endpoint_http_401/403/404/… — GitLab rejected the attempt
#   approval_already_recorded — HTTP 401 with a reviewer approval visible;
#                              possible duplicate, no exact-head claim or success
#   endpoint_http_401_approve_anomaly — live token, no recorded approval, and
#                              the approve endpoint still rejects (issue #162)
#   approval_not_recorded    — a 2xx POST, but the approvals readback does not
#                              list the reviewer
#   approval_readback_unavailable / approval_readback_malformed — the
#                              read-only confirmation itself could not be
#                              obtained; success is never assumed
# #177 guarded approval (--expect-sha/--sha) adds, in guarded mode only:
#   identity_probe_unverified / identity_probe_http_<code> /
#   identity_probe_malformed — the pre-POST GET /user identity binding could
#                              not be verified; no approval request is sent
#   identity_mismatch        — the credential authenticates as another user;
#                              approving as a different reviewer is refused
#   approval_sha_conflict    — HTTP 409 from the native sha precondition; the
#                              MR head is not the reviewed SHA; no retry or
#                              unguarded fallback. Legacy invocations without
#                              --expect-sha keep every class above unchanged.
# No PAT values, request headers, or response bodies are ever printed.
mr_approvals_username_recorded() {
  # stdin: approvals JSON; $1: reviewer username; optional $2: require an
  # explicit approved_by list. Prints exactly one verdict:
  # recorded | absent | malformed. Never echoes body content.
  python3 -c '
import json, sys

username = sys.argv[1]
try:
    data = json.load(sys.stdin)
except (ValueError, TypeError):
    print("malformed")
    raise SystemExit
if not isinstance(data, dict):
    print("malformed")
    raise SystemExit
approved_by = data.get("approved_by")
if approved_by is None:
    # An absent list is only treated as "no approvals" without the strict flag;
    # strict callers (the #320 401 classifier) must fail closed instead of
    # inferring absence from an incomplete response.
    if len(sys.argv) > 2 and sys.argv[2] == "require-list":
        print("malformed")
        raise SystemExit
    approved_by = []
if not isinstance(approved_by, list):
    print("malformed")
    raise SystemExit
names = []
for entry in approved_by:
    user = entry.get("user") if isinstance(entry, dict) else None
    name = user.get("username") if isinstance(user, dict) else None
    if not isinstance(name, str) or not name:
        print("malformed")
        raise SystemExit
    names.append(name)
print("recorded" if username in names else "absent")
' "$1" "${2:-}"
}

# #289: head-note evidence probe. Scans the fetched MR-notes pages for at least
# one NON-SYSTEM note authored by $2 whose body text contains the 40-hex SHA $3
# (a review note at this head). Prints "present" or "absent"; non-zero when the
# stored pages are missing or malformed (fail closed — the caller refuses).
mr_approve_head_note_probe() {
  python3 - "$1" "$2" "$3" <<'PY'
import json, os, re, sys
out_dir, approver, sha = sys.argv[1:4]
try:
    pages = [int(p) for p in open(os.path.join(out_dir, "pages.txt")).read().split()]
except Exception:
    sys.exit(1)
if not pages:
    print("absent")
    raise SystemExit
needle = re.compile(re.escape(sha))
for p in pages:
    try:
        with open(os.path.join(out_dir, "page-%d.json" % p)) as fh:
            data = json.load(fh)
    except Exception:
        sys.exit(1)
    if not isinstance(data, list):
        sys.exit(1)
    for note in data:
        if not isinstance(note, dict):
            continue
        if note.get("system"):
            continue
        author = (note.get("author") or {}).get("username")
        body = note.get("body")
        if author == approver and isinstance(body, str) and needle.search(body):
            print("present")
            raise SystemExit
print("absent")
PY
}

# #289: push-identity probe. Scans the fetched MR-commit pages for any commit
# whose author_email OR committer_email equals $2 (case-insensitive), which
# catches the author-field-mismatch implementer approving under a reviewer
# identity. Prints "match" or "absent"; non-zero on missing/malformed pages
# (fail closed — the caller refuses).
mr_approve_committer_probe() {
  python3 - "$1" "$2" <<'PY'
import json, os, sys
out_dir, role_email = sys.argv[1:3]
target = role_email.lower()
try:
    pages = [int(p) for p in open(os.path.join(out_dir, "pages.txt")).read().split()]
except Exception:
    sys.exit(1)
if not pages:
    print("absent")
    raise SystemExit
for p in pages:
    try:
        with open(os.path.join(out_dir, "page-%d.json" % p)) as fh:
            data = json.load(fh)
    except Exception:
        sys.exit(1)
    if not isinstance(data, list):
        sys.exit(1)
    for commit in data:
        if not isinstance(commit, dict):
            continue
        for field in ("author_email", "committer_email"):
            value = commit.get(field)
            if isinstance(value, str) and value.lower() == target:
                print("match")
                raise SystemExit
print("absent")
PY
}

cmd_mr_approve() {
  local agent="${3:-}"
  validate_agent "$agent" || return 1
  identity_audit_run "mr-approve" "$agent" "${1:-} !${2:-}" cmd_mr_approve_impl "$@"
}

cmd_mr_approve_impl() {
  local project_path="$1"
  local mr_iid="$2"
  local agent="$3"

  # #177: optional guarded approval. --expect-sha (alias --sha) sends the
  # full reviewed SHA as GitLab's native `sha` approval precondition on the
  # approve POST: GitLab records the approval only while the MR head equals
  # that SHA and answers 409 otherwise. Flag parsing happens before any
  # credential or request work, so a malformed SHA is refused client-side.
  # Unknown options are refused rather than silently degrading to an
  # unguarded approval. Invocations without --expect-sha keep the exact
  # legacy behavior below.
  local expect_sha=""
  if (( $# > 3 )); then
    local -a approve_rest=("${@:4}")
    local -i k=1
    while (( k <= $#approve_rest )); do
      case "${approve_rest[k]}" in
        --expect-sha|--sha)
          [[ -z "$expect_sha" ]] || { echo "[ERROR] Supply --expect-sha or --sha only once" >&2; return 1; }
          if [[ ! "${approve_rest[k+1]:-}" =~ '^[0-9a-fA-F]{40}$' ]]; then
            echo "[ERROR] ${approve_rest[k]} must be a full 40-character hexadecimal SHA-1" >&2
            return 1
          fi
          expect_sha="${(L)approve_rest[k+1]}"
          (( k += 2 )) ;;
        *) echo "[ERROR] Unknown mr-approve option: ${approve_rest[k]} (guarded approval accepts --expect-sha <full 40-hex SHA>)" >&2; return 1 ;;
      esac
    done
  fi

  validate_agent "$agent" || return 1

  local encoded_path
  encoded_path=$(url_encode_path "$project_path")

  local approver="${AGENT_USERNAMES[$agent]}"
  local pat
  pat=$(get_pat "$agent")

  if [[ -n "$expect_sha" ]]; then
    # #177 guarded mode: bind the acting credential to the declared reviewer
    # before any approval request. The approval must be recorded under the
    # reviewer's own authenticated identity; a credential that authenticates
    # as a different user is refused client-side, and an unverifiable probe
    # never falls through to an approval attempt.
    local probe_rc=0
    api_get "/user" "$pat" || probe_rc=$?
    if (( probe_rc != 0 )); then
      echo "[ERROR] MR !$mr_iid guarded approval refused for $agent: the read-only GET /user identity probe with the same credential failed before an HTTP response (identity_probe_unverified); the acting credential could not be bound to the declared reviewer. No approval request sent (fail closed)." >&2
      return 1
    fi
    if [[ "$_API_STATUS" != "200" ]]; then
      echo "[ERROR] MR !$mr_iid guarded approval refused for $agent: the identity probe returned HTTP ${_API_STATUS:-unknown} (identity_probe_http_${_API_STATUS:-unknown}); the acting credential could not be bound to the declared reviewer. No approval request sent (fail closed)." >&2
      return 1
    fi
    local probe_user
    probe_user=$(printf '%s' "$_API_RESPONSE" | json_get "username" "")
    if [[ -z "$probe_user" ]]; then
      # Value-free shape label so a future mismatch is diagnosable from the
      # CI trace alone (pipeline 20956 job 177947 reported only the class).
      # The label never carries body content.
      local probe_shape="json_without_username"
      if [[ -z "$_API_RESPONSE" ]]; then
        probe_shape="empty_body"
      elif [[ "$_API_RESPONSE" != *"{"* ]]; then
        probe_shape="non_json_body"
      fi
      echo "[ERROR] MR !$mr_iid guarded approval refused for $agent: the identity probe response carried no usable username (identity_probe_malformed, body_shape=$probe_shape); the acting credential could not be bound to the declared reviewer. No approval request sent (fail closed)." >&2
      return 1
    fi
    if [[ "$probe_user" != "$approver" ]]; then
      echo "[ERROR] MR !$mr_iid guarded approval refused for $agent: the acting credential authenticates as '$probe_user', not the declared reviewer '$approver' (identity_mismatch); no agent may approve as another reviewer. No approval request sent (fail closed)." >&2
      return 1
    fi
  fi

  # #254: the MR author may never approve their own MR through the wrapper's
  # own path. GitLab may also block self-approval; refusing here first closes
  # the wrapper's path regardless of platform behaviour. The author is read
  # with the acting PAT, and an unreadable MR refuses (fail closed): an author
  # that could not be verified is never treated as "not the author".
  local author_rc=0 mr_author=""
  api_get "/projects/$encoded_path/merge_requests/$mr_iid" "$pat" || author_rc=$?
  if [[ -n "${_API_LOCAL_REFUSED:-}" ]]; then
    # A missing/empty PAT never reaches GitLab; keep the #162 local class.
    echo "[ERROR] MR !$mr_iid approval refused for $agent: PAT is missing or empty for this agent (local_missing_pat); no request sent. Run 'oelite-gitlab.sh setup' to verify PAT validity." >&2
    return 1
  fi
  if (( author_rc != 0 )); then
    echo "[ERROR] MR !$mr_iid approval refused for $agent: the MR read for the author-identity check failed before an HTTP response (author_unverified); no approval request sent (fail closed)." >&2
    return 1
  fi
  if [[ "$_API_STATUS" != "200" ]]; then
    echo "[ERROR] MR !$mr_iid approval refused for $agent: the MR read for the author-identity check returned HTTP ${_API_STATUS:-unknown} (author_unverified); no approval request sent (fail closed)." >&2
    return 1
  fi
  mr_author="$(printf '%s' "$_API_RESPONSE" | mr_merge_author_username)" || mr_author=""
  if [[ -z "$mr_author" ]]; then
    echo "[ERROR] MR !$mr_iid approval refused for $agent: the MR read carried no usable author identity (author_unverified); no approval request sent (fail closed)." >&2
    return 1
  fi
  if [[ "$mr_author" == "$approver" ]]; then
    echo "[ERROR] MR !$mr_iid approval refused for $agent ($approver): the claimed identity is the MR author, and an author may never approve their own MR (author_identity_refused). No approval request sent." >&2
    return 1
  fi

  # #289: approval requires EVIDENCE of review. Two independent refusals run
  # before any approve request, and both fail closed on unavailable evidence:
  #   1. head-note rule — every approver except the merge authority (emma, whose
  #      approval is the merge-axis record, not a review) must have authored at
  #      least one non-system MR note whose text cites the current head SHA
  #      (a review note at this head; the §1.9 verdict contract already puts a
  #      SHA on every verdict line, so nothing new is required of a reviewer
  #      who reviewed and posted).
  #   2. push-identity rule — an approver whose role email matches any branch
  #      commit's author_email or committer_email is refused, even when the
  #      author NAME field does not match (the !1581 author-field-mismatch
  #      case). Emma is not exempt: she never pushes, and if a commit claims
  #      her role email the refusal is correct.
  local mr_head_sha
  mr_head_sha=$(printf '%s' "$_API_RESPONSE" | json_get "sha" "")
  if [[ -z "$mr_head_sha" ]]; then
    echo "[ERROR] MR !$mr_iid approval refused for $agent: the MR read carried no usable head SHA (head_unverified); no approval request sent (fail closed)." >&2
    return 1
  fi

  if [[ "$agent" != "emma" ]]; then
    local approve_notes_dir approve_pages approve_note_check approve_probe_rc=0
    approve_notes_dir=$(mktemp -d "${TMPDIR:-/tmp}/oelite-approve-notes.XXXXXX") || {
      echo "[ERROR] MR !$mr_iid approval refused for $agent: the head-note evidence workspace could not be created (head_note_evidence_unavailable); no approval request sent (fail closed)." >&2
      return 1
    }
    if ! approve_pages=$(notes_fetch_paginated \
        "/projects/$encoded_path/merge_requests/$mr_iid/notes" "$pat" "$approve_notes_dir" \
        "/projects/$encoded_path/merge_requests/$mr_iid/notes?per_page=$NOTES_PAGE_SIZE&page=1&sort=asc&order_by=created_at" \
        "MR !$mr_iid" "$project_path") || [[ "${approve_pages%% *}" == "" ]]; then
      rm -rf "$approve_notes_dir"
      echo "[ERROR] MR !$mr_iid approval refused for $agent ($approver): the MR notes read for the head-note evidence rule failed (HTTP ${_API_STATUS:-unknown}) (head_note_evidence_unavailable); no approval request sent (fail closed)." >&2
      return 1
    fi
    if [[ "${approve_pages##* }" != "0" ]]; then
      rm -rf "$approve_notes_dir"
      echo "[ERROR] MR !$mr_iid approval refused for $agent ($approver): the MR notes read hit the $NOTES_PAGE_CAP-page safety cap and may be truncated (head_note_evidence_unavailable); no approval request sent (fail closed)." >&2
      return 1
    fi
    approve_note_check=$(mr_approve_head_note_probe "$approve_notes_dir" "$approver" "$mr_head_sha") || approve_probe_rc=$?
    rm -rf "$approve_notes_dir"
    if (( approve_probe_rc != 0 )) || [[ "$approve_note_check" != "present" ]]; then
      echo "[ERROR] MR !$mr_iid approval refused for $agent ($approver): no non-system note authored by $approver cites the current head SHA $mr_head_sha, and approval requires evidence of review at this head (approval_requires_head_note $approver). Post the review findings (or a bare scoped verdict line citing the SHA) as your own note first, then approve." >&2
      return 1
    fi
  fi

  # #313: on a promotion/* MR the commits endpoint returns the ENTIRE promoted
  # develop history (every role's already-merged, already-reviewed work), so
  # approver_is_branch_committer is structurally unsatisfiable there and would
  # block every promotion in every repo. Scope the push-identity rule out for
  # promotion sources only, with an explicit line; every other control is
  # unchanged (author veto above, exact-head note requirement, two-distinct
  # non-author approval floor in the merge gate). The rule's purpose — an
  # implementer may not approve their own change — is preserved where it is
  # meaningful: each included MR enforced it at its own merge on develop.
  local mr_source_branch=""
  mr_source_branch="$(printf '%s' "$_API_RESPONSE" | json_get "source_branch" "")" || mr_source_branch=""
  if [[ "$mr_source_branch" == promotion/* ]]; then
    echo "[INFO] promotion source (${mr_source_branch}) — approver_is_branch_committer scoped out (#313); remaining controls unchanged (author veto, exact-head review note, two-distinct approval floor)" >&2
  else
    local approve_role_email="${agent}@phanes.ltd"
    local approve_commits_dir commit_page commit_page_count committer_check committer_probe_rc=0
    approve_commits_dir=$(mktemp -d "${TMPDIR:-/tmp}/oelite-approve-commits.XXXXXX") || {
      echo "[ERROR] MR !$mr_iid approval refused for $agent: the push-identity workspace could not be created (branch_committer_evidence_unavailable); no approval request sent (fail closed)." >&2
      return 1
    }
    : > "$approve_commits_dir/pages.txt"
    commit_page=1
    while (( commit_page <= COMMITS_PAGE_CAP )); do
      if ! api_get "/projects/$encoded_path/merge_requests/$mr_iid/commits?per_page=$COMMITS_PAGE_SIZE&page=$commit_page" "$pat" \
          || [[ "$_API_STATUS" != "200" ]]; then
        rm -rf "$approve_commits_dir"
        echo "[ERROR] MR !$mr_iid approval refused for $agent ($approver): the MR commits read for the push-identity rule failed (HTTP ${_API_STATUS:-unknown}) (branch_committer_evidence_unavailable); no approval request sent (fail closed)." >&2
        return 1
      fi
      printf '%s' "$_API_RESPONSE" > "$approve_commits_dir/page-$commit_page.json"
      print -r -- "$commit_page" >> "$approve_commits_dir/pages.txt"
      commit_page_count=$(mr_commits_page_count "$_API_RESPONSE")
      if [[ ! "$commit_page_count" =~ ^[0-9]+$ ]]; then
        rm -rf "$approve_commits_dir"
        echo "[ERROR] MR !$mr_iid approval refused for $agent ($approver): the MR commits response is malformed (branch_committer_evidence_unavailable); no approval request sent (fail closed)." >&2
        return 1
      fi
      if (( commit_page_count < COMMITS_PAGE_SIZE )); then
        break
      fi
      if (( commit_page == COMMITS_PAGE_CAP )); then
        rm -rf "$approve_commits_dir"
        echo "[ERROR] MR !$mr_iid approval refused for $agent ($approver): the MR commit list hit the $COMMITS_PAGE_CAP-page safety cap and may be truncated (branch_committer_evidence_unavailable); no approval request sent (fail closed)." >&2
        return 1
      fi
      commit_page=$(( commit_page + 1 ))
    done
    committer_check=$(mr_approve_committer_probe "$approve_commits_dir" "$approve_role_email") || committer_probe_rc=$?
    rm -rf "$approve_commits_dir"
    if (( committer_probe_rc != 0 )); then
      echo "[ERROR] MR !$mr_iid approval refused for $agent ($approver): the commit pages for the push-identity rule could not be evaluated (branch_committer_evidence_unavailable); no approval request sent (fail closed)." >&2
      return 1
    fi
    if [[ "$committer_check" == "match" ]]; then
      echo "[ERROR] MR !$mr_iid approval refused for $agent ($approver): the approving identity's role email ($approve_role_email) matches a commit author or committer on the MR branch (approver_is_branch_committer $approver); an implementer may not approve their own change, regardless of the author NAME field. No approval request sent." >&2
      return 1
    fi
  fi

  local post_rc=0
  if [[ -n "$expect_sha" ]]; then
    # #177: the validated hex SHA needs no JSON escaping. GitLab enforces the
    # sha precondition server-side; a moved head answers 409 (handled below).
    local approve_data
    approve_data=$(printf '{"sha": "%s"}' "$expect_sha")
    api_post "/projects/$encoded_path/merge_requests/$mr_iid/approve" "$pat" "$approve_data" || post_rc=$?
  else
    api_post "/projects/$encoded_path/merge_requests/$mr_iid/approve" "$pat" "" || post_rc=$?
  fi

  if (( post_rc != 0 )); then
    if [[ -n "${_API_LOCAL_REFUSED:-}" ]]; then
      # #162: classify a missing/empty credential locally — no request was
      # sent and no synthetic endpoint 401 is claimed.
      echo "[ERROR] MR !$mr_iid approval refused for $agent: PAT is missing or empty for this agent (local_missing_pat); no request sent. Run 'oelite-gitlab.sh setup' to verify PAT validity." >&2
    else
      echo "[ERROR] MR !$mr_iid approval failed for $agent: transport failure before an HTTP response (endpoint_transport); no approval sent (fail closed)." >&2
    fi
    return 1
  fi

  local status_sent="$_API_STATUS"
  case "$status_sent" in
    200|201|204) ;;
    401)
      # #138 gap 3: distinguish a dead token from a live-token endpoint
      # rejection. A read-only GET /user probe with the SAME PAT classifies
      # the attempt; a probe that fails before an HTTP verdict is classified
      # separately (token_probe_unverified): the token was never rejected, so
      # the token-invalid class would be dishonest (fail closed, no approval
      # claimed).
      local probe_rc=0
      api_get "/user" "$pat" || probe_rc=$?
      if (( probe_rc != 0 )); then
        echo "[ERROR] MR !$mr_iid approval failed (HTTP 401) for $agent: the read-only GET /user probe with the same credential failed before an HTTP response (token_probe_unverified); token validity could not be verified, so the 401 cannot be classified. No approval claimed (fail closed). Retry mr-approve once connectivity is restored." >&2
        return 1
      fi
      if [[ "$_API_STATUS" != "200" ]]; then
        # The token itself is rejected: a genuine authorization failure, kept
        # fail-closed and named as such (no duplicate-approval speculation).
        echo "[ERROR] MR !$mr_iid approval failed (HTTP 401) for $agent: the GitLab endpoint rejected the token — invalid, expired, or missing api scope (endpoint_http_401). Run 'oelite-gitlab.sh setup' to verify PAT validity." >&2
        api_error_hint 401 "$project_path"
        return 1
      fi
      # #320: read back approvals with the same credential. An existing
      # record is consistent with a duplicate, but does not establish why
      # GitLab returned 401 or prove the record belongs to the current head.
      local readback="" readback_rc=0
      api_get "/projects/$encoded_path/merge_requests/$mr_iid/approvals" "$pat" || readback_rc=$?
      if (( readback_rc == 0 )) && [[ "$_API_STATUS" == "200" ]]; then
        readback=$(printf '%s' "$_API_RESPONSE" | mr_approvals_username_recorded "$approver" require-list) || readback=""
      fi
      case "$readback" in
        recorded)
          echo "[ERROR] MR !$mr_iid approval failed (HTTP 401) for $agent ($approver): an approval for this reviewer is already visible on the MR (approval_already_recorded). This is consistent with a duplicate request, but the readback cannot establish the reason for the 401 or bind the recorded approval to the current head. No approval claimed (fail closed)." >&2
          echo "[HINT] If that approval predates the current head, refresh it:" >&2
          echo "       oelite-gitlab.sh mr-unapprove $project_path $mr_iid $agent" >&2
          echo "       oelite-gitlab.sh mr-approve   $project_path $mr_iid $agent" >&2
          return 1 ;;
        absent)
          echo "[ERROR] MR !$mr_iid approval failed (HTTP 401) for $agent (endpoint_http_401_approve_anomaly): the token is live (GET /user and the approvals readback both succeeded with the same credential) but the approve endpoint rejected the attempt and no approval is recorded for $approver — the fresh-approve 401 class diagnosed in issue #162, and not a duplicate approval. Verify the reviewer's project membership and approval eligibility, then retry mr-approve; while the endpoint rejects the attempt, record the exact-head verdict as an mr-comment note instead." >&2
          echo "[HINT] The credential is not rejected by GET /user, so 'run setup' / PAT rotation will not explain this 401." >&2
          return 1 ;;
        *)
          echo "[ERROR] MR !$mr_iid approval failed (HTTP 401) for $agent while the token is live, and the approvals readback returned HTTP ${_API_STATUS:-unknown} or unusable JSON (approval_readback_unavailable) — a duplicate approval cannot be ruled out. No approval claimed (fail closed)." >&2
          return 1 ;;
      esac ;;
    409)
      if [[ -z "$expect_sha" ]]; then
        # Legacy behavior unchanged: a 409 reaches the generic non-2xx path.
        echo "[ERROR] MR !$mr_iid approval failed (HTTP ${status_sent:-unknown}) for $agent (endpoint_http_${status_sent:-unknown}); no approval claimed (fail closed)." >&2
        api_error_hint "$status_sent" "$project_path"
        return 1
      fi
      # #177: GitLab rejected the native sha precondition — the MR head is
      # not the reviewed SHA. Diagnostic head refresh only; never re-POST,
      # never fall back to an unguarded approval, never claim success.
      local observed_head=unavailable
      if api_get "/projects/$encoded_path/merge_requests/$mr_iid" "$pat" && [[ "$_API_STATUS" == "200" ]]; then
        observed_head=$(printf '%s' "$_API_RESPONSE" | json_get "sha" "") || observed_head=unavailable
        [[ -n "$observed_head" ]] || observed_head=unavailable
      fi
      echo "[ERROR] MR !$mr_iid guarded approval refused (HTTP 409, approval_sha_conflict): GitLab rejected the sha precondition — the MR head is not the reviewed SHA $expect_sha (observed head: $observed_head). No approval was recorded by this attempt; no retry, fallback, or unguarded approval attempted (fail closed)." >&2
      return 1 ;;
    403)
      echo "[ERROR] MR !$mr_iid approval failed (HTTP 403) for $agent: the token is valid but the user lacks permission — project membership or approval eligibility (endpoint_http_403)." >&2
      api_error_hint 403 "$project_path"
      return 1 ;;
    404)
      echo "[ERROR] MR !$mr_iid approval failed (HTTP 404) for $agent: the MR or project is not visible with this token (endpoint_http_404). Verify the full project path and the MR IID." >&2
      api_error_hint 404 "$project_path"
      return 1 ;;
    *)
      echo "[ERROR] MR !$mr_iid approval failed (HTTP ${status_sent:-unknown}) for $agent (endpoint_http_${status_sent:-unknown}); no approval claimed (fail closed)." >&2
      api_error_hint "$status_sent" "$project_path"
      return 1 ;;
  esac

  # #162: a 2xx from the approve endpoint is not proof that GitLab recorded
  # the approval. Verify with a read-only approvals readback using the same
  # reviewer PAT, and refuse to claim success unless the reviewer's username
  # is listed.
  local readback_rc=0
  api_get "/projects/$encoded_path/merge_requests/$mr_iid/approvals" "$pat" || readback_rc=$?
  if (( readback_rc != 0 )); then
    echo "[ERROR] MR !$mr_iid approval POST returned HTTP $status_sent but the approvals readback failed before an HTTP response (approval_readback_unavailable); refusing to claim a recorded approval (fail closed)." >&2
    return 1
  fi
  if [[ "$_API_STATUS" != "200" ]]; then
    echo "[ERROR] MR !$mr_iid approval POST returned HTTP $status_sent but the approvals readback returned HTTP $_API_STATUS (approval_readback_unavailable); refusing to claim a recorded approval (fail closed)." >&2
    return 1
  fi

  local verdict
  verdict=$(printf '%s' "$_API_RESPONSE" | mr_approvals_username_recorded "$approver")
  case "$verdict" in
    recorded)
      if [[ -n "$expect_sha" ]]; then
        # #177: GitLab accepted the POST carrying the sha precondition, which
        # it only records while the head equals that SHA; the readback confirms
        # the reviewer. The claim is bound to POST time, not to any later head.
        echo "[OK] MR !$mr_iid approved by $agent ($approver) — guarded approval recorded (sha precondition $expect_sha accepted at POST time) and reviewer verified via readback"
      else
        echo "[OK] MR !$mr_iid approved by $agent ($approver) — recorded approval verified via readback"
      fi ;;
    absent)
      echo "[ERROR] MR !$mr_iid approval POST returned HTTP $status_sent for $agent ($approver) but the approvals readback lists no approval for that reviewer (approval_not_recorded); refusing to claim success (fail closed)." >&2
      return 1 ;;
    *)
      echo "[ERROR] MR !$mr_iid approval POST returned HTTP $status_sent but the approvals readback was malformed or unreadable (approval_readback_malformed); refusing to claim success (fail closed)." >&2
      return 1 ;;
  esac
}

cmd_mr_unapprove() {
  local agent="${3:-}"
  validate_agent "$agent" || return 1
  identity_audit_run "mr-unapprove" "$agent" "${1:-} !${2:-}" cmd_mr_unapprove_impl "$@"
}

cmd_mr_unapprove_impl() {
  local project_path="$1"
  local mr_iid="$2"
  local agent="$3"

  validate_agent "$agent" || return 1

  local encoded_path
  encoded_path=$(url_encode_path "$project_path")

  local pat
  pat=$(get_pat "$agent")
  api_post "/projects/$encoded_path/merge_requests/$mr_iid/unapprove" "$pat" ""

  if [[ "$_API_STATUS" == "200" || "$_API_STATUS" == "201" || "$_API_STATUS" == "204" ]]; then
    echo "[OK] MR !$mr_iid unapproved by $agent (${AGENT_USERNAMES[$agent]})"
  else
    echo "[ERROR] Failed to unapprove MR !$mr_iid (HTTP $_API_STATUS)" >&2
    api_error_hint "$_API_STATUS" "$project_path"
    echo "$_API_RESPONSE" >&2
    return 1
  fi
}

cmd_mr_reviewer() {
  # Add reviewer(s) to an MR. Usage: mr-reviewer <project> <mr-iid> <agent> <reviewer>...
  # Multiple reviewers are accepted; each resolves through the agent registry.
  local project_path="$1"
  local mr_iid="$2"
  local agent="$3"
  shift 3
  local reviewers=("$@")

  [[ ${#reviewers[@]} -eq 0 ]] && { echo "[ERROR] mr-reviewer requires at least one reviewer agent" >&2; return 1; }
  validate_agent "$agent" || return 1
  for r in "${reviewers[@]}"; do validate_agent "$r" || return 1; done

  local encoded_path
  encoded_path=$(url_encode_path "$project_path")

  local ids_csv
  ids_csv=""
  for r in "${reviewers[@]}"; do
    local rid
    rid=$(get_agent_id "$r")
    if [[ -n "$ids_csv" ]]; then ids_csv+=","; fi
    ids_csv+="$rid"
  done

  local data
  data=$(python3 -c "import json; print(json.dumps({'reviewer_ids': [${ids_csv}]}))")

  local pat
  pat=$(get_pat "$agent")
  api_put "/projects/$encoded_path/merge_requests/$mr_iid" "$pat" "$data"

  if [[ "$_API_STATUS" == "200" ]]; then
    local names
    names=""
    for r in "${reviewers[@]}"; do names+="${AGENT_USERNAMES[$r]} "; done
    echo "[OK] Reviewers added to MR !$mr_iid: ${names% }"
  else
    echo "[ERROR] Failed to add reviewers to MR !$mr_iid (HTTP $_API_STATUS)" >&2
    api_error_hint "$_API_STATUS" "$project_path"
    echo "$_API_RESPONSE" >&2
    return 1
  fi
}

# ---- mr-update protected-target guard (fail closed — issue #130) ----------
# The platform core branches (main, master, develop, uat — GIT-WORKFLOW-
# STANDARDS §2.1.1) are immutable protected defaults and are never allowed as an
# MR destination. For any other target, the project's branch rules are read
# completely (following X-Next-Page) before the target is accepted.
#
# The target must additionally pass an authoritative exact-branch existence
# lookup (GET /projects/:id/repository/branches/:branch): only a 200 whose body
# identifies the exact branch is accepted; 404/403/transport error/non-200/
# malformed or ambiguous bodies refuse. Qualified Git refs (refs/heads/*,
# refs/tags/*, refs/remotes/*, refs/notes/*) are rejected explicitly rather than
# normalized, whereas a literal branch named e.g. refs/feature is a valid branch
# and stays byte-for-byte identical through validation, lookup, and payload.
#
# Pagination contract: X-Next-Page is mandatory and unique; X-Total-Pages and
# X-Page are optional but, if present, must be unique and consistent across
# pages. Link, X-Prev-Page, X-Per-Page and X-Total are unsupported and cause
# refusal even when valid. This can disable retargeting on servers emitting them.
#
# A retarget also requires the MR to be a same-project MR: the supplied project
# id, the MR target_project_id, and the MR source_project_id must all agree, so
# the protection and branch-existence lookups provably examine the MR's own
# target project. Fork/cross-project or unverifiable MR scope refuses.
#
# Fail closed (refuse before any update) on: protected exact/wildcard targets,
# inherited protected rules, empty/malformed/conflicting/inconsistent page
# bodies or metadata, cross-project/unverifiable MR scope,
# missing/nonexistent/inaccessible branches, and any missing / incomplete /
# ambiguous / unreadable protection evidence. No protected-target override
# exists unless Emma/Marcus ratify one on issue #130; the original driver
# (Orion !124 → develop) is obsolete, so none is authorized.
mr_update_branch_is_protected() {
  python3 -c '
import fnmatch, json, sys

def emit(verdict):
    sys.stdout.write(verdict + "\n")
    sys.exit(0)

branch = sys.argv[1]
raw = sys.stdin.read()
if not raw.strip():
    emit("unknown")
try:
    entries = json.loads(raw)
except (ValueError, TypeError):
    emit("unknown")
if not isinstance(entries, list):
    emit("unknown")
for entry in entries:
    if not isinstance(entry, dict):
        emit("unknown")
    pattern = entry.get("name")
    if not isinstance(pattern, str) or not pattern:
        emit("unknown")
    # Inherited rules (entry["inherited"] == true) are evaluated exactly like
    # project rules: a match refuses the retarget.
    if any(marker in pattern for marker in ("{", "}", "\\")):
        emit("unknown")
    if pattern == branch or fnmatch.fnmatchcase(branch, pattern):
        emit("protected")
emit("clear")
' "$1"
}

mr_update_protected_branches_json() {
  local project_path="$1"
  local agent="$2"
  local pat encoded_path page next_page response merged
  local expected_total expected_per_page expected_items
  local total per_page_value items_value current_page prev_header link_value
  local link_present link_next link_prev link_last header
  local max_pages=100
  expected_total=""
  expected_per_page=""
  expected_items=""

  pat=$(get_pat "$agent")
  encoded_path=$(url_encode_path "$project_path")
  page=1
  merged='[]'

  while (( page <= max_pages )); do
    api_get "/projects/$encoded_path/protected_branches?per_page=100&page=$page" "$pat"
    if [[ "$_API_STATUS" != "200" ]]; then
      echo "[ERROR] mr-update: protected-branch lookup failed on page $page (HTTP $_API_STATUS); refusing (failing closed)." >&2
      return 1
    fi
    response="$_API_RESPONSE"
    merged=$(printf '%s\n%s' "$merged" "$response" | python3 -c '
import json, sys
raw_merged = sys.stdin.readline()
raw_page = sys.stdin.read()
if not raw_page.strip():
    sys.exit(2)
try:
    first = json.loads(raw_merged or "[]")
    second = json.loads(raw_page)
except (ValueError, TypeError):
    sys.exit(2)
if not isinstance(first, list) or not isinstance(second, list):
    sys.exit(2)
print(json.dumps(first + second))
') || {
      echo "[ERROR] mr-update: protected-branch page was empty or malformed; refusing (failing closed)." >&2
      return 1
    }
    # GitLab offset pagination: X-Next-Page is authoritative and mandatory
    # (exactly one header line). Optional metadata is accepted only when it is
    # unique, parseable, stable, and consistent with the page walk. Link is
    # parsed on every page; malformed or contradictory relations fail closed.
    if ! printf '%s\n' "$_API_HEADERS" | grep -qi '^x-next-page:'; then
      echo "[ERROR] mr-update: protected-branch pagination metadata unavailable; refusing (failing closed)." >&2
      return 1
    fi
    if [[ "$(api_header_count x-next-page)" != "1" ]]; then
      echo "[ERROR] mr-update: pagination metadata was conflicting; refusing (failing closed)." >&2
      return 1
    fi
    for header in x-total-pages x-page x-prev-page x-per-page x-total link; do
      if [[ "$(api_header_count "$header")" -gt 1 ]]; then
        echo "[ERROR] mr-update: pagination metadata was inconsistent (duplicate $header); refusing (failing closed)." >&2
        return 1
      fi
    done

    if [[ "$(api_header_count x-total-pages)" == "1" ]]; then
      total=$(api_header x-total-pages)
      if [[ "$total" != <-> || "$total" -lt "1" ]]; then
        echo "[ERROR] mr-update: pagination metadata was inconsistent; refusing (failing closed)." >&2
        return 1
      fi
      if [[ -n "$expected_total" && "$total" != "$expected_total" ]]; then
        echo "[ERROR] mr-update: pagination metadata was inconsistent; refusing (failing closed)." >&2
        return 1
      fi
      expected_total="$total"
    elif [[ -n "$expected_total" ]]; then
      echo "[ERROR] mr-update: pagination metadata was inconsistent; refusing (failing closed)." >&2
      return 1
    fi

    if [[ "$(api_header_count x-per-page)" == "1" ]]; then
      per_page_value=$(api_header x-per-page)
      if [[ "$per_page_value" != <-> || "$per_page_value" -lt "1" ]]; then
        echo "[ERROR] mr-update: pagination X-Per-Page is inconsistent; refusing (failing closed)." >&2
        return 1
      fi
      if [[ -n "$expected_per_page" && "$per_page_value" != "$expected_per_page" ]]; then
        echo "[ERROR] mr-update: pagination X-Per-Page is inconsistent; refusing (failing closed)." >&2
        return 1
      fi
      expected_per_page="$per_page_value"
    elif [[ -n "$expected_per_page" ]]; then
      echo "[ERROR] mr-update: pagination X-Per-Page is inconsistent; refusing (failing closed)." >&2
      return 1
    fi

    if [[ "$(api_header_count x-total)" == "1" ]]; then
      items_value=$(api_header x-total)
      if [[ "$items_value" != <-> ]]; then
        echo "[ERROR] mr-update: pagination X-Total is inconsistent; refusing (failing closed)." >&2
        return 1
      fi
      if [[ -n "$expected_items" && "$items_value" != "$expected_items" ]]; then
        echo "[ERROR] mr-update: pagination X-Total is inconsistent; refusing (failing closed)." >&2
        return 1
      fi
      expected_items="$items_value"
    elif [[ -n "$expected_items" ]]; then
      echo "[ERROR] mr-update: pagination X-Total is inconsistent; refusing (failing closed)." >&2
      return 1
    fi

    if [[ "$(api_header_count x-page)" == "1" ]]; then
      current_page=$(api_header x-page)
      if [[ "$current_page" != <-> || "$current_page" -ne "$page" ]]; then
        echo "[ERROR] mr-update: pagination X-Page is inconsistent; refusing (failing closed)." >&2
        return 1
      fi
    fi

    prev_header=""
    if [[ "$(api_header_count x-prev-page)" == "1" ]]; then
      prev_header=$(api_header x-prev-page)
      if [[ -n "$prev_header" ]]; then
        if [[ "$prev_header" != <-> || "$prev_header" -ne $(( page - 1 )) ]]; then
          echo "[ERROR] mr-update: pagination X-Prev-Page is inconsistent; refusing (failing closed)." >&2
          return 1
        fi
      elif (( page != 1 )); then
        echo "[ERROR] mr-update: pagination X-Prev-Page is inconsistent; refusing (failing closed)." >&2
        return 1
      fi
    fi

    # Link is parsed on every page. A malformed or ambiguous header, or one that
    # contradicts X-Total-Pages/X-Prev-Page, is never trusted as completeness
    # evidence.
    link_present=0
    link_next=""
    link_prev=""
    link_last=""
    if [[ "$(api_header_count link)" == "1" ]]; then
      link_present=1
      link_value=$(api_header link)
      link_next=$(printf '%s' "$link_value" | mr_update_link_rel next)
      link_prev=$(printf '%s' "$link_value" | mr_update_link_rel prev)
      link_last=$(printf '%s' "$link_value" | mr_update_link_rel last)
      if [[ "$link_next" == "UNPARSE" || "$link_prev" == "UNPARSE" || "$link_last" == "UNPARSE" ]]; then
        echo "[ERROR] mr-update: pagination Link header was malformed; refusing (failing closed)." >&2
        return 1
      fi
      if [[ "$link_next" == "ERR" || "$link_prev" == "ERR" || "$link_last" == "ERR" ]]; then
        echo "[ERROR] mr-update: pagination Link header was ambiguous; refusing (failing closed)." >&2
        return 1
      fi
      if [[ -n "$link_last" && -n "$expected_total" && "$link_last" != "$expected_total" ]]; then
        echo "[ERROR] mr-update: pagination Link and X-Total-Pages conflict; refusing (failing closed)." >&2
        return 1
      fi
      if [[ -n "$link_prev" && -n "$prev_header" && "$link_prev" != "$prev_header" ]]; then
        echo "[ERROR] mr-update: pagination Link and X-Prev-Page conflict; refusing (failing closed)." >&2
        return 1
      fi
    fi

    next_page=$(api_header x-next-page)
    if (( link_present )); then
      if [[ -n "$next_page" && "$link_next" != "$next_page" ]]; then
        echo "[ERROR] mr-update: pagination Link and X-Next-Page conflict; refusing (failing closed)." >&2
        return 1
      fi
      if [[ -z "$next_page" && -n "$link_next" ]]; then
        echo "[ERROR] mr-update: pagination Link and X-Next-Page conflict; refusing (failing closed)." >&2
        return 1
      fi
    fi

    if [[ -z "$next_page" ]]; then
      # A terminal (empty) X-Next-Page is only authoritative when the reconciled
      # total equals the current page, e.g. it rejects X-Total-Pages: 2 on page 1.
      if [[ -n "$expected_total" && "$expected_total" != "$page" ]]; then
        echo "[ERROR] mr-update: pagination metadata was inconsistent; refusing (failing closed)." >&2
        return 1
      fi
      printf '%s' "$merged"
      return 0
    fi
    if [[ "$next_page" != <-> || "$next_page" -ne $(( page + 1 )) ]]; then
      echo "[ERROR] mr-update: pagination metadata was ambiguous; refusing (failing closed)." >&2
      return 1
    fi
    if [[ -n "$expected_total" && "$next_page" -gt "$expected_total" ]]; then
      echo "[ERROR] mr-update: pagination metadata was inconsistent; refusing (failing closed)." >&2
      return 1
    fi
    page="$next_page"
  done

  echo "[ERROR] mr-update: protected-branch lookup exceeded pagination bound; refusing (failing closed)." >&2
  return 1
}

# Authoritative exact-branch existence lookup. Returns 0 only when GitLab
# answers 200 with a body whose "name" equals the requested branch.
mr_update_branch_exists() {
  local project_path="$1"
  local agent="$2"
  local branch="$3"
  local pat encoded_path encoded_branch

  pat=$(get_pat "$agent")
  encoded_path=$(url_encode_path "$project_path")
  encoded_branch=$(python3 -c 'import sys, urllib.parse; print(urllib.parse.quote(sys.argv[1], safe=""))' "$branch") || return 1
  if ! api_get "/projects/$encoded_path/repository/branches/$encoded_branch" "$pat"; then
    echo "[ERROR] mr-update: branch lookup failed; refusing (failing closed)." >&2
    return 1
  fi

  if [[ "$_API_STATUS" != "200" ]]; then
    echo "[ERROR] mr-update: target branch '$branch' does not resolve to an existing branch (HTTP ${_API_STATUS:-none}); refusing (failing closed)." >&2
    return 1
  fi

  if ! printf '%s' "$_API_RESPONSE" | python3 -c '
import json, sys

expected = sys.argv[1]
try:
    data = json.loads(sys.stdin.read() or "null")
except (ValueError, TypeError):
    sys.exit(2)
if not isinstance(data, dict):
    sys.exit(2)
name = data.get("name")
if not isinstance(name, str) or name != expected:
    sys.exit(2)
sys.exit(0)
' "$branch"; then
    echo "[ERROR] mr-update: existence response for '$branch' was malformed or did not identify the exact branch; refusing (failing closed)." >&2
    return 1
  fi
  return 0
}

# Verify that both MR projects match the project used for protection checks.
# Fork/cross-project MRs are unsupported and fail closed.
mr_update_guard_project_scope() {
  local project_path="$1" mr_iid="$2" agent="$3"
  local pat encoded_path project_response
  pat=$(get_pat "$agent")
  encoded_path=$(url_encode_path "$project_path")
  api_get "/projects/$encoded_path" "$pat"
  [[ "$_API_STATUS" == 200 ]] || { echo '[ERROR] mr-update: project lookup failed; refusing.' >&2; return 1; }
  project_response="$_API_RESPONSE"
  api_get "/projects/$encoded_path/merge_requests/$mr_iid" "$pat"
  [[ "$_API_STATUS" == 200 ]] || { echo '[ERROR] mr-update: MR lookup failed; refusing.' >&2; return 1; }
  if ! printf '%s' "$_API_RESPONSE" | python3 -c '
import json, sys
try:
    project = json.loads(sys.argv[1])
    mr = json.loads(sys.stdin.read())
    ident = project["id"]
    if type(ident) is not int or ident <= 0:
        raise ValueError()
    if type(mr["target_project_id"]) is not int or type(mr["source_project_id"]) is not int:
        raise ValueError()
    if mr["target_project_id"] != ident or mr["source_project_id"] != ident:
        raise ValueError()
except (ValueError, TypeError, KeyError):
    sys.exit(1)
' "$project_response"; then
    echo '[ERROR] mr-update: MR target project is unverifiable or cross-project; refusing.' >&2
    return 1
  fi
}

mr_update_guard_target() {
  local project_path="$1"
  local agent="$2"
  local target_branch="$3"
  local name core protected_json

  [[ -z "$target_branch" ]] && return 0

  # Qualified Git refs are rejected explicitly rather than silently normalized.
  # A literal branch such as refs/feature is valid and remains byte-for-byte
  # identical through validation, lookup, and the target_branch payload.
  case "$target_branch" in
    refs/heads/*|refs/tags/*|refs/remotes/*|refs/notes/*)
      echo "[ERROR] mr-update: refusing qualified ref '$target_branch'; pass a branch name, not a refs/heads, refs/tags, refs/remotes, or refs/notes ref." >&2
      return 1
      ;;
  esac

  name="$target_branch"
  if [[ -z "$name" || "$name" != "${name//[[:space:]]/}" || \
        "$name" == -* || "$name" == *".."* || "$name" == *"@{"* || \
        "$name" == *"//"* || "$name" == "." || "$name" == ".." || \
        "$name" == .* || "$name" == /* || "$name" == */ || "$name" == *. || \
        "$name" == *.lock || "$name" == *'~'* || "$name" == *'^'* || \
        "$name" == *':'* || "$name" == *'?'* || "$name" == *'*'* || \
        "$name" == *'['* || "$name" == *'\'* ]]; then
    echo "[ERROR] mr-update: refusing target branch '$target_branch' — not a valid branch name (failing closed)." >&2
    return 1
  fi

  for core in main master develop uat; do
    if [[ "$name" == "$core" ]]; then
      echo "[ERROR] mr-update: refusing protected target branch '$name'; no override is authorized." >&2
      return 1
    fi
  done

  protected_json=$(mr_update_protected_branches_json "$project_path" "$agent") || return 1

  # Only an explicit "clear" verdict from the matcher may allow the update; any
  # other output (protected/unknown/empty) — including an unexpected interpreter
  # failure — refuses. Exit codes are not used for the allow decision.
  local branch_verdict
  branch_verdict=$(printf '%s' "$protected_json" | mr_update_branch_is_protected "$name") || branch_verdict="unknown"
  case "$branch_verdict" in
    protected)
      echo "[ERROR] mr-update: refusing protected target branch '$name'; no override is authorized." >&2
      return 1
      ;;
    clear)
      ;;
    *)
      echo "[ERROR] mr-update: protection status for '$name' is unverifiable; refusing (failing closed)." >&2
      return 1
      ;;
  esac

  mr_update_branch_exists "$project_path" "$agent" "$name" || return 1
  return 0
}

cmd_mr_update() {
  local project_path="$1"
  local mr_iid="$2"
  local agent="$3"
  local title="$4"
  local description="${5:-}"
  local target_branch="${6:-}"

  validate_agent "$agent" || return 1
  if (( $# > 6 )); then
    echo "[ERROR] mr-update: unexpected arguments; no target override is supported." >&2
    return 1
  fi

  if [[ -n "$target_branch" ]]; then
    mr_update_guard_project_scope "$project_path" "$mr_iid" "$agent" || return 1
  fi
  mr_update_guard_target "$project_path" "$agent" "$target_branch" || return 1

  local encoded_path
  encoded_path=$(url_encode_path "$project_path")

  local data
  # Use stdin to pass title/description into Python — avoids shell-variable interpolation
  # in Python source, which would break on single-quotes in titles (e.g. "don't break").
  data=$(printf '%s\n%s' "$title" "$description" | python3 -c "
import json, sys
lines = sys.stdin.read().split('\n', 1)
t = lines[0]
desc = lines[1] if len(lines) > 1 else ''
payload = {}
if t:
    payload['title'] = t
if desc:
    payload['description'] = desc
if sys.argv[1]:
    payload['target_branch'] = sys.argv[1]
print(json.dumps(payload))
" "$target_branch")

  local pat
  pat=$(get_pat "$agent")
  api_put "/projects/$encoded_path/merge_requests/$mr_iid" "$pat" "$data"

  if [[ "$_API_STATUS" == "200" ]]; then
    echo "[OK] MR !$mr_iid updated by $agent"
    if [[ -n "$target_branch" ]]; then
      echo "  Target branch: $target_branch"
    fi
  else
    echo "[ERROR] Failed to update MR !$mr_iid (HTTP $_API_STATUS)" >&2
    api_error_hint "$_API_STATUS" "$project_path"
    echo "$_API_RESPONSE" >&2
    return 1
  fi
}

# ---------------------------------------------------------------------------
# #197: sanctioned Draft-flag clear.
#
# `mr-update` only sets title/description/target_branch; it never touches the
# GitLab draft flag, so a fully dispositioned MR could neither be un-drafted
# through the wrapper nor merged (apex !648). This operation clears ONLY the
# draft flag: no commit, no new head, no pipeline re-run, so exact-head
# dispositions and approvals stay valid.
#
# #197 REOPENED (evidence note 132294): draft status on this GitLab instance
# is TITLE-PREFIX driven, and the MR update endpoint rejects a bare `draft`
# field with HTTP 400 ("... at least one parameter must be provided"). The
# clear therefore strips a recognized "Draft:" title prefix and PUTs ONLY the
# `title` (an accepted parameter) — never a bare draft flag. The remainder of
# the title is preserved byte-exact. An MR whose draft flag is already clear
# (or whose title carries no prefix) is an idempotent success with a readback
# and NO write; draft=true with no recognized prefix refuses fail-closed
# rather than reporting a false success. --normalize-title retains the broader
# prefix set (Draft:/[Draft]/(Draft)/WIP:/[WIP]) and also PUTs only the title.
#
# Authorization: the caller must be the MR author or an authorized role (emma).
# The MR state must be open; merged/closed MRs refuse naming the state. An
# optional --expect-sha guard refuses when the current head differs, failing
# closed. If the head moves between the read and the PUT, the draft state is
# restored by re-prefixing the title (the same title-driven mechanism) and the
# wrapper refuses — the new head is never presented as reviewed.
# ---------------------------------------------------------------------------
cmd_mr_undraft() {
  if [[ $# -lt 2 ]]; then
    echo "[ERROR] usage: mr-undraft <project-path> <mr-iid> [agent] [--expect-sha <full 40-hex SHA>] [--normalize-title]" >&2
    return 1
  fi
  local project_path="$1" mr_iid="$2"
  shift 2
  local agent="" expected_sha="" normalize_title=0
  if [[ $# -gt 0 && "$1" != -* ]]; then
    agent="$1"
    shift
  fi
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --expect-sha|--sha)
        [[ -z "$expected_sha" ]] || { echo "[ERROR] Supply --expect-sha or --sha only once" >&2; return 1; }
        if [[ ! "${2:-}" =~ '^[0-9a-fA-F]{40}$' ]]; then
          echo "[ERROR] $1 must be a full 40-character hexadecimal SHA-1" >&2
          return 1
        fi
        expected_sha="${2:l}"
        shift 2 ;;
      --normalize-title)
        normalize_title=1
        shift ;;
      *) echo "[ERROR] Unknown option: $1" >&2; return 1 ;;
    esac
  done
  [[ -n "$agent" ]] || agent=emma
  validate_agent "$agent" || return 1
  if [[ ! "$mr_iid" =~ '^[1-9][0-9]*$' ]]; then
    echo "[ERROR] MR IID must be a positive integer" >&2
    return 1
  fi

  local encoded_path pat
  encoded_path=$(url_encode_path "$project_path") || return 1
  pat=$(get_pat "$agent") || return 1

  if ! api_get "/projects/$encoded_path/merge_requests/$mr_iid" "$pat" || [[ "$_API_STATUS" != 200 ]]; then
    echo "[ERROR] MR !$mr_iid could not be fetched (HTTP ${_API_STATUS:-unknown}); the draft state is unverifiable, refusing (fail closed). No change sent." >&2
    return 1
  fi
  local mr_json="$_API_RESPONSE" state author_username draft title head_sha
  state=$(printf '%s' "$mr_json" | json_scalar state '')
  author_username=$(printf '%s' "$mr_json" | mr_merge_author_username) || author_username=""
  draft=$(printf '%s' "$mr_json" | python3 -c '
import json, sys
try:
    mr = json.load(sys.stdin)
except ValueError:
    sys.exit(0)
if not isinstance(mr, dict):
    sys.exit(0)
value = mr.get("draft")
if value is None:
    value = mr.get("work_in_progress")
print("true" if value is True else "false" if value is False else "unknown")
') || draft="unknown"
  title=$(printf '%s' "$mr_json" | python3 -c '
import json, sys
try:
    mr = json.load(sys.stdin)
except ValueError:
    sys.exit(0)
if isinstance(mr, dict) and isinstance(mr.get("title"), str):
    sys.stdout.write(mr["title"])
') || title=""
  if ! head_sha=$(printf '%s' "$mr_json" | mr_merge_response_sha); then
    echo "[ERROR] MR !$mr_iid head SHA could not be verified; draft-state readback is untrustworthy (fail closed). No change sent." >&2
    return 1
  fi

  case "$state" in
    opened) : ;;
    merged|closed)
      echo "[ERROR] MR !$mr_iid is $state; the draft flag cannot be cleared. No change sent." >&2
      return 1 ;;
    *)
      echo "[ERROR] MR !$mr_iid state is unverifiable ('${state:-unknown}'); refusing (fail closed). No change sent." >&2
      return 1 ;;
  esac

  if [[ -z "$author_username" ]]; then
    echo "[ERROR] MR !$mr_iid author identity is unavailable; authorization cannot be verified (fail closed). No change sent." >&2
    return 1
  fi
  # The agent is a role name (ethan); the MR author is a GitLab username
  # (ethan.phanes / ethan@phanes.ltd). Normalize the author to the role name
  # before comparing, mirroring the classifier's normalize_username.
  local author_role="${author_username%%@*}"
  author_role="${author_role%.phanes}"
  if [[ "$agent" != emma && "${author_role:l}" != "$agent" ]]; then
    echo "[ERROR] mr-undraft refuses: caller $agent is neither the MR author ($author_username) nor an authorized role (emma). No change sent." >&2
    return 1
  fi

  if [[ -n "$expected_sha" && "$head_sha" != "$expected_sha" ]]; then
    echo "[ERROR] MR !$mr_iid head SHA mismatch: expected $expected_sha; observed $head_sha. No change sent (fail closed; no retry, no fallback)." >&2
    return 1
  fi

  if [[ "$draft" == "false" ]]; then
    echo "[OK] MR !$mr_iid is already un-drafted (no state change; idempotent no-op) by $agent"
    echo "  Draft:      false"
    echo "  Source SHA: $head_sha"
    echo "  Title:      $title"
    return 0
  fi
  if [[ "$draft" != "true" ]]; then
    echo "[ERROR] MR !$mr_iid draft state is unreadable ($draft); refusing (fail closed). No change sent." >&2
    return 1
  fi

  local data new_title="" title_prefixed=0
  # #197 (reopened; evidence note 132294): draft status on this GitLab is
  # TITLE-PREFIX driven, and the MR update endpoint rejects a bare `draft`
  # field with HTTP 400 ("... at least one parameter must be provided"). The
  # clear therefore rewrites the title (an accepted parameter) and PUTs ONLY
  # the title — never a bare draft flag.
  if [[ "$normalize_title" == 1 ]]; then
    # --normalize-title retains its broader prefix set (Draft:/[Draft]/(Draft)/
    # WIP:/[WIP]) for compatibility; this PUT also only carries `title`.
    new_title=$(printf '%s' "$title" | python3 -c '
import re, sys
title = sys.stdin.read()
stripped = re.sub(r"^[ \t]*(?:draft[ \t]*[:\-][ \t]*|\[draft\][ \t]*|\(draft\)[ \t]*|wip[ \t]*:[ \t]*|\[wip\][ \t]*)", "", title, flags=re.I)
sys.stdout.write(stripped if stripped.strip() else title)
') || new_title="$title"
  else
    # Default: strip exactly a "Draft:" prefix (case-insensitive, optional
    # surrounding whitespace), preserving the rest of the title byte-exact.
    title_prefixed=$(printf '%s' "$title" | python3 -c '
import re, sys
sys.stdout.write("1" if re.match(r"[ \t]*[Dd][Rr][Aa][Ff][Tt][ \t]*:[ \t]*", sys.stdin.read()) else "0")
')
    if [[ "$title_prefixed" == 1 ]]; then
      new_title=$(printf '%s' "$title" | python3 -c '
import re, sys
title = sys.stdin.read()
m = re.match(r"[ \t]*[Dd][Rr][Aa][Ff][Tt][ \t]*:[ \t]*", title)
sys.stdout.write(title[m.end():])
')
    fi
  fi
  if [[ "$normalize_title" != 1 && "$title_prefixed" != 1 ]]; then
    echo "[ERROR] MR !$mr_iid reports draft=true but the title carries no recognized 'Draft:' prefix; cannot clear the draft via title rewrite (fail closed). Pass --normalize-title to strip other recognized prefixes (Draft:/[Draft]/(Draft)/WIP:/[WIP]). No change sent." >&2
    return 1
  fi
  if [[ -z "$new_title" ]]; then
    new_title="$title"
  fi
  data=$(python3 -c 'import json, sys; print(json.dumps({"title": sys.argv[1]}))' "$new_title") || data=""

  api_put "/projects/$encoded_path/merge_requests/$mr_iid" "$pat" "$data"
  if [[ "$_API_STATUS" != 200 && "$_API_STATUS" != 201 ]]; then
    echo "[ERROR] Failed to clear the draft flag on MR !$mr_iid (HTTP $_API_STATUS)" >&2
    api_error_hint "$_API_STATUS" "$project_path"
    echo "$_API_RESPONSE" >&2
    return 1
  fi

  local rb_draft rb_sha rb_title
  rb_draft=$(printf '%s' "$_API_RESPONSE" | python3 -c '
import json, sys
try:
    mr = json.load(sys.stdin)
except ValueError:
    sys.exit(1)
if not isinstance(mr, dict):
    sys.exit(1)
value = mr.get("draft")
if value is None:
    value = mr.get("work_in_progress")
if value is not False:
    sys.exit(1)
print("false")
') || rb_draft="unknown"
  rb_sha=$(printf '%s' "$_API_RESPONSE" | mr_merge_response_sha) || rb_sha=""
  rb_title=$(printf '%s' "$_API_RESPONSE" | python3 -c '
import json, sys
try:
    mr = json.load(sys.stdin)
except ValueError:
    sys.exit(0)
if isinstance(mr, dict) and isinstance(mr.get("title"), str):
    sys.stdout.write(mr["title"])
') || rb_title=""
  if [[ "$rb_draft" == false && -n "$rb_sha" && "$rb_sha" != "$head_sha" ]]; then
    # #197 hardening (Maya !245 note 130376): a push landed between the read and
    # the PUT, so the draft flag was cleared on a NEW, unreviewed head. The PUT
    # carries no head precondition (GitLab only offers one on /merge), so the
    # wrapper restores the flag to undo the write. No merge can follow at the
    # wrong head (the merge gate binds --expect-sha), but the draft state must
    # not silently claim "reviewed".
    #
    # Restore uses the same title-driven mechanism: re-prefix the (now stripped)
    # title with "Draft: ". A bare `draft` field is rejected by this instance.
    local restore_draft="" restore_title="Draft: ${rb_title:-$new_title}" restore_data
    restore_data=$(python3 -c 'import json, sys; print(json.dumps({"title": sys.argv[1]}))' "$restore_title") || restore_data=""
    api_put "/projects/$encoded_path/merge_requests/$mr_iid" "$pat" "$restore_data"
    if [[ "$_API_STATUS" == 200 || "$_API_STATUS" == 201 ]]; then
      restore_draft=$(printf '%s' "$_API_RESPONSE" | python3 -c '
import json, sys
try:
    mr = json.load(sys.stdin)
except ValueError:
    sys.exit(0)
value = mr.get("draft") if isinstance(mr, dict) else None
if value is None and isinstance(mr, dict):
    value = mr.get("work_in_progress")
print("true" if value is True else "unknown")
') || restore_draft="unknown"
    fi
    if [[ "$restore_draft" != true ]]; then
      echo "[ERROR] MR !$mr_iid head moved during the draft clear (observed $rb_sha, expected $head_sha) AND the draft-flag restore failed (HTTP ${_API_STATUS:-unknown}, draft=${restore_draft:-unknown}); manual verification required before any merge." >&2
      return 1
    fi
    echo "[ERROR] MR !$mr_iid head moved during the draft clear (observed $rb_sha, expected $head_sha); the draft flag was RESTORED (draft=true) so the new head is not presented as reviewed. Re-review the new head before undrafting. No merge can follow at the wrong head (the merge gate binds --expect-sha)." >&2
    return 1
  fi
  if [[ "$rb_draft" != false || -z "$rb_sha" || "$rb_sha" != "$head_sha" ]]; then
    echo "[ERROR] MR !$mr_iid draft clear was not confirmed (draft=$rb_draft, head=$rb_sha, expected head=$head_sha); the head must be unchanged. Check mr-status; no retry attempted." >&2
    return 1
  fi
  if [[ -n "$new_title" && "$rb_title" != "$new_title" ]]; then
    echo "[ERROR] MR !$mr_iid draft clear was not confirmed by title readback (sent '$new_title', observed '$rb_title'); the title-driven clear did not apply. Check mr-status; no retry attempted." >&2
    return 1
  fi
  echo "[OK] MR !$mr_iid draft flag cleared by $agent"
  echo "  Draft:      false"
  echo "  Source SHA: $rb_sha"
  echo "  Title:      ${rb_title:-$title}"
  return 0
}

# Resolve open-MR pipeline evidence: the list endpoint on this instance does NOT
# serialize head_pipeline, so eligibility verdicts come from per-MR GETs. Prints
# newline-delimited single-MR JSON (JSONL) to stdout; returns 1 on any fetch failure.
fetch_mr_details() {
  local project_path="$1"
  local encoded_path pat iids iid

  encoded_path=$(url_encode_path "$project_path")
  pat=$(get_pat "emma")
  api_get "/projects/$encoded_path/merge_requests?state=opened&per_page=100" "$pat"
  if [[ "$_API_STATUS" != "200" ]]; then
    echo "[ERROR] Failed to fetch MR list (HTTP $_API_STATUS)" >&2
    api_error_hint "$_API_STATUS" "$project_path"
    return 1
  fi
  iids=$(printf '%s' "$_API_RESPONSE" | python3 -c '
import json, sys
try:
    rows = json.loads(sys.stdin.read() or "[]")
except (ValueError, TypeError):
    sys.exit(1)
if not isinstance(rows, list):
    sys.exit(1)
for m in rows:
    if isinstance(m, dict):
        print(m.get("iid", ""))
') || { echo "[ERROR] Unparseable MR list response — failing closed." >&2; return 1; }

  for iid in ${(f)iids}; do
    [[ -z "$iid" ]] && continue
    api_get "/projects/$encoded_path/merge_requests/$iid" "$pat"
    if [[ "$_API_STATUS" != "200" ]]; then
      echo "[ERROR] Failed to fetch MR !$iid details (HTTP $_API_STATUS) — pipeline evidence unresolvable, failing closed." >&2
      return 1
    fi
    printf '%s\n' "$_API_RESPONSE"
  done
}

cmd_mr_check_eligible() {
  local project_path="${1:-}"

  [[ -z "$project_path" ]] && { echo "[ERROR] Project path required" >&2; return 1; }

  if [[ "${2:-}" == "--raw" ]]; then
    local encoded_path
    encoded_path=$(url_encode_path "$project_path")
    api_get "/projects/$encoded_path/merge_requests?state=opened&per_page=100" "$(get_pat "emma")"
    if [[ "$_API_STATUS" != "200" ]]; then
      echo "[ERROR] Failed to fetch MRs (HTTP $_API_STATUS)" >&2
      api_error_hint "$_API_STATUS" "$project_path"
      echo "$_API_RESPONSE" >&2
      return 1
    fi
    printf '%s\n' "$_API_RESPONSE" | python3 -m json.tool
    return 0
  fi

  local details_file
  details_file=$(mktemp)
  if ! fetch_mr_details "$project_path" > "$details_file"; then
    rm -f "$details_file"
    return 1
  fi

  local rc=0
  python3 "$SCRIPT_DIR/mr_readiness.py" eligible "$details_file" || rc=$?
  rm -f "$details_file"
  return "$rc"
}

cmd_mr_auto_approve() {
  identity_audit_run "mr-auto-approve" "${2:-emma}" "${1:-}" cmd_mr_auto_approve_impl "$@"
}

# Internal implementation of mr-auto-approve; the audited wrapper above adds the
# attempt/outcome records for this bulk consent command (#254, Maya 142804).
cmd_mr_auto_approve_impl() {
  local project_path="${1:-}"
  [[ -z "$project_path" ]] && { echo "[ERROR] Project path required" >&2; return 1; }

  local encoded_path
  encoded_path=$(url_encode_path "$project_path")

  echo "Checking eligible MRs (per-MR pipeline evidence)..."
  echo ""

  local eligible_mrs details_file rc=0
  details_file=$(mktemp)
  if ! fetch_mr_details "$project_path" > "$details_file"; then
    rm -f "$details_file"
    return 1
  fi
  eligible_mrs=$(python3 "$SCRIPT_DIR/mr_readiness.py" ids "$details_file") || rc=$?
  rm -f "$details_file"
  [[ "$rc" != 0 ]] && return "$rc"

  if [[ -z "$eligible_mrs" ]]; then
    echo "[INFO] No eligible MRs found for auto-approval."
    echo "Tip: Run 'mr-check-eligible' to see why MRs are ineligible."
    return 0
  fi

  echo "Found $(echo "$eligible_mrs" | wc -l | tr -d ' ') eligible MR(s)."
  echo ""
  
  local approved_count=0
  local failed_count=0
  
  while IFS= read -r mr_iid; do
    [[ -z "$mr_iid" ]] && continue
    
    # Use emma's PAT for auto-approval (reviewer identity)
    local emma_pat
    emma_pat=$(get_pat "emma")
    
    api_post "/projects/$encoded_path/merge_requests/$mr_iid/approve" "$emma_pat" ""
    
    if [[ "$_API_STATUS" == "200" || "$_API_STATUS" == "201" ]]; then
      echo "[OK] MR !$mr_iid approved (auto-approved)"
      approved_count=$((approved_count + 1))
    else
      echo "[WARN] MR !$mr_iid approval failed (HTTP $_API_STATUS) — may require manual approval" >&2
      failed_count=$((failed_count + 1))
    fi
  done <<< "$eligible_mrs"
  
  echo ""
  echo "=== Auto-Approval Summary ==="
  echo "  Approved: $approved_count"
  echo "  Failed:   $failed_count"
  
  if [[ $failed_count -gt 0 ]]; then
    return 1
  fi
}

# #278: find the latest "[MERGE-RECORD] merged-by" line across the fetched note
# pages. Enumerates the page-N.json files itself (the cmd_mr_status notes loop
# writes pages without a pages.txt index). Prints "<page>|<note id>|<username>|
# <line>"; "none" when absent or no pages exist; non-zero on malformed pages
# (the caller reports unknown, never a fabricated absence).
mr_status_attribution() {
  python3 - "$1" <<'PY'
import glob, json, os, re, sys
out_dir = sys.argv[1]
pages = []
for path in glob.glob(os.path.join(out_dir, "page-*.json")):
    m = re.fullmatch(r"page-(\d+)\.json", os.path.basename(path))
    if not m:
        sys.exit(1)
    pages.append((int(m.group(1)), path))
if not pages:
    print("none")
    raise SystemExit
pages.sort()
best = None
for p, path in pages:
    try:
        with open(path) as fh:
            data = json.load(fh)
    except Exception:
        sys.exit(1)
    if not isinstance(data, list):
        sys.exit(1)
    for note in data:
        if not isinstance(note, dict):
            continue
        body = note.get("body")
        if not isinstance(body, str):
            continue
        for line in body.splitlines():
            if line.strip().startswith("[MERGE-RECORD] merged-by"):
                best = (p, note.get("id"),
                        (note.get("author") or {}).get("username") or "unknown",
                        line.strip())
if best is None:
    print("none")
else:
    print("%s|%s|%s|%s" % best)
PY
}

cmd_mr_status() {
  local project_path="${1:-}"
  local mr_iid="${2:-}"

  [[ -z "$project_path" ]] && { echo "[ERROR] Project path required" >&2; return 1; }
  [[ -z "$mr_iid" ]] && { echo "[ERROR] MR IID required" >&2; return 1; }

  local encoded_path
  encoded_path=$(url_encode_path "$project_path")

  local pat
  pat=$(get_pat "emma")
  api_get "/projects/$encoded_path/merge_requests/$mr_iid" "$pat"

  if [[ "$_API_STATUS" != "200" ]]; then
    echo "[ERROR] Failed to fetch MR !$mr_iid (HTTP $_API_STATUS)" >&2
    api_error_hint "$_API_STATUS" "$project_path"
    echo "$_API_RESPONSE" >&2
    return 1
  fi

  local mr_file approvals_file selfv_file rc=0
  mr_file=$(mktemp)
  approvals_file=$(mktemp)
  selfv_file=$(mktemp)
  printf '%s' "$_API_RESPONSE" > "$mr_file"
  if api_get "/projects/$encoded_path/merge_requests/$mr_iid/approvals" "$pat" && [[ "$_API_STATUS" == "200" ]]; then
    printf '%s' "$_API_RESPONSE" > "$approvals_file"
  else
    echo "[WARN] Approval evidence unavailable (HTTP $_API_STATUS)" >&2
    printf 'null' > "$approvals_file"
  fi
  # #196 Condition C (Emma note 130446): surface author self-verdicts as a
  # DEFICIT line so an operator sees them BEFORE attempting a merge. Evidence is
  # the same MR-notes read the merge path uses; unavailable/malformed/truncated
  # notes are reported as unknown (never rendered as "no self-verdict").
  local notes_dir page page_file page_count sv_evidence mr_sha mr_author
  notes_dir=$(mktemp -d)
  sv_evidence=""
  page=1
  while (( page <= 10 )); do
    page_file="$notes_dir/page-$page.json"
    if ! api_get "/projects/$encoded_path/merge_requests/$mr_iid/notes?per_page=100&page=$page&sort=asc&order_by=created_at" "$pat" || [[ "$_API_STATUS" != "200" ]]; then
      sv_evidence="EVIDENCE_UNAVAILABLE"
      break
    fi
    printf '%s' "$_API_RESPONSE" > "$page_file"
    page_count=$(mr_merge_verdict_gate --page-count "$page_file" 2>/dev/null) || page_count=0
    if [[ ! "$page_count" =~ ^[0-9]+$ ]]; then
      sv_evidence="EVIDENCE_UNAVAILABLE"
      break
    fi
    if (( page_count < 100 )); then
      break
    fi
    if (( page == 10 )); then
      sv_evidence="EVIDENCE_TRUNCATED"
      break
    fi
    page=$((page + 1))
  done
  if [[ -z "$sv_evidence" ]]; then
    mr_sha=$(python3 -c 'import json,sys; mr=json.load(open(sys.argv[1])); print(mr.get("sha") or "")' "$mr_file" 2>/dev/null) || mr_sha=""
    mr_author=$(python3 -c 'import json,sys; mr=json.load(open(sys.argv[1])); print(((mr.get("author") or {}).get("username") or ""))' "$mr_file" 2>/dev/null) || mr_author=""
    sv_evidence=$(mr_merge_verdict_gate --self-verdicts-only "$mr_sha" --mr-author "$mr_author" "$notes_dir"/page-*.json 2>/dev/null) || sv_evidence="EVIDENCE_UNAVAILABLE"
    if [[ "$sv_evidence" == REFUSE* ]]; then
      sv_evidence="EVIDENCE_UNAVAILABLE"
    fi
  fi
  printf '%s\n' "$sv_evidence" > "$selfv_file"
  # #190 AC2/AC3: triggered-reviewer and coverage deficit. The clearings are the
  # classifier's CLEARING records (a clearing exact-head verdict satisfies a
  # triggered reviewer); the diff decides which rules fire. Reported only.
  local full_verdict=""
  if [[ "$sv_evidence" != EVIDENCE_* && -n "$mr_sha" ]]; then
    full_verdict=$(mr_merge_verdict_gate "$mr_sha" --mr-author "$mr_author" "$notes_dir"/page-*.json 2>/dev/null) || full_verdict=""
  fi
  # #278 AC2: resolve the merge attribution from the [MERGE-RECORD] merged-by
  # note BEFORE the notes pages are removed; the resolved value is printed in
  # the summary below. Unavailable/malformed/truncated notes evidence renders
  # the attribution as unknown, never as a fabricated absence.
  local attr_status=""
  case "$sv_evidence" in
    "")
      attr_status=$(mr_status_attribution "$notes_dir") || attr_status="" ;;
    EVIDENCE_*)
      attr_status="unknown-evidence" ;;
  esac
  rm -rf "$notes_dir"
  local changes_file clearing_file deficit_out ci_new_file
  changes_file=$(mktemp)
  clearing_file=$(mktemp)
  if api_get "/projects/$encoded_path/merge_requests/$mr_iid/changes" "$pat" && [[ "$_API_STATUS" == 200 ]]; then
    printf '%s' "$_API_RESPONSE" > "$changes_file"
  else
    rm -f "$changes_file"
    changes_file=""
  fi
  if [[ -n "$full_verdict" ]]; then
    printf '%s\n' "$full_verdict" | awk '$1 == "CLEARING" { print $2 }' > "$clearing_file"
  fi
  # #265: supply the new `.gitlab-ci.yml` so the classifier can map changed
  # lines to jobs (empty -> classifier fires conservatively).
  ci_new_file=$(fetch_ci_new_file "$encoded_path" "$mr_sha" "$pat" "$changes_file")
  deficit_out=$(mr_merge_gate deficits "$mr_file" "$approvals_file" "$changes_file" "$clearing_file" "" "$ci_new_file" 2>/dev/null) || deficit_out=""
  [[ -n "$ci_new_file" ]] && rm -f "$ci_new_file"
  python3 "$SCRIPT_DIR/mr_readiness.py" status "$mr_file" "$approvals_file" "$selfv_file" || rc=$?
  # #190 AC3 / #196 AC5: the DEFICIT lines, not a raw approval count.
  local dl
  while IFS= read -r dl; do
    case "$dl" in
      DEFICIT_TRIGGER\ *) set -- ${=dl}
        # #265: the matched path may carry a semantic-reason suffix containing
        # spaces ("... (deploy/publish job definition touched: deploy_prod)"),
        # so the tail after the rule name is joined verbatim instead of
        # reading only ${4} and dropping the reason.
        local ci265_reviewer="$2" ci265_rule="$3"; shift 3
        echo "  DEFICIT: triggered reviewer ${ci265_reviewer} not satisfied — rule ${ci265_rule} matched ${(j: :)@} (needs an exact-head approval or a clearing exact-head verdict)" ;;
      TRIGGER-SELF\ *) set -- ${=dl}
        local ci265_rule="$2" ci265_reviewer="$3"; shift 3
        echo "  WAIVED: triggered reviewer ${ci265_reviewer} — author-bound (rule ${ci265_rule} matched ${(j: :)@}); the rule binds an independent reviewer and the two-distinct non-author floor still applies (#247)" ;;
      DEFICIT_COVERAGE\ *) set -- ${=dl}
        echo "  DEFICIT: approvals — ${2} distinct non-author exact-head approval(s) (${3}); requires >= 2" ;;
      DEFICIT_EVIDENCE\ *) set -- ${=dl}
        echo "  DEFICIT: diff evidence ${2} — triggered-reviewer coverage cannot be evaluated (fail closed)" ;;
      DEFICIT_CONFIG\ *) set -- ${=dl}
        echo "  DEFICIT: reviewer configuration refused — ${2} ${3}" ;;
    esac
  done <<< "$deficit_out"
  if [[ "$full_verdict" == REFUSE* ]]; then
    echo "  DEFICIT: verdict — $full_verdict (active withhold at the reviewed head)"
  fi
  # #278 AC2: surface the merge attribution — one line, visible without reading
  # session histories (the value was resolved from the notes pages above).
  local attr_page attr_note_id attr_author attr_line
  if [[ "$attr_status" == "unknown-evidence" ]]; then
    echo "  Attribution:    unknown (MR notes evidence unavailable; #278)"
  elif [[ -n "$attr_status" && "$attr_status" != "none" ]]; then
    IFS='|' read -r attr_page attr_note_id attr_author attr_line <<< "$attr_status"
    echo "  Attribution:    $attr_line (note ${attr_note_id:-unknown} by $attr_author; #278)"
  else
    echo "  Attribution:    not recorded (no [MERGE-RECORD] merged-by note found; #278)"
  fi
  rm -f "$mr_file" "$approvals_file" "$selfv_file" "$changes_file" "$clearing_file"
  return "$rc"
}

cmd_mr_approvals() {
  local project_path="${1:-}"
  local mr_iid="${2:-}"

  [[ -z "$project_path" ]] && { echo "[ERROR] Project path required" >&2; return 1; }
  [[ -z "$mr_iid" ]] && { echo "[ERROR] MR IID required" >&2; return 1; }

  local encoded_path
  encoded_path=$(url_encode_path "$project_path")

  local pat
  pat=$(get_pat "emma")
  api_get "/projects/$encoded_path/merge_requests/$mr_iid/approvals" "$pat"

  if [[ "$_API_STATUS" != "200" ]]; then
    echo "[ERROR] Failed to fetch approvals for MR !$mr_iid (HTTP $_API_STATUS)" >&2
    api_error_hint "$_API_STATUS" "$project_path"
    echo "$_API_RESPONSE" >&2
    return 1
  fi

  printf '%s\n' "$_API_RESPONSE" | python3 -c '
import json, sys

approvals = json.load(sys.stdin) or {}
users = []
for entry in (approvals.get("approved_by") or []):
    user = entry.get("user") if isinstance(entry, dict) else None
    username = user.get("username") if isinstance(user, dict) else None
    if username:
        users.append(username)
print("[OK] MR !{} approvals for {}".format(sys.argv[2], sys.argv[1]))
print("Approved count:             {}".format(len(users)))
print("Approvals required:         {}".format(approvals.get("approvals_required", 0)))
for username in users:
    print("  - {}".format(username))
' "$project_path" "$mr_iid"
}

cmd_mr_show() {
  local project_path="${1:-}"
  local mr_iid="${2:-}"
  local mode="${3:-}"

  [[ -z "$project_path" ]] && { echo "[ERROR] Project path required" >&2; return 1; }
  [[ -z "$mr_iid" ]] && { echo "[ERROR] MR IID required" >&2; return 1; }
  [[ -n "$mode" && "$mode" != "--raw" ]] && { echo "[ERROR] Unknown option: $mode (only --raw is supported)" >&2; return 1; }

  local encoded_path
  encoded_path=$(url_encode_path "$project_path")

  local pat
  pat=$(get_pat "emma")
  api_get "/projects/$encoded_path/merge_requests/$mr_iid" "$pat"

  if [[ "$_API_STATUS" != "200" ]]; then
    echo "[ERROR] Failed to fetch MR !$mr_iid (HTTP $_API_STATUS)" >&2
    api_error_hint "$_API_STATUS" "$project_path"
    echo "$_API_RESPONSE" >&2
    return 1
  fi

  if [[ "$mode" == "--raw" ]]; then
    printf '%s\n' "$_API_RESPONSE" | python3 -m json.tool
    return 0
  fi

  printf '%s\n' "$_API_RESPONSE" | python3 -c "
import json, sys

mr = json.load(sys.stdin)
def user(obj):
    return (obj or {}).get('username', '')

print('=== MR Show ===')
print(f\"  IID:                !{mr.get('iid', '')}\")
print(f\"  Title:              {mr.get('title', '')}\")
print(f\"  Author:             {user(mr.get('author'))}\")
print(f\"  State:              {mr.get('state', '')}\")
print(f\"  Draft:              {str(mr.get('draft', mr.get('work_in_progress', ''))).lower()}\")
print(f\"  Source -> Target:   {mr.get('source_branch', '')} -> {mr.get('target_branch', '')}\")
print(f\"  Source SHA:         {mr.get('sha', '')}\")
print(f\"  Merge Status:       {mr.get('merge_status', '')}\")
print(f\"  Detailed Status:    {mr.get('detailed_merge_status', 'n/a')}\")
print(f\"  Has Conflicts:      {str(mr.get('has_conflicts', '')).lower()}\")
print(f\"  Blocking Disc. Res: {str(mr.get('blocking_discussions_resolved', '')).lower()}\")
hp = mr.get('head_pipeline')
if isinstance(hp, dict):
    print(f\"  Head Pipeline:      id={hp.get('id', '')} status={hp.get('status', '')} sha={hp.get('sha', '')}\")
    print(f\"  Pipeline URL:       {hp.get('web_url', '')}\")
else:
    print('  Head Pipeline:      none')
print(f\"  Auto-merge:         {str(mr.get('merge_when_pipeline_succeeds', '')).lower()}\")
print(f\"  Created At:         {mr.get('created_at', '')}\")
print(f\"  Updated At:         {mr.get('updated_at', '')}\")
if mr.get('merged_at'):
    print(f\"  Merged At:          {mr.get('merged_at', '')}\")
    print(f\"  Merged By:          {user(mr.get('merged_by'))}\")
if mr.get('closed_at'):
    print(f\"  Closed At:          {mr.get('closed_at', '')}\")
labels = mr.get('labels', [])
print(f\"  Labels:             {', '.join(labels) if labels else '-'}\")
print(f\"  URL:                {mr.get('web_url', '')}\")
desc = mr.get('description') or ''
print()
print('=== Description ===')
print(desc if desc.strip() else '(empty)')
"
}

cmd_mr_commits() {
  local project_path="${1:-}"
  local mr_iid="${2:-}"
  local mode="${3:-}"

  [[ -z "$project_path" ]] && { echo "[ERROR] Project path required" >&2; return 1; }
  [[ -z "$mr_iid" ]] && { echo "[ERROR] MR IID required" >&2; return 1; }
  [[ -n "$mode" && "$mode" != "--raw" ]] && { echo "[ERROR] Unknown option: $mode (only --raw is supported)" >&2; return 1; }

  local encoded_path pat
  encoded_path=$(url_encode_path "$project_path")
  pat=$(get_pat "emma")

  # Bounded, fail-closed pagination (same contract as the notes read, #194):
  # COMMITS_PAGE_SIZE per page, at most COMMITS_PAGE_CAP pages, and a page
  # bound hit WITH a full final page is truncated evidence — later commits
  # would be invisible to the closing-keyword scan, so the read fails closed
  # instead of returning a partial list.
  local page=1 count overflow=0 page_file
  local -a page_files
  page_files=()
  local page_dir
  page_dir=$(mktemp -d "${TMPDIR:-/tmp}/oelite-mr-commits.XXXXXX")
  while (( page <= COMMITS_PAGE_CAP )); do
    if ! api_get "/projects/$encoded_path/merge_requests/$mr_iid/commits?per_page=$COMMITS_PAGE_SIZE&page=$page" "$pat" \
       || [[ "$_API_STATUS" != "200" ]]; then
      echo "[ERROR] Failed to fetch commits for MR !$mr_iid (HTTP ${_API_STATUS:-?}) page $page — failing closed." >&2
      api_error_hint "${_API_STATUS:-?}" "$project_path"
      echo "$_API_RESPONSE" >&2
      rm -rf -- "$page_dir"
      return 1
    fi
    page_file="$page_dir/page-$page.json"
    printf '%s' "$_API_RESPONSE" > "$page_file"
    count=$(mr_commits_page_count "$_API_RESPONSE")
    if [[ ! "$count" =~ ^[0-9]+$ ]]; then
      echo "[ERROR] Unparseable commit page response — failing closed." >&2
      rm -rf -- "$page_dir"
      return 1
    fi
    page_files+=("$page_file")
    if (( count == COMMITS_PAGE_SIZE )) && (( page == COMMITS_PAGE_CAP )); then
      overflow=1
      break
    fi
    if (( count == 0 )); then
      break
    fi
    page=$(( page + 1 ))
  done
  if (( overflow == 1 )); then
    echo "[ERROR] Commit list for MR !$mr_iid exceeded the ${COMMITS_PAGE_CAP}-page bound (${COMMITS_PAGE_SIZE}/page) — truncated evidence; failing closed." >&2
    rm -rf -- "$page_dir"
    return 1
  fi

  local merged_json
  merged_json=$(mr_commits_concat_pages "${page_files[@]}") || {
    echo "[ERROR] Commit page merge failed — failing closed." >&2
    rm -rf -- "$page_dir"
    return 1
  }
  rm -rf -- "$page_dir"

  if [[ "$mode" == "--raw" ]]; then
    printf '%s\n' "$merged_json"
    return 0
  fi

  printf '%s\n' "$merged_json" | python3 -c '
import json, sys
try:
    rows = json.load(sys.stdin)
except Exception:
    print("[ERROR] unparseable commit list (fail closed)", file=sys.stderr)
    sys.exit(1)
if not isinstance(rows, list):
    print("[ERROR] unexpected commit list shape (fail closed)", file=sys.stderr)
    sys.exit(1)
print("=== MR Commits ===")
for commit in rows:
    author = str(commit.get("author_name") or "(unknown)")
    print("  %-10s %-24s %s" % (str(commit.get("short_id", "")), author, commit.get("title", "")))
print("  total: %d" % len(rows))
'
}

# Element count of one commit page (JSON array) on stdout, empty when the body
# is malformed or is not a JSON array (the caller regex-validates the result).
mr_commits_page_count() {
  printf '%s' "$1" | python3 -c '
import json, sys
try:
    data = json.load(sys.stdin)
except Exception:
    data = None
print(len(data) if isinstance(data, list) else "")
'
}

# Concatenate page JSON files (in page order) into one pretty JSON array on
# stdout; non-zero when any page is malformed or not a JSON array.
mr_commits_concat_pages() {
  python3 -c '
import json, sys
merged = []
for path in sys.argv[1:]:
    try:
        with open(path) as handle:
            page = json.load(handle)
    except Exception:
        sys.exit(1)
    if not isinstance(page, list):
        sys.exit(1)
    merged.extend(page)
print(json.dumps(merged, indent=2))
' "$@"
}

cmd_pipeline_jobs() {
  local project_path="${1:-}"
  local pipeline_id="${2:-}"

  [[ -z "$project_path" ]] && { echo "[ERROR] Project path required" >&2; return 1; }
  # Numeric-ID validation must not depend on zsh/regex (#240): use is_uint.
  { [[ -z "$pipeline_id" ]] || ! is_uint "$pipeline_id"; } && { echo "[ERROR] Numeric pipeline ID required" >&2; return 1; }

  # Fail closed if a helper this verb needs is missing — never exit 0 silently.
  require_cmd curl "GitLab API transport" || return 1
  require_cmd python3 "pipeline-jobs JSON renderer" || return 1

  local encoded_path pat
  encoded_path=$(url_encode_path "$project_path")
  pat=$(get_pat "emma")
  api_get "/projects/$encoded_path/pipelines/$pipeline_id/jobs?per_page=100" "$pat" || return 1

  if [[ "$_API_STATUS" == "404" ]]; then
    echo "[ERROR] Pipeline $pipeline_id not found in $project_path (HTTP 404)." >&2
    api_error_hint "$_API_STATUS" "$project_path"
    return 1
  fi
  if [[ "$_API_STATUS" != "200" ]]; then
    echo "[ERROR] Failed to fetch jobs for pipeline $pipeline_id (HTTP $_API_STATUS)" >&2
    api_error_hint "$_API_STATUS" "$project_path"
    echo "$_API_RESPONSE" >&2
    return 1
  fi

  # Render explicitly so a python3/parse failure is reported as a named helper
  # failure with a non-zero exit, not a bare shell error or empty output (#240).
  if ! printf '%s\n' "$_API_RESPONSE" | python3 -c '
import json, sys

try:
    jobs = json.load(sys.stdin)
except Exception as exc:
    print("[ERROR] pipeline-jobs: malformed jobs response (JSON parse failed: %s)" % exc, file=sys.stderr)
    raise SystemExit(1)
if not isinstance(jobs, list):
    print("[ERROR] pipeline-jobs: unexpected jobs response shape (expected a JSON array)", file=sys.stderr)
    raise SystemExit(1)
if not jobs:
    print("No jobs found for pipeline.")
    raise SystemExit(0)

print("ID     | STAGE        | STATUS     | NAME                           | QUEUED (UTC)       | FAILURE REASON")
print("-" * 135)
failed = []
for job in jobs:
    queued = (job.get("queued_at", "") or job.get("created_at", "") or "")
    queued = queued.replace("T", " ")[:16] if queued else "-"
    print("{:<6} | {:<12} | {:<10} | {:<30} | {:<18} | {}".format(
        job.get("id", ""), job.get("stage", ""), job.get("status", ""),
        job.get("name", ""), queued, job.get("failure_reason") or "-"))
    if job.get("status") == "failed":
        failed.append(str(job.get("id", "")))

if failed:
    print("\nFAILED JOB IDS: " + ", ".join(failed))
else:
    print("\nFAILED JOB IDS: (none)")
print("\nJob trace may contain sensitive build output; fetch it only when needed.")
'; then
    echo "[ERROR] pipeline-jobs: JSON renderer (python3) failed; refusing to report a green pipeline (fail closed, #240)." >&2
    return 1
  fi
}

cmd_ci_vars() {
  # READ-ONLY: list project OR group CI variable NAMES + flags. NEVER prints values.
  local project_path="${1:-}"
  local agent="${2:-emma}"

  [[ -z "$project_path" ]] && { echo "[ERROR] Project or group path required" >&2; return 1; }
  [[ -z "$agent" ]] && agent="emma"

  local encoded_path pat endpoint
  encoded_path=$(url_encode_path "$project_path")

  # /groups/ paths query group-inherited variables; otherwise project variables.
  if [[ "$project_path" == groups/* ]]; then
    encoded_path=$(url_encode_path "${project_path#groups/}")
    endpoint="/groups/$encoded_path/variables?per_page=100"
  else
    endpoint="/projects/$encoded_path/variables?per_page=100"
  fi

  pat=$(get_pat "$agent")
  api_get "$endpoint" "$pat"

  if [[ "$_API_STATUS" != "200" ]]; then
    echo "[ERROR] Failed to fetch CI variables (HTTP $_API_STATUS) — note: a 403/404 may mean the PAT lacks read access to variables." >&2
    api_error_hint "$_API_STATUS" "$project_path"
    return 1
  fi

  printf '%s\n' "$_API_RESPONSE" | python3 -c '
import json, sys

data = json.load(sys.stdin)
vars_list = data if isinstance(data, list) else data.get("variables", [])
if not vars_list:
    print("0 CI variables at this level.")
    raise SystemExit(0)

print("KEY                            | PROTECTED | MASKED | SCOPED-ENVIRONMENTS")
print("-" * 85)
for v in vars_list:
    print("{:<30} | {:<9} | {:<6} | {}".format(
        str(v.get("key", ""))[:30],
        str(v.get("protected", False)),
        str(v.get("masked", False)),
        str(v.get("environment_scope", "*"))))
print("\n[Values intentionally NOT displayed — masked/secret material stays hidden.]")
'
}

# URL-encode a CI variable KEY for use as a URL path segment. Keys are
# restricted to alphanumerics + _ - . by GitLab, but we encode defensively
# anyway so a malformed key can never change the URL structure.
url_encode_path_segment() {
  url_encode_query "$1"
}

# Validate a value against GitLab's masking constraints BEFORE calling the API:
# >= 8 chars, no whitespace, and only A-Za-z0-9 plus _ - + = . : / @ .
# Fails with a clear error so the caller learns the constraint, not a 400.
ci_var_masking_check() {
  local value="$1"
  if [[ ${#value} -lt 8 ]]; then
    echo "[ERROR] --masked requires a value of at least 8 characters (GitLab masking constraint)" >&2
    return 1
  fi
  if [[ "$value" =~ [[:space:]] ]]; then
    echo "[ERROR] --masked requires a value with no whitespace (GitLab masking constraint)" >&2
    return 1
  fi
  if [[ ! "$value" =~ ^[A-Za-z0-9_+/.:=@-]+$ ]]; then
    echo "[ERROR] --masked requires a value using only A-Z a-z 0-9 _ - + = . : / @ (GitLab masking constraint)" >&2
    return 1
  fi
}

# Build the create/update JSON payload. The VALUE arrives on STDIN (never as
# argv, never echoed) and is JSON-escaped by python3 before it is embedded in
# the request body. Body keys sent depend on what applies.
ci_var_build_payload() {
  local key="$1"
  local protected="$2"   # true|false string
  local masked="$3"      # true|false string
  local scope="$4"       # environment scope, may be empty
  python3 -c '
import json, sys
value = sys.stdin.read()
payload = {
    "key": sys.argv[1],
    "value": value,
    "variable_type": "env_var",
    "protected": sys.argv[2] == "true",
    "masked": sys.argv[3] == "true",
}
if sys.argv[4]:
    payload["environment_scope"] = sys.argv[4]
print(json.dumps(payload))
' "$key" "$protected" "$masked" "$scope"
}

# Render an unknown option without exposing an inline value. Unknown options
# may carry secrets even when their spelling is not recognized, so the value
# after '=' is never included in diagnostics. Secret-bearing options without
# '=' are also replaced with a fixed diagnostic.
ci_var_unknown_option_diagnostic() {
  local arg="$1"
  local option_name="${arg%%=*}"
  local lower_option_name="${option_name:l}"

  case "$lower_option_name" in
    --value|--value-*|--secret|--secret-*|--token|--token-*|--password|--password-*|--pass|--pass-*|--pat|--pat-*|--credential|--credential-*|--key|--key-*)
      print -r -- "<redacted secret-bearing option>"
      ;;
    *)
      if [[ "$arg" == *=* ]]; then
        print -r -- "$option_name=<redacted>"
      else
        print -r -- "$arg"
      fi
      ;;
  esac
}

cmd_ci_variable_set() {
  # Create-or-update a project CI variable. The value is NEVER printed or
  # echoed: it is read from --value-stdin / --value-env and passed to the API
  # as a JSON body via --data-binary @- (api_call). Output only carries
  # action + key + flags + HTTP status. (coding-standards #157, #160)
  #
  # SECURITY (#160): --value (argv secret transport) is REJECTED before any
  # credential lookup, project resolution, or API call — argv values leak via
  # shell history and process listings (Maya note 118549).
  local project_path="${1:-}"
  local agent="${2:-}"
  local key="${3:-}"

  [[ -z "$project_path" ]] && { echo "[ERROR] Project path required" >&2; return 1; }
  [[ -z "$agent" ]] && { echo "[ERROR] Agent required" >&2; return 1; }
  [[ -z "$key" ]] && { echo "[ERROR] Variable key required" >&2; return 1; }
  validate_agent "$agent" || return 1

  shift 3 || return 1

  local value="" value_source="" value_env=""
  local protected=false masked=false scope=""

  while [[ $# -gt 0 ]]; do
    case "$1" in
      --value)
        echo "[ERROR] --value is rejected: secret values must not be passed via argv; use --value-stdin or --value-env <VARNAME>" >&2
        return 1
        ;;
      --value-stdin)        value_source="stdin"; shift ;;
      --value-env)          value_env="$2"; value_source="env"; shift 2 ;;
      --protected)          protected=true; shift ;;
      --masked)             masked=true; shift ;;
      --environment-scope)  scope="$2"; shift 2 ;;
      *)
        echo "[ERROR] Unknown option: $(ci_var_unknown_option_diagnostic "$1")" >&2
        return 1
        ;;
    esac
  done

  case "$value_source" in
    stdin) value=$(cat) ;;
    env)
      [[ -z "$value_env" ]] && { echo "[ERROR] --value-env requires a variable name" >&2; return 1; }
      value="${(P)value_env:-}"
      [[ -z "$value" ]] && { echo "[ERROR] Environment variable $value_env is empty or unset" >&2; return 1; }
      ;;
    *)
      echo "[ERROR] No value source given. Use --value-stdin or --value-env <VARNAME>" >&2
      return 1
      ;;
  esac

  if [[ "$masked" == true ]]; then
    ci_var_masking_check "$value" || return 1
  fi

  local pat project_id encoded_key
  pat=$(get_pat "$agent")
  project_id=$(resolve_project_id "$project_path" "$agent")
  if [[ -z "$project_id" ]]; then
    echo "[ERROR] Could not resolve project id for $project_path" >&2
    return 1
  fi
  encoded_key=$(url_encode_path_segment "$key")

  local payload
  payload=$(printf '%s' "$value" | ci_var_build_payload "$key" "$protected" "$masked" "$scope")

  # Create-or-update: GET the variable first. 200 => PUT, 404 => POST.
  api_get "/projects/$project_id/variables/$encoded_key" "$pat"
  local action
  if [[ "$_API_STATUS" == "200" ]]; then
    action="updated"
    api_put "/projects/$project_id/variables/$encoded_key" "$pat" "$payload"
  elif [[ "$_API_STATUS" == "404" ]]; then
    action="created"
    api_post "/projects/$project_id/variables" "$pat" "$payload"
  else
    echo "[ERROR] Failed to check existing CI variable $key on $project_path (HTTP $_API_STATUS)" >&2
    api_error_hint "$_API_STATUS" "$project_path"
    return 1
  fi

  if [[ "$_API_STATUS" != "200" && "$_API_STATUS" != "201" ]]; then
    echo "[ERROR] Failed to $action CI variable $key on $project_path (HTTP $_API_STATUS)" >&2
    api_error_hint "$_API_STATUS" "$project_path"
    return 1
  fi

  # Confirmation output: key + flags + HTTP status ONLY. Never the value.
  echo "[OK] CI variable $key ${action} on $project_path (protected=$protected masked=$masked environment_scope=${scope:-*}) (HTTP $_API_STATUS)"
}

cmd_ci_variable_delete() {
  # Delete a project CI variable. Prints only the key + HTTP status — never
  # any value material. (coding-standards #157)
  local project_path="${1:-}"
  local agent="${2:-}"
  local key="${3:-}"

  [[ -z "$project_path" ]] && { echo "[ERROR] Project path required" >&2; return 1; }
  [[ -z "$agent" ]] && { echo "[ERROR] Agent required" >&2; return 1; }
  [[ -z "$key" ]] && { echo "[ERROR] Variable key required" >&2; return 1; }
  validate_agent "$agent" || return 1

  shift 3 || return 1

  local scope=""
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --environment-scope)  scope="$2"; shift 2 ;;
      *)
        echo "[ERROR] Unknown option: $(ci_var_unknown_option_diagnostic "$1")" >&2
        return 1
        ;;
    esac
  done

  local pat project_id encoded_key
  pat=$(get_pat "$agent")
  project_id=$(resolve_project_id "$project_path" "$agent")
  if [[ -z "$project_id" ]]; then
    echo "[ERROR] Could not resolve project id for $project_path" >&2
    return 1
  fi
  encoded_key=$(url_encode_path_segment "$key")

  # Environment scope participates in the variable's identity when set.
  local endpoint="/projects/$project_id/variables/$encoded_key"
  if [[ -n "$scope" ]]; then
    endpoint+="?filter%5Benvironment_scope%5D=$(url_encode_query "$scope")"
  fi

  api_call "DELETE" "$endpoint" "$pat"

  if [[ "$_API_STATUS" == "204" ]]; then
    echo "[OK] CI variable $key deleted from $project_path (HTTP $_API_STATUS)"
  elif [[ "$_API_STATUS" == "404" ]]; then
    echo "[ERROR] CI variable $key not found on $project_path (HTTP $_API_STATUS)" >&2
    return 1
  else
    echo "[ERROR] Failed to delete CI variable $key from $project_path (HTTP $_API_STATUS)" >&2
    api_error_hint "$_API_STATUS" "$project_path"
    return 1
  fi
}

cmd_ci_lint() {
  # READ-ONLY: validate a project's CI config for a branch via GitLab CI Lint.  # Usage: ci-lint <project> <branch> [agent]
  # GitLab returns the parsed pipeline (stages + jobs + rules evaluation), which
  # lets agents diagnose WHY a job was created/missing — mirroring ci-vars/runners
  # read-only ops (coding-standards #88).
  local project_path="${1:-}"
  local branch="${2:-develop}"
  local agent="${3:-emma}"

  [[ -z "$project_path" ]] && { echo "[ERROR] Project path required" >&2; return 1; }
  [[ -z "$branch" ]] && branch="develop"
  validate_agent "$agent" || return 1

  local encoded_path pat data
  encoded_path=$(url_encode_path "$project_path")
  pat=$(get_pat "$agent")

  # Fetch the raw .gitlab-ci.yml from the branch (read-only repo file access).
  api_get "/projects/$encoded_path/repository/files/%2Egitlab%2Dci%2Eyml/raw?ref=$(url_encode_query "$branch")" "$pat"
  if [[ "$_API_STATUS" != "200" ]]; then
    echo "[ERROR] Failed to fetch .gitlab-ci.yml from $branch (HTTP $_API_STATUS)" >&2
    api_error_hint "$_API_STATUS" "$project_path"
    return 1
  fi
  local content="$_API_RESPONSE"

  # JSON-encode the content via python3 (avoid embedding file into shell var).
  local json_payload
  json_payload=$(python3 -c '
import json, sys
content = sys.stdin.read()
print(json.dumps({"content": content, "include_merged_yaml": True, "include_jobs": True}))
' <<< "$content")

  api_post "/projects/$encoded_path/ci/lint" "$pat" "$json_payload"

  if [[ "$_API_STATUS" != "200" ]]; then
    echo "[ERROR] CI lint request failed (HTTP $_API_STATUS)" >&2
    echo "$_API_RESPONSE" | head -5 >&2
    return 1
  fi

  printf '%s\n' "$_API_RESPONSE" | python3 -c '
import json, sys

data = json.load(sys.stdin)
print("valid   :", data.get("valid"))
print("top keys:", list(data.keys()))
if data.get("errors"):
    print("errors:")
    for e in data["errors"]:
        print("  -", e)
if data.get("warnings"):
    print("warnings:")
    for w in data["warnings"]:
        print("  -", w)
if data.get("messages"):
    print("messages:")
    for m in data["messages"]:
        print("  -", m)
jobs = data.get("jobs") or []
stages_raw = data.get("stages")
if stages_raw is not None:
    print(f"stages  : {stages_raw}")
print(f"jobs    : n={len(jobs)}")
for j in jobs:
    name = j.get("name", "")
    stage = j.get("stage", "")
    when = j.get("when", "")
    allowed = j.get("allow_failure")
    tag = ",".join(j.get("tag_list", [])) or "(untagged)"
    print(" {} | {} | allowed_failure={} | when={}".format(name, stage, allowed, when))
'
}

cmd_project_clusters() {
  # READ-ONLY: list Kubernetes cluster integrations (legacy clusters + agents)
  # for the project — deploy jobs can be silently skipped when an inactive
  # legacy cluster integration exists (GitLab deploy-job skipping rules) —
  # coding-standards #88 diagnostic series.
  local project_path="${1:-}"
  local agent="${2:-emma}"

  [[ -z "$project_path" ]] && { echo "[ERROR] Project path required" >&2; return 1; }
  validate_agent "$agent" || return 1

  local encoded_path pat
  encoded_path=$(url_encode_path "$project_path")
  pat=$(get_pat "$agent")

  echo "=== clusters (legacy integration) ==="
  api_get "/projects/$encoded_path/clusters" "$pat"
  if [[ "$_API_STATUS" == "200" ]]; then
    printf '%s\n' "$_API_RESPONSE" | python3 -c '
import json, sys
try:
    data = json.load(sys.stdin)
except Exception:
    print("(unparseable response)"); raise SystemExit(0)
clusters = data if isinstance(data, list) else []
if not clusters:
    print("(none)")
for c in clusters:
    print("{:<28} | enabled={} | platform=({})".format(
        c.get("name", ""), str(c.get("enabled", False)).lower(),
        str(c.get("platform_kubernetes_attributes", {}).get("api_url", "n/a"))))
'
  else
    echo "[HTTP $_API_STATUS] (404/400 may mean legacy clusters not exposed — old GitLab runs them via /projects/:id/cluster)"
  fi

  echo "=== cluster_agents ==="
  api_get "/projects/$encoded_path/cluster_agents" "$pat"
  if [[ "$_API_STATUS" == "200" ]]; then
    printf '%s\n' "$_API_RESPONSE" | python3 -c '
import json, sys
try:
    data = json.load(sys.stdin)
except Exception:
    print("(unparseable response)"); raise SystemExit(0)
agents = data.get("agents", []) if isinstance(data, dict) else []
if not agents:
    print("(none)")
for a in agents:
    conn = a.get("connections") or a.get("active_connections") or []
    print("{:<24} | connections={}".format(a.get("name", ""), len(conn)))
'
  else
    echo "[HTTP $_API_STATUS]"
  fi

  echo "=== ci config path (project attrs) ==="
  api_get "/projects/$encoded_path" "$pat"
  if [[ "$_API_STATUS" == "200" ]]; then
    printf '%s\n' "$_API_RESPONSE" | python3 -c '
import json, sys
try:
    p = json.load(sys.stdin)
except Exception:
    print("(unparseable project response)"); raise SystemExit(0)
print("ci_config_path:", p.get("ci_config_path", "(empty — default .gitlab-ci.yml)"))
print("auto_devops   :", p.get("auto_devops_enabled"))
print("archived      :", p.get("archived"))
'
  else
    echo "[HTTP $_API_STATUS]"
  fi

  echo "=== environments (names/tiers, latest deploys) ==="
  api_get "/projects/$encoded_path/environments?per_page=20" "$pat"
  if [[ "$_API_STATUS" == "200" ]]; then
    printf '%s\n' "$_API_RESPONSE" | python3 -c '
import json, sys
try:
    envs = json.load(sys.stdin)
except Exception:
    print("(unparseable response)"); raise SystemExit(0)
if not envs:
    print("(none)")
for e in envs:
    print("{:<22} | tier={:<12} | enabled={}".format(
        e.get("name", ""), str(e.get("tier")), str(e.get("enabled", False)).lower()))
'
  else
    echo "[HTTP $_API_STATUS]"
  fi
}

cmd_project_runners() {
  # READ-ONLY: list shared/project runners visible to the project (tags + status).
  local project_path="${1:-}"
  local agent="${2:-emma}"

  [[ -z "$project_path" ]] && { echo "[ERROR] Project path required" >&2; return 1; }

  local encoded_path pat
  encoded_path=$(url_encode_path "$project_path")
  pat=$(get_pat "$agent")
  api_get "/projects/$encoded_path/runners?per_page=100" "$pat"

  if [[ "$_API_STATUS" != "200" ]]; then
    echo "[ERROR] Failed to fetch runners (HTTP $_API_STATUS)" >&2
    api_error_hint "$_API_STATUS" "$project_path"
    return 1
  fi

  printf '%s\n' "$_API_RESPONSE" | python3 -c '
import json, sys

data = json.load(sys.stdin)
runners = data if isinstance(data, list) else data.get("runners", [])
if not runners:
    print("No runners visible to this project.")
    raise SystemExit(0)

print("ID     | STATUS        | SHARED | TAGS")
print("-" * 70)
for r in runners:
    tags = ",".join(r.get("tag_list") or r.get("tags") or []) or "(untagged)"
    print("{:<6} | {:<13} | {:<6} | {}".format(
        r.get("id", ""), str(r.get("status", "")), str(r.get("is_shared", False)).lower(), tags))
'
}

# ── #113: read-only container-registry commands ────────────────────────
# Gate-3 image-pin evidence for DEPLOYMENT-OBSERVABILITY-STANDARD: list a
# project's registry repositories and resolve one tag to its immutable
# digest. Both are strictly read-only and use the emma PAT (read-lane
# convention, same as pipeline-job-trace / mr-notes).
cmd_registry_repositories() {
  # READ-ONLY: GET /projects/:id/registry/repositories — id + location list.
  local project_path="${1:-}"

  [[ -z "$project_path" ]] && { echo "[ERROR] Project path required" >&2; return 1; }

  local encoded_path pat
  encoded_path=$(url_encode_path "$project_path")
  pat=$(get_pat "emma")
  api_get "/projects/$encoded_path/registry/repositories?per_page=100" "$pat"

  if [[ "$_API_STATUS" != "200" ]]; then
    echo "[ERROR] Failed to fetch registry repositories (HTTP $_API_STATUS)" >&2
    api_error_hint "$_API_STATUS" "$project_path"
    return 1
  fi

  printf '%s\n' "$_API_RESPONSE" | python3 -c '
import json, sys
try:
    data = json.load(sys.stdin)
except Exception:
    print("[ERROR] Unparseable registry-repositories response")
    raise SystemExit(1)
repos = data if isinstance(data, list) else []
if not repos:
    print("No registry repositories found")
    raise SystemExit(0)
print("ID       | LOCATION")
print("-" * 70)
for r in repos:
    print("{:<8} | {}".format(r.get("id", ""), r.get("location", "")))
'
}

cmd_registry_tag() {
  # READ-ONLY: GET /projects/:id/registry/repositories/:rid/tags/:tag —
  # resolve a tag to its immutable digest for image-pin evidence. Input is
  # validated before any request; error diagnostics are status+class only
  # (#162/#165 hygiene) — the response body is never printed.
  local project_path="${1:-}"
  local repository_id="${2:-}"
  local tag="${3:-}"

  [[ -z "$project_path" ]] && { echo "[ERROR] Project path required" >&2; return 1; }
  { [[ -z "$repository_id" ]] || ! is_uint "$repository_id"; } && { echo "[ERROR] Numeric repository ID required" >&2; return 1; }
  [[ -z "$tag" ]] && { echo "[ERROR] Tag name required" >&2; return 1; }

  local encoded_path pat encoded_tag
  encoded_path=$(url_encode_path "$project_path")
  encoded_tag=$(url_encode_query "$tag")
  pat=$(get_pat "emma")
  api_get "/projects/$encoded_path/registry/repositories/$repository_id/tags/$encoded_tag" "$pat"

  if [[ "$_API_STATUS" != "200" ]]; then
    echo "[ERROR] Failed to fetch registry tag $repository_id/$tag (HTTP $_API_STATUS)" >&2
    api_error_hint "$_API_STATUS" "$project_path"
    return 1
  fi

  printf '%s\n' "$_API_RESPONSE" | python3 -c '
import json, sys
try:
    t = json.load(sys.stdin)
except Exception:
    print("[ERROR] Unparseable registry-tag response")
    raise SystemExit(1)
if not isinstance(t, dict):
    print("[ERROR] Unexpected registry-tag response shape")
    raise SystemExit(1)
print("name       :", t.get("name", ""))
print("digest     :", t.get("digest") or "(absent)")
print("location   :", t.get("location", ""))
print("created_at :", t.get("created_at") or "(absent)")
'
}

cmd_pipeline_job_trace() {
  local project_path="${1:-}"
  local job_id="${2:-}"

  [[ -z "$project_path" ]] && { echo "[ERROR] Project path required" >&2; return 1; }
  { [[ -z "$job_id" ]] || ! is_uint "$job_id"; } && { echo "[ERROR] Numeric job ID required" >&2; return 1; }

  local encoded_path pat
  encoded_path=$(url_encode_path "$project_path")
  pat=$(get_pat "emma")
  api_get "/projects/$encoded_path/jobs/$job_id/trace" "$pat"

  if [[ "$_API_STATUS" != "200" ]]; then
    echo "[ERROR] Failed to fetch trace for job $job_id (HTTP $_API_STATUS)" >&2
    api_error_hint "$_API_STATUS" "$project_path"
    echo "$_API_RESPONSE" >&2
    return 1
  fi

  printf '%s\n' "$_API_RESPONSE"
}

# ── #151: read-only job artifact retrieval ─────────────────────────────
# Validate job_artifact input arguments (no API request is made here).
# Prints nothing; returns nonzero with a diagnostic on invalid input.
validate_job_artifact_args() {
  local project_path="$1" job_id="$2" artifact_path="$3"

  [[ -z "$project_path" ]] && { echo "[ERROR] Project path required" >&2; return 1; }
  { [[ -z "$job_id" ]] || ! is_uint "$job_id"; } && { echo "[ERROR] Numeric job ID required" >&2; return 1; }
  [[ -z "$artifact_path" ]] && { echo "[ERROR] Artifact path required" >&2; return 1; }
  # Reject traversal and URL-hostile characters before any request is made.
  [[ "$artifact_path" == /* ]] && { echo "[ERROR] Artifact path must be relative (no leading '/')" >&2; return 1; }
  [[ "$artifact_path" == *..* ]] && { echo "[ERROR] Artifact path must not contain '..'" >&2; return 1; }
  [[ "$artifact_path" == *[\?#\ ]* || "$artifact_path" == *[$'\n\r\t']* ]] && { echo "[ERROR] Artifact path contains forbidden characters" >&2; return 1; }
  return 0
}

cmd_job_artifact() {
  local project_path="${1:-}"
  local job_id="${2:-}"
  local artifact_path="${3:-}"
  local positional_count=$#
  if (( positional_count >= 3 )); then
    shift 3
  else
    shift "$positional_count"
  fi

  local mode="content" output_file=""
  local arg
  while [[ $# -gt 0 ]]; do
    arg="$1"; shift
    case "$arg" in
      --info)   mode="info" ;;
      --output)
        [[ $# -gt 0 && -n "$1" ]] || { echo "[ERROR] --output requires a file path" >&2; return 1; }
        output_file="$1"; shift ;;
      --output=*)
        output_file="${arg#--output=}"
        [[ -n "$output_file" ]] || { echo "[ERROR] --output requires a file path" >&2; return 1; } ;;
      *) echo "[ERROR] Unknown option: $arg" >&2; return 1 ;;
    esac
  done

  validate_job_artifact_args "$project_path" "$job_id" "$artifact_path" || return 1
  [[ -z "$output_file" ]] || { [[ "$mode" == "content" ]] || { echo "[ERROR] --output is only valid without --info" >&2; return 1; }; }

  local encoded_path encoded_artifact pat
  encoded_path=$(url_encode_path "$project_path") || return 1
  encoded_artifact=$(url_encode_path "$artifact_path")
  pat=$(get_pat "emma")
  [[ -n "$pat" ]] || { echo "[ERROR] PAT is empty; refusing authenticated artifact request" >&2; return 1; }

  if [[ "$mode" == "info" ]]; then
    # Metadata-only request for the named artifact. Do not put the response
    # body in a shell variable: even --info must never expose artifact bytes.
    local info_headers info_status content_type content_length
    local info_curl_rc=0
    info_headers=$(mktemp)
    # Capture curl's transport exit status without tripping `set -e`: a
    # transport failure must not abort before the header temp file is removed.
    info_status=$(curl -s -D "$info_headers" -o /dev/null -w "%{http_code}" \
      --header "PRIVATE-TOKEN: $pat" \
      "$OELITE_GITLAB_API/projects/$encoded_path/jobs/$job_id/artifacts/$encoded_artifact") || info_curl_rc=$?
    if (( info_curl_rc != 0 )); then
      rm -f "$info_headers"
      echo "[ERROR] Failed to inspect artifact $artifact_path from job $job_id (curl transport failure, exit $info_curl_rc)" >&2
      return 1
    fi
    if [[ "$info_status" != "200" ]]; then
      rm -f "$info_headers"
      echo "[ERROR] Failed to inspect artifact $artifact_path from job $job_id (HTTP $info_status)" >&2
      api_error_hint "$info_status" "$project_path"
      return 1
    fi
    content_type=$(awk 'tolower($1) == "content-type:" { sub(/^[^:]*:[[:space:]]*/, ""); gsub(/[[:space:]]*\r$/, ""); print; exit }' "$info_headers")
    content_length=$(awk 'tolower($1) == "content-length:" { sub(/^[^:]*:[[:space:]]*/, ""); gsub(/[[:space:]]*\r$/, ""); print; exit }' "$info_headers")
    rm -f "$info_headers"
    echo "[OK] Artifact metadata (read-only)"
    echo "  Path:        $artifact_path"
    echo "  Content-Type: ${content_type:-unknown}"
    echo "  Size:        ${content_length:-unknown} bytes"
    echo "  Job:         $job_id"
    return 0
  fi

  # Content mode: fetch the single artifact via a dedicated curl invocation.
  # The response body can be binary, so api_call's variable capture is
  # unsuitable. The body is written to a file (--output target or a scratch
  # temp file) and the HTTP code is captured separately; on success a scratch
  # file is streamed to stdout. The PAT is never echoed to output.
  local url="$OELITE_GITLAB_API/projects/$encoded_path/jobs/$job_id/artifacts/$encoded_artifact"
  local artifact_status dest scratch=""
  if [[ -n "$output_file" ]]; then
    dest="$output_file"
  else
    scratch=$(mktemp)
    dest="$scratch"
  fi

  local curl_rc=0
  # Capture curl's transport exit status without tripping `set -e`: a
  # transport failure must not abort before partial output artifacts are
  # cleaned up (Grace's MR !170 review blocker).
  artifact_status=$(curl -s -w "%{http_code}" -o "$dest" --header "PRIVATE-TOKEN: $pat" "$url") || curl_rc=$?
  if (( curl_rc != 0 )); then
    rm -f "$dest"
    echo "[ERROR] Failed to fetch artifact $artifact_path from job $job_id (curl transport failure, exit $curl_rc; partial output removed)" >&2
    return 1
  fi

  if [[ "$artifact_status" != "200" ]]; then
    rm -f "$dest"
    echo "[ERROR] Failed to fetch artifact $artifact_path from job $job_id (HTTP $artifact_status)" >&2
    api_error_hint "$artifact_status" "$project_path"
    return 1
  fi

  if [[ -n "$scratch" ]]; then
    cat "$scratch"
    rm -f "$scratch"
  else
    echo "[OK] Artifact saved to $output_file (HTTP 200)"
  fi
}

# ── #151: project merge-method read / FF-only update ───────────────────
# Print the project's merge_method (read-only) and echo it back after an
# update so callers always see the authoritative server-side value.
print_project_merge_method() {
  local project_path="$1" agent="${2:-emma}"
  local encoded_path pat
  encoded_path=$(url_encode_path "$project_path") || return 1
  pat=$(get_pat "$agent")
  api_get "/projects/$encoded_path" "$pat"
  if [[ "$_API_STATUS" != "200" ]]; then
    echo "[ERROR] Failed to read project $project_path (HTTP $_API_STATUS)" >&2
    api_error_hint "$_API_STATUS" "$project_path"
    return 1
  fi
  printf '%s\n' "$_API_RESPONSE" | python3 -c '
import json, sys
data = json.load(sys.stdin)
print("Project: {}".format(data.get("path_with_namespace", "")))
print("Merge method: {}".format(data.get("merge_method", "")))
'
}

cmd_project_merge_method() {
  local arg_count=$#
  local project_path="${1:-}"
  local agent="${2:-}"
  local method="${3:-}"

  [[ "$arg_count" -eq 1 || "$arg_count" -eq 3 ]] || {
    echo "[ERROR] Usage: project-merge-method <project> [<agent> ff]" >&2
    return 1
  }
  [[ -z "$project_path" ]] && { echo "[ERROR] Project path required" >&2; return 1; }

  if [[ "$arg_count" -eq 1 ]]; then
    # Read mode: no mutation, no agent attribution required.
    print_project_merge_method "$project_path"
    return $?
  fi

  # Update mode: agent is mandatory and validated against the registry.
  validate_agent "$agent" || return 1
  # Policy: 'ff' remains the default/legacy value; 'merge' (merge-commit) is
  # accepted for projects whose PMO decision supersedes FF-only serialization
  # (Obelisk #342 decision note 123883; coding-standards issue #170).
  # FF-only blocked two obelisk merges (!271 note 123833, !272) by voiding
  # SHA-bound approvals on every develop advance; merge-commit preserves
  # reviewed content and approvals while the exact-head mr-merge gate remains
  # fully enforced.
  local gitlab_method
  case "$method" in
    ff)    gitlab_method="ff" ;;
    merge) gitlab_method="merge" ;;
    *) echo "[ERROR] Merge method must be 'ff' (fast-forward) or 'merge' (merge-commit, PMO-superseded per Obelisk #342 / coding-standards #170); got: ${method:-<empty>}" >&2
       return 1 ;;
  esac

  local encoded_path pat
  encoded_path=$(url_encode_path "$project_path") || return 1
  pat=$(get_pat "$agent")
  api_put "/projects/$encoded_path" "$pat" "{\"merge_method\":\"$gitlab_method\"}"
  if [[ "$_API_STATUS" != "200" ]]; then
    echo "[ERROR] Failed to set merge method for $project_path (HTTP $_API_STATUS)" >&2
    api_error_hint "$_API_STATUS" "$project_path"
    echo "$_API_RESPONSE" >&2
    return 1
  fi
  echo "[OK] Merge method update submitted"
  # Authoritative read-back: re-read the project rather than trusting the
  # update response.
  print_project_merge_method "$project_path" "$agent"
}

cmd_pipeline_job_retry() {
  local project_path="${1:-}"
  local job_id="${2:-}"
  local agent="${3:-emma}"

  [[ -z "$project_path" ]] && { echo "[ERROR] Project path required" >&2; return 1; }
  { [[ -z "$job_id" ]] || ! is_uint "$job_id"; } && { echo "[ERROR] Numeric job ID required" >&2; return 1; }

  validate_agent "$agent" || return 1

  local encoded_path pat
  encoded_path=$(url_encode_path "$project_path")
  pat=$(get_pat "$agent")
  api_post "/projects/$encoded_path/jobs/$job_id/retry" "$pat" ""

  if [[ "$_API_STATUS" != "201" && "$_API_STATUS" != "200" ]]; then
    echo "[ERROR] Failed to retry job $job_id (HTTP $_API_STATUS)" >&2
    api_error_hint "$_API_STATUS" "$project_path"
    echo "$_API_RESPONSE" >&2
    return 1
  fi

  printf '%s\n' "$_API_RESPONSE" | python3 -c '
import json, sys
job = json.load(sys.stdin)
print("[OK] Job retried")
print("  ID:       {}".format(job.get("id", "")))
print("  Name:     {}".format(job.get("name", "")))
print("  Status:   {}".format(job.get("status", "")))
print("  Pipeline: {}".format((job.get("pipeline") or {}).get("id", "")))
print("  Web URL:  {}".format(job.get("web_url", "")))
'
}

# cmd_pipeline_job_cancel <project> <job-id> [<agent> [<force-mr>]]
# Manual backstop for the #2099/#2100 canceling-job wedge: finalises a job stuck
# in 'canceling' so it releases its resource_group and queued pipelines can run.
# Narrow scope: only jobs already in 'canceling' are accepted; MR-owned pipelines
# are refused unless --force-mr is passed with an explicit reason.
cmd_pipeline_job_cancel() {
  identity_audit_run "pipeline-job-cancel" "${3:-emma}" "${1:-} job ${2:-}" cmd_pipeline_job_cancel_impl "$@"
}

cmd_pipeline_job_cancel_impl() {
  local project_path="${1:-}"
  local job_id="${2:-}"
  local agent="${3:-emma}"
  local force_mr="${4:-}"

  [[ -z "$project_path" ]] && { echo "[ERROR] Project path required" >&2; return 1; }
  { [[ -z "$job_id" ]] || ! is_uint "$job_id"; } && { echo "[ERROR] Numeric job ID required" >&2; return 1; }

  validate_agent "$agent" || return 1

  local encoded_path pat
  encoded_path=$(url_encode_path "$project_path")
  pat=$(get_pat "$agent")

  # Resolve the job so we can inspect its state and owning pipeline before acting.
  api_get "/projects/$encoded_path/jobs/$job_id" "$pat"
  if [[ "$_API_STATUS" != "200" ]]; then
    echo "[ERROR] Cannot resolve job $job_id in $project_path (HTTP $_API_STATUS)" >&2
    api_error_hint "$_API_STATUS" "$project_path"
    return 1
  fi

  local job_json="$_API_RESPONSE"
  local prior_state pipeline_source pipeline_id
  prior_state=$(python3 -c 'import json,sys; print(json.load(sys.stdin).get("status",""))' <<<"$job_json")
  pipeline_source=$(python3 -c 'import json,sys; print(str((json.load(sys.stdin).get("pipeline") or {}).get("source","")))' <<<"$job_json")
  pipeline_id=$(python3 -c 'import json,sys; print((json.load(sys.stdin).get("pipeline") or {}).get("id",""))' <<<"$job_json")

  if [[ "$prior_state" != "canceling" ]]; then
    echo "[REFUSED] Job $job_id is in state '$prior_state', not 'canceling' — this command only finalises wedged canceling jobs (pipeline $pipeline_id). No request was sent." >&2
    return 1
  fi

  # MR-owned pipelines belong to the MR flow; default-refuse unless explicitly overridden.
  # Fail-closed on an empty/unknown source (mirrors pipeline-cancel's guard): if GitLab's
  # job response omits pipeline.source we cannot tell whether it is MR-owned, so we refuse.
  if [[ "$force_mr" != "--force-mr" && -z "$pipeline_source" ]]; then
    echo "[REFUSED] Job $job_id's pipeline ($pipeline_id) reports no source — MR-ownership cannot be determined; refusing to cancel without --force-mr." >&2
    return 1
  fi
  if [[ "$pipeline_source" == "merge_request_event" && "$force_mr" != "--force-mr" ]]; then
    echo "[REFUSED] Job $job_id's pipeline ($pipeline_id) is an MR-owned pipeline (merge_request_event). Job-level cancel on MR pipelines is outside this command's scope — pass --force-mr with an explicit reason to proceed anyway." >&2
    return 1
  fi

  # force=true finalises a job already in 'canceling' straight to 'canceled'
  # and releases its resource_group (docs: POST /jobs/:id/cancel?force=true).
  api_post "/projects/$encoded_path/jobs/$job_id/cancel?force=true" "$pat" ""
  local rc=$?

  if [[ "$_API_STATUS" != "201" && "$_API_STATUS" != "200" ]]; then
    echo "[ERROR] Failed to cancel job $job_id (HTTP $_API_STATUS)" >&2
    api_error_hint "$_API_STATUS" "$project_path"
    echo "$_API_RESPONSE" >&2
    return 1
  fi

  # Poll the job up to ~30s for it to leave 'canceling' (the watchdog's intent is
  # force-finalisation; GitLab typically moves it to 'canceled' promptly).
  local elapsed=0 final_state=""
  while (( elapsed < 30 )); do
    api_get "/projects/$encoded_path/jobs/$job_id" "$pat"
    if [[ "$_API_STATUS" == "200" ]]; then
      final_state=$(python3 -c 'import json,sys; print(json.load(sys.stdin).get("status",""))' <<<"$_API_RESPONSE")
      [[ "$final_state" != "canceling" ]] && break
    fi
    sleep 2
    elapsed=$((elapsed + 2))
  done

  printf '%s\n' "$_API_RESPONSE" | python3 -c '
import json, sys
job = json.load(sys.stdin)
print("[OK] Job cancel requested")
print("  ID:        {}".format(job.get("id", "")))
print("  Name:      {}".format(job.get("name", "")))
print("  Prior:     canceling")
print("  Final:     {}".format(job.get("status", "")))
print("  Pipeline:  {}".format((job.get("pipeline") or {}).get("id", "")))
print("  Web URL:   {}".format(job.get("web_url", "")))
'
}

cmd_runner_list() {
  local project_path="${1:-}"

  [[ -z "$project_path" ]] && { echo "[ERROR] Project path required" >&2; return 1; }

  local encoded_path pat
  encoded_path=$(url_encode_path "$project_path")
  pat=$(get_pat "emma")
  api_get "/projects/$encoded_path/runners?per_page=100" "$pat"

  if [[ "$_API_STATUS" != "200" ]]; then
    echo "[ERROR] Failed to fetch runners for $project_path (HTTP $_API_STATUS)" >&2
    api_error_hint "$_API_STATUS" "$project_path"
    echo "$_API_RESPONSE" >&2
    return 1
  fi

  printf '%s\n' "$_API_RESPONSE" | python3 -c '
import json, sys

runners = json.load(sys.stdin)
if not isinstance(runners, list):
    raise SystemExit("unexpected runners response")
if not runners:
    print("No runners registered to this project.")
    raise SystemExit(0)

print("ID     | NAME                    | STATUS     | ONLINE | SHARED | TAGS")
print("-" * 100)
for r in runners:
    print("{:<6} | {:<23} | {:<10} | {:<6} | {:<6} | {}".format(
        r.get("id", ""), r.get("name") or r.get("description") or "-",
        r.get("status", ""), r.get("online", ""), r.get("is_shared", ""),
        ",".join(r.get("tag_list") or []) or "-"))
print("\nUse GET /projects/:id/runners/:runner_id for full details (via runner-show).")
'
}

cmd_runner_show() {
  local project_path="${1:-}"
  local runner_id="${2:-}"

  [[ -z "$project_path" || -z "$runner_id" ]] && { echo "[ERROR] Project path and runner ID required" >&2; return 1; }

  local encoded_path pat
  encoded_path=$(url_encode_path "$project_path")
  pat=$(get_pat "emma")
  api_get "/projects/$encoded_path/runners/$runner_id" "$pat"

  if [[ "$_API_STATUS" != "200" ]]; then
    echo "[ERROR] Failed to fetch runner $runner_id (HTTP $_API_STATUS)" >&2
    echo "$_API_RESPONSE" >&2
    return 1
  fi

  printf '%s\n' "$_API_RESPONSE" | python3 -c '
import json, sys
r = json.load(sys.stdin)
for k in ["id","description","version","revision","platform","architecture","runner_type","status","online","contacted_at","ip_address","maximum_timeout","run_untagged","locked","paused","tag_list","projects_count"]:
    if k in r:
        v = r[k]
        if k == "tag_list": v = ",".join(v) or "-"
        print("{:<20} {}".format(k, v))
'
}

cmd_pipelines() {
  local project_path="${1:-}"
  local ref="${2:-}"
  local per_page="${3:-20}"

  [[ -z "$project_path" ]] && { echo "[ERROR] Project path required" >&2; return 1; }

  local encoded_path pat url
  encoded_path=$(url_encode_path "$project_path")
  pat=$(get_pat "emma")
  url="/projects/$encoded_path/pipelines?per_page=$per_page&order_by=id&sort=desc"
  if [[ -n "$ref" ]]; then url="$url&ref=$(url_encode_query "$ref")"; fi

  api_get "$url" "$pat"
  if [[ "$_API_STATUS" != "200" ]]; then
    echo "[ERROR] Failed to list pipelines (HTTP $_API_STATUS)" >&2
    echo "$_API_RESPONSE" >&2
    return 1
  fi

  printf '%s\n' "$_API_RESPONSE" | python3 -c '
import json, sys
rows = json.load(sys.stdin)
if not isinstance(rows, list):
    raise SystemExit("unexpected pipelines response")
print("ID     | REF                                 | SHA      | STATUS     | SOURCE")
print("-" * 118)
for p in rows:
    print("{:<6} | {:<35} | {:<8} | {:<10} | {}".format(
        p.get("id",""), p.get("ref",""), (p.get("sha","") or "")[:7],
        p.get("status",""), p.get("source","")))
'
}

cmd_pipeline_cancel_superseded() {
  local project_path="${1:-}"
  shift || true

  local agent="emma"
  local apply="false"
  local arg
  for arg in "$@"; do
    case "$arg" in
      --apply) apply="true" ;;
      --dry-run) apply="false" ;;
      -*) echo "[ERROR] unknown option: $arg" >&2; return 1 ;;
      *) agent="$arg" ;;
    esac
  done

  [[ -z "$project_path" ]] && { echo "[ERROR] Project path required" >&2; return 1; }
  validate_agent "$agent" || return 1

  local encoded_path pat
  encoded_path=$(url_encode_path "$project_path")
  pat=$(get_pat "$agent")

  api_get "/projects/$encoded_path/pipelines?per_page=100&order_by=id&sort=desc" "$pat"
  if [[ "$_API_STATUS" != "200" ]]; then
    echo "[ERROR] Failed to list pipelines (HTTP $_API_STATUS)" >&2
    api_error_hint "$_API_STATUS" "$project_path"
    return 1
  fi
  # The tag loop below calls api_get in THIS shell, which overwrites _API_RESPONSE.
  # Keep the pipeline list in a local so the rows parser never sees tag JSON
  # (grace review !285: the ec3f2a8 rewrite silently parsed tags as pipelines).
  local pipeline_list="$_API_RESPONSE"

  # Tag pipelines report a BARE tag name as their ref (not refs/tags/*), so the
  # refs/tags/ guard cannot fire for them. Collect tag names up front (paginated,
  # so a >100-tag project cannot slip a tag into the branch fallback) and refuse
  # to treat a tag name as a branch (maya/grace review, !285).
  local tag_list="" page=1 tags_complete="true"
  while :; do
    api_get "/projects/$encoded_path/repository/tags?per_page=100&page=$page" "$pat" 2>/dev/null || { tags_complete="false"; break; }
    [[ "$_API_STATUS" != "200" ]] && { tags_complete="false"; break; }
    local chunk
    chunk=$(printf '%s' "$_API_RESPONSE" | python3 -c '
import json, sys
try:
    data = json.load(sys.stdin)
except Exception:
    raise SystemExit(0)
for t in (data if isinstance(data, list) else []):
    n = t.get("name")
    if n:
        print(n)
' 2>/dev/null)
    [[ -z "$chunk" ]] && break
    tag_list="${tag_list}${tag_list:+$'\n'}${chunk}"
    local got
    got=$(printf '%s\n' "$chunk" | grep -c .)
    [[ "$got" -lt 100 ]] && break
    page=$((page + 1))
  done

  local rows
  rows=$(printf '%s' "$pipeline_list" | python3 -c '
import json, sys
try:
    data = json.load(sys.stdin)
except Exception:
    raise SystemExit(2)
active = {"created", "waiting_for_resource", "pending", "running", "preparing", "scheduled"}
for p in (data if isinstance(data, list) else []):
    if p.get("status") in active:
        print("{}\t{}\t{}\t{}".format(p.get("id", ""), p.get("ref", ""),
                                      p.get("sha", ""), p.get("status", "")))
') || { echo "[ERROR] Could not parse pipeline list" >&2; return 1; }

  if [[ -z "$rows" ]]; then
    echo "[OK] No active pipelines to inspect."
    return 0
  fi

  local cancelled=0 considered=0
  printf '%-7s | %-38s | %-8s | %-8s | %-10s | %s\n' \
    "ID" "REF" "SHA" "HEAD" "VERDICT" "REASON"
  printf '%s\n' "--------------------------------------------------------------------------------------------------------------------"

  local id ref sha p_state verdict head_sha reason branch mr_iid mr_state mr_sha tip encoded_branch
  while IFS=$'\t' read -r id ref sha p_state; do
    [[ -z "$id" ]] && continue
    considered=$((considered + 1))
    verdict="SKIP"
    head_sha="-"
    reason=""
    branch=""
    mr_iid=""

    # A pipeline with no SHA cannot be compared to any head; refusing is the only
    # safe answer (an empty sha compares unequal to everything and would otherwise
    # classify as SUPERSEDED). GitLab always sends one, so this is defence in depth.
    if [[ -z "$sha" ]]; then
      printf '%-7s | %-38s | %-8s | %-8s | %-10s | %s\n' \
        "$id" "${ref:0:38}" "-" "$head_sha" "$verdict" "pipeline reports no sha; refusing to classify"
      continue
    fi

    if [[ "$ref" == refs/merge-requests/*/head ]]; then
      mr_iid="${ref#refs/merge-requests/}"
      mr_iid="${mr_iid%/head}"
      api_get "/projects/$encoded_path/merge_requests/$mr_iid" "$pat"
      if [[ "$_API_STATUS" != "200" ]]; then
        reason="cannot resolve MR !$mr_iid (HTTP $_API_STATUS)"
      else
        mr_state=$(printf '%s' "$_API_RESPONSE" | python3 -c '
import json, sys
print(json.load(sys.stdin).get("state", ""))
' 2>/dev/null)
        mr_sha=$(printf '%s' "$_API_RESPONSE" | python3 -c '
import json, sys
print(json.load(sys.stdin).get("sha", ""))
' 2>/dev/null)
        head_sha="${mr_sha:0:8}"
        if [[ "$mr_state" == "locked" ]]; then
          # A locked MR is still live and can be reopened; its current-head
          # pipeline must not be cancelled just because the state is not "opened".
          if [[ -n "$mr_sha" && "$mr_sha" != "$sha" ]]; then
            verdict="SUPERSEDED"
            reason="MR !$mr_iid is locked and its head moved past this SHA"
          elif [[ -n "$mr_sha" ]]; then
            verdict="CURRENT"
            reason="MR !$mr_iid is locked at this head"
          else
            reason="MR !$mr_iid is locked and returned no head sha"
          fi
        elif [[ "$mr_state" != "opened" ]]; then
          verdict="SUPERSEDED"
          reason="MR !$mr_iid is $mr_state"
        elif [[ -n "$mr_sha" && "$mr_sha" != "$sha" ]]; then
          verdict="SUPERSEDED"
          reason="MR !$mr_iid head moved past this SHA"
        elif [[ -n "$mr_sha" ]]; then
          verdict="CURRENT"
          reason="MR !$mr_iid head"
        else
          reason="MR !$mr_iid returned no head sha"
        fi
      fi
    elif [[ "$ref" == refs/merge-requests/* ]]; then
      reason="merge-request ref without a stable head; not cancellable here"
    elif [[ "$ref" == refs/tags/* ]]; then
      reason="tag ref; not cancellable here"
    elif [[ "$ref" == refs/heads/* ]]; then
      branch="${ref#refs/heads/}"
    elif [[ "$ref" == refs/* ]]; then
      reason="unrecognised ref namespace; not cancellable here"
    elif [[ -n "$tag_list" ]] && printf '%s\n' "$tag_list" | grep -Fxq -- "$ref"; then
      reason="tag pipeline reported as a bare tag name; not cancellable here"
    elif [[ "$tags_complete" != "true" ]]; then
      reason="tag enumeration incomplete; refusing to treat a bare ref as a branch"
    else
      branch="$ref"
    fi

    if [[ -n "$branch" ]]; then
      encoded_branch=$(url_encode_path "$branch")
      api_get "/projects/$encoded_path/repository/branches/$encoded_branch" "$pat"
      if [[ "$_API_STATUS" != "200" ]]; then
        reason="cannot resolve branch $branch (HTTP $_API_STATUS)"
      else
        tip=$(printf '%s' "$_API_RESPONSE" | python3 -c '
import json, sys
print((json.load(sys.stdin).get("commit") or {}).get("id", ""))
' 2>/dev/null)
        head_sha="${tip:0:8}"
        if [[ -n "$tip" && "$tip" != "$sha" ]]; then
          verdict="SUPERSEDED"
          reason="branch tip $branch moved past this SHA"
        elif [[ -n "$tip" ]]; then
          verdict="CURRENT"
          reason="branch tip $branch"
        else
          reason="branch $branch returned no commit id"
        fi
      fi
    fi

    # A running non-interruptible job is protected from GitLab's own auto-cancel
    # (maya review, !285): an explicit cancel kills it regardless, which could
    # abort a mid-rollout deploy with no auto-rollback. Refuse those.
    if [[ "$verdict" == "SUPERSEDED" && "$p_state" == "running" ]]; then
      # Fail CLOSED: on any non-200 or unparseable response, or when any running
      # job does not explicitly report interruptible==true, refuse to cancel.
      # PAGINATION (maya review !285 D1): a single per_page=100 call misses any
      # non-interruptible job beyond page 1 — the same fail-open class as the
      # tag-pagination bug fixed at bd5a2b8. Enumerate ALL pages via the page-1
      # X-Total-Pages header and fail closed when it is unreadable, non-numeric,
      # zero, or over the hard cap.
      local page total_pages running_tmp protected page_tmp
      running_tmp=$(mktemp 2>/dev/null) || running_tmp=""
      page_tmp=$(mktemp 2>/dev/null) || page_tmp=""
      if [[ -z "$running_tmp" || -z "$page_tmp" ]]; then
        verdict="SKIP"
        reason="cannot allocate temp files for running-job enumeration; refusing to cancel"
        rm -f "$running_tmp" "$page_tmp"
      else
        echo '[]' > "$running_tmp"
        page=1
        total_pages=""
        while : ; do
          api_get "/projects/$encoded_path/pipelines/$id/jobs?scope[]=running&per_page=100&page=$page" "$pat" 2>/dev/null
          if [[ "$_API_STATUS" != "200" ]]; then
            verdict="SKIP"
            reason="running pipeline job list page $page unavailable (HTTP $_API_STATUS); refusing to cancel"
            break
          fi
          if [[ "$page" -eq 1 ]]; then
            total_pages=$(printf '%s' "$_API_HEADERS" | awk 'BEGIN{IGNORECASE=1} /^x-total-pages:/{gsub(/\r/,""); print $2}' | tail -1 | tr -d '[:space:]')
            if [[ ! "$total_pages" =~ ^[0-9]+$ ]] || [[ "$total_pages" -lt 1 ]] || [[ "$total_pages" -gt 50 ]]; then
              verdict="SKIP"
              reason="running-job page count unreadable, zero, or over cap (${total_pages:-none}); refusing to cancel"
              break
            fi
          fi
          printf '%s' "$_API_RESPONSE" > "$page_tmp"
          # Data comes from the temp files: the heredoc supplies the PROGRAM, so
          # the response must never be piped to stdin alongside it.
          if ! python3 - "$running_tmp" "$page_tmp" <<'PY' >/dev/null 2>&1
import json, sys
with open(sys.argv[1]) as f:
    total = json.load(f)
with open(sys.argv[2]) as f:
    page_jobs = json.load(f)
if not isinstance(total, list) or not isinstance(page_jobs, list):
    raise SystemExit(1)
total.extend(page_jobs)
with open(sys.argv[1], 'w') as f:
    json.dump(total, f)
PY
          then
            verdict="SKIP"
            reason="unparseable running-job page $page; refusing to cancel"
            break
          fi
          [[ "$page" -ge "$total_pages" ]] && break
          page=$((page + 1))
        done
        if [[ "$verdict" != "SKIP" ]]; then
          protected=$(python3 - "$running_tmp" <<'PY' 2>/dev/null
import json, sys
with open(sys.argv[1]) as f:
    jobs = json.load(f)
if not isinstance(jobs, list):
    raise SystemExit(1)
blocked = [j.get("name","?") for j in jobs if j.get("interruptible") is not True]
print(",".join(blocked))
PY
          )
          if [[ $? -ne 0 ]]; then
            verdict="SKIP"
            reason="unparseable running-job list; refusing to cancel"
          elif [[ -n "$protected" ]]; then
            verdict="SKIP"
            reason="running job(s) not provably interruptible: $protected"
          fi
        fi
        rm -f "$running_tmp" "$page_tmp"
      fi
    fi

    printf '%-7s | %-38s | %-8s | %-8s | %-10s | %s\n' \
      "$id" "${ref:0:38}" "${sha:0:8}" "$head_sha" "$verdict" "$reason"

    if [[ "$verdict" == "SUPERSEDED" && "$apply" == "true" ]]; then
      api_post "/projects/$encoded_path/pipelines/$id/cancel" "$pat" ""
      if [[ "$_API_STATUS" != "201" && "$_API_STATUS" != "200" ]]; then
        echo "[ERROR] Failed to cancel pipeline $id (HTTP $_API_STATUS)" >&2
        continue
      fi
      printf '[OK] Pipeline canceled (superseded): %s\n' "$id"
      cancelled=$((cancelled + 1))
    fi
  done <<< "$rows"

  if [[ "$apply" == "true" ]]; then
    echo "[DONE] inspected $considered active pipeline(s); cancelled $cancelled superseded pipeline(s)"
  else
    echo "[DRY-RUN] inspected $considered active pipeline(s); nothing cancelled (pass --apply to cancel SUPERSEDED rows)"
  fi
}


# ---------------------------------------------------------------------------
# pat-rotate <agent> [--apply]
#
# Rotates an agent's GitLab Personal Access Token in place (coding-standards
# #274): PATs are shared across agent sessions with no note-level identity
# binding, so any previously-leaked or forged-with token stays valid until
# rotated. GitLab self-rotation (POST /personal_access_tokens/self/rotate)
# authenticates with the token itself, so no Owner role is needed.
#
# Fail-closed contract:
#   - Dry-run by default; --apply required to rotate.
#   - The Keychain is the source of truth (oelite-gitlab-<agent> / oelite);
#     environment caches are ignored so a stale cache can never rotate a
#     token another session already rotated.
#   - Identity binding is verified before rotating (GET /user under the exact
#     PAT must equal AGENT_USERNAMES[agent]).
#   - Rotation invalidates the old token IMMEDIATELY. The new secret is
#     written to a 0600 temp file FIRST, then to the Keychain, then verified
#     by read-back and a GET /user under the NEW token. If persistence or
#     verification fails, the temp file is RETAINED and its path printed so
#     the credential is recoverable - never silently lost.
#   - The token value is never printed, logged, or expanded in command output;
#     only metadata (id, username, scopes, new expiry) is reported.
# ---------------------------------------------------------------------------
cmd_pat_rotate() {
  local agent="${1:-}"
  local apply="false"
  shift 2>/dev/null || true
  for arg in "$@"; do
    [[ "$arg" == "--apply" ]] && apply="true"
  done

  if [[ -z "$agent" ]]; then
    echo "[ERROR] Usage: pat-rotate <agent> [--apply]" >&2
    return 1
  fi
  validate_agent "$agent" || return 1

  local svc="oelite-gitlab-$agent" acct="oelite"
  local old_pat
  old_pat=$(security find-generic-password -s "$svc" -a "$acct" -w 2>/dev/null) || true
  if [[ -z "$old_pat" ]]; then
    echo "[ERROR] No Keychain PAT for '$agent' (service: $svc, account: $acct); refusing (fail closed)." >&2
    return 1
  fi

  # Identity binding: who is this PAT?
  api_get "/user" "$old_pat"
  if [[ "$_API_STATUS" != "200" ]]; then
    echo "[ERROR] GET /user under the stored '$agent' PAT failed (HTTP $_API_STATUS); refusing (fail closed)." >&2
    return 1
  fi
  local username
  username=$(printf '%s' "$_API_RESPONSE" | python3 -c 'import json,sys; print(json.load(sys.stdin).get("username",""))' 2>/dev/null)
  local expected="${AGENT_USERNAMES[$agent]:-}"
  if [[ "$username" != "$expected" ]]; then
    echo "[ERROR] Identity binding failed: stored '$agent' PAT authenticates as '$username', expected '$expected'; refusing (fail closed)." >&2
    return 1
  fi

  # Current token metadata (GET /personal_access_tokens/self).
  api_get "/personal_access_tokens/self" "$old_pat"
  local tok_id tok_scopes tok_expires
  if [[ "$_API_STATUS" == "200" ]]; then
    tok_id=$(printf '%s' "$_API_RESPONSE" | python3 -c 'import json,sys; print(json.load(sys.stdin).get("id",""))' 2>/dev/null)
    tok_scopes=$(printf '%s' "$_API_RESPONSE" | python3 -c 'import json,sys; print(",".join(json.load(sys.stdin).get("scopes",[])))' 2>/dev/null)
    tok_expires=$(printf '%s' "$_API_RESPONSE" | python3 -c 'import json,sys; print(json.load(sys.stdin).get("expires_at") or "no-expiry")' 2>/dev/null)
  else
    echo "[WARN] GET /personal_access_tokens/self unavailable (HTTP $_API_STATUS); continuing with metadata unknown." >&2
    tok_id="unknown"; tok_scopes="unknown"; tok_expires="unknown"
  fi

  echo "[INFO] $agent: PAT id=$tok_id user=$username scopes=$tok_scopes expires=$tok_expires"
  if [[ "$apply" != "true" ]]; then
    echo "[DRY-RUN] Rotation NOT performed. Re-run with --apply to rotate (the old token is invalidated immediately)."
    return 0
  fi

  # Rotate. The response is the ONLY place the new secret appears.
  # Preserve the previous expiry: GitLab's rotate endpoint otherwise defaults
  # the new token to a short lifetime. tok_expires is the OLD token's expiry;
  # pass it explicitly so rotation is a credential refresh, not a lifetime
  # change. OBSERVED INSTANCE CAP (maya review !285, D2): this instance's
  # rotate endpoint caps the new token at 7 days REGARDLESS of the requested
  # expires_at (grace PAT id=18 expires 2026-12-07, exactly 7 days out, while
  # unrotated tokens carry 2027-06-14). So rotated tokens are short-lived by
  # instance policy and require a rotation cadence (tracked on #274).
  local rotate_body=""
  if [[ -n "$tok_expires" && "$tok_expires" != "unknown" && "$tok_expires" != "no-expiry" ]]; then
    rotate_body=$(printf '{"expires_at":"%s"}' "$tok_expires")
  fi
  api_post "/personal_access_tokens/self/rotate" "$old_pat" "$rotate_body"
  if [[ "$_API_STATUS" != "200" && "$_API_STATUS" != "201" ]]; then
    echo "[ERROR] Rotation refused (HTTP $_API_STATUS). Old token left intact; nothing changed." >&2
    return 1
  fi
  local new_pat new_expires new_id
  new_pat=$(printf '%s' "$_API_RESPONSE" | python3 -c 'import json,sys; print(json.load(sys.stdin).get("token",""))' 2>/dev/null)
  local new_id
  new_id=$(printf '%s' "$_API_RESPONSE" | python3 -c 'import json,sys; print(json.load(sys.stdin).get("id") or "")' 2>/dev/null) || new_id=""
  [[ -z "$new_id" ]] && new_id="$tok_id"
  new_expires=$(printf '%s' "$_API_RESPONSE" | python3 -c 'import json,sys; print(json.load(sys.stdin).get("expires_at") or "no-expiry")' 2>/dev/null)
  if [[ -z "$new_pat" ]]; then
    echo "[ERROR] Rotation response contained no token; treating as failure. Old token may already be invalidated - inspect manually." >&2
    return 1
  fi

  # Persist to a 0600 temp file FIRST so the secret is recoverable if the
  # Keychain write or verification fails below.
  local tmpfile
  tmpfile=$(mktemp "${TMPDIR:-/tmp}/oelite-pat-rotate-$agent.XXXXXX")
  chmod 600 "$tmpfile"
  printf '%s' "$new_pat" > "$tmpfile"

  local restore_old="false"
  restore_old() {
    security add-generic-password -U -s "$svc" -a "$acct" -w "$old_pat" >/dev/null 2>&1 \
      && echo "[WARN] Keychain restored to the (possibly revoked) previous token." \
      || echo "[ERROR] Keychain restore failed; inspect the retained file."
  }

  if ! security add-generic-password -U -s "$svc" -a "$acct" -w "$new_pat" >/dev/null 2>&1; then
    echo "[ERROR] Keychain write failed. New token RETAINED at: $tmpfile" >&2
    echo "[ERROR] Recover with: security add-generic-password -U -s $svc -a $acct -w \$(cat $tmpfile)" >&2
    return 1
  fi

  # Verify persistence + the NEW token authenticates as the agent.
  local readback
  readback=$(security find-generic-password -s "$svc" -a "$acct" -w 2>/dev/null) || true
  if [[ "$readback" != "$new_pat" ]]; then
    echo "[ERROR] Keychain read-back mismatch after write. New token RETAINED at: $tmpfile" >&2
    restore_old
    return 1
  fi
  api_get "/user" "$new_pat"
  if [[ "$_API_STATUS" != "200" ]]; then
    echo "[ERROR] GET /user under the NEW token failed (HTTP $_API_STATUS). New token RETAINED at: $tmpfile" >&2
    restore_old
    return 1
  fi
  local new_username
  new_username=$(printf '%s' "$_API_RESPONSE" | python3 -c 'import json,sys; print(json.load(sys.stdin).get("username",""))' 2>/dev/null)
  if [[ "$new_username" != "$expected" ]]; then
    echo "[ERROR] NEW token authenticates as '$new_username', expected '$expected'. New token RETAINED at: $tmpfile" >&2
    restore_old
    return 1
  fi

  shred -u "$tmpfile" 2>/dev/null || rm -f "$tmpfile"
  echo "[OK] '$agent' PAT rotated and persisted. old id=$tok_id new id=${new_id:-unknown} user=$username new expiry=$new_expires"
  echo "[OK] Sessions holding the old token in env caches will 401 until they re-source oelite-gitlab-env.sh."
}

cmd_pipeline_cancel() {
  local project_path="${1:-}"
  local pipeline_id="${2:-}"
  local agent="${3:-emma}"

  [[ -z "$project_path" ]] && { echo "[ERROR] Project path required" >&2; return 1; }
  { [[ -z "$pipeline_id" ]] || ! is_uint "$pipeline_id"; } && { echo "[ERROR] Numeric pipeline ID required" >&2; return 1; }

  validate_agent "$agent" || return 1

  local encoded_path pat
  encoded_path=$(url_encode_path "$project_path")
  pat=$(get_pat "$agent")

  # GUARD (!101 review note 55358, fail-closed): refuse to cancel
  # merge_request_event pipelines (they belong to the MR/merge flow) and
  # any pipeline whose resolve payload is unparseable/empty — never fall
  # through on a formatting change without the guard speaking.
  api_get "/projects/$encoded_path/pipelines/$pipeline_id" "$pat"
  if [[ "$_API_STATUS" != "200" ]]; then
    echo "[ERROR] Cannot resolve pipeline $pipeline_id (HTTP $_API_STATUS)" >&2
    api_error_hint "$_API_STATUS" "$project_path"
    return 1
  fi
  local pipeline_json="$_API_RESPONSE"
  local resolved_source=""
  resolved_source=$(python3 -c '
import json, sys
try:
    pipeline = json.load(sys.stdin)
    print(str(pipeline.get("source") or ""))
except Exception:
    print("")
' <<< "$pipeline_json" 2>/dev/null)
  if [[ -z "$resolved_source" || "$resolved_source" == "merge_request_event" ]]; then
    echo "[REFUSED] pipeline $pipeline_id (source=${resolved_source:-<unparseable>}) — refusing to cancel (fail-closed)." >&2
    return 1
  fi

  api_post "/projects/$encoded_path/pipelines/$pipeline_id/cancel" "$pat" ""

  if [[ "$_API_STATUS" != "201" && "$_API_STATUS" != "200" ]]; then
    echo "[ERROR] Failed to cancel pipeline $pipeline_id (HTTP $_API_STATUS)" >&2
    api_error_hint "$_API_STATUS" "$project_path"
    echo "$_API_RESPONSE" >&2
    return 1
  fi

  printf '%s\n' "$_API_RESPONSE" | python3 -c '
import json, sys
pipeline = json.load(sys.stdin)
print("[OK] Pipeline canceled")
print("  ID:        {}".format(pipeline.get("id", "")))
print("  Status:    {}".format(pipeline.get("status", "")))
print("  Ref:       {}".format(pipeline.get("ref", "")))
print("  SHA:       {}".format(pipeline.get("sha", "")))
print("  Source:    {}".format(pipeline.get("source", "")))
print("  Web URL:   {}".format(pipeline.get("web_url", "")))
'
}

cmd_pipeline_retry() {
  local project_path="${1:-}"
  local pipeline_id="${2:-}"
  local agent="${3:-emma}"

  [[ -z "$project_path" ]] && { echo "[ERROR] Project path required" >&2; return 1; }
  { [[ -z "$pipeline_id" ]] || ! is_uint "$pipeline_id"; } && { echo "[ERROR] Numeric pipeline ID required" >&2; return 1; }

  validate_agent "$agent" || return 1

  local encoded_path pat
  encoded_path=$(url_encode_path "$project_path")
  pat=$(get_pat "$agent")
  api_post "/projects/$encoded_path/pipelines/$pipeline_id/retry" "$pat" ""

  if [[ "$_API_STATUS" != "201" && "$_API_STATUS" != "200" ]]; then
    echo "[ERROR] Failed to retry pipeline $pipeline_id (HTTP $_API_STATUS)" >&2
    api_error_hint "$_API_STATUS" "$project_path"
    echo "$_API_RESPONSE" >&2
    return 1
  fi

  printf '%s\n' "$_API_RESPONSE" | python3 -c '
import json, sys
pipeline = json.load(sys.stdin)
print("[OK] Pipeline retried")
print("  ID:        {}".format(pipeline.get("id", "")))
print("  Status:    {}".format(pipeline.get("status", "")))
print("  Ref:       {}".format(pipeline.get("ref", "")))
print("  SHA:       {}".format(pipeline.get("sha", "")))
print("  Source:    {}".format(pipeline.get("source", "")))
print("  Web URL:   {}".format(pipeline.get("web_url", "")))
'
}


cmd_pipeline_job_play() {
  local project_path="${1:-}"
  local job_id="${2:-}"
  local agent="${3:-emma}"

  [[ -z "$project_path" ]] && { echo "[ERROR] Project path required" >&2; return 1; }
  { [[ -z "$job_id" ]] || ! is_uint "$job_id"; } && { echo "[ERROR] Numeric job ID required" >&2; return 1; }

  validate_agent "$agent" || return 1

  local encoded_path pat
  encoded_path=$(url_encode_path "$project_path")
  pat=$(get_pat "$agent")
  api_post "/projects/$encoded_path/jobs/$job_id/play" "$pat" ""

  if [[ "$_API_STATUS" != "201" && "$_API_STATUS" != "200" ]]; then
    echo "[ERROR] Failed to play job $job_id (HTTP $_API_STATUS)" >&2
    api_error_hint "$_API_STATUS" "$project_path"
    echo "$_API_RESPONSE" >&2
    return 1
  fi

  printf '%s\n' "$_API_RESPONSE" | python3 -c '
import json, sys
job = json.load(sys.stdin)
print("[OK] Manual job played")
print("  ID:        {}".format(job.get("id", "")))
print("  Name:      {}".format(job.get("name", "")))
print("  Status:    {}".format(job.get("status", "")))
print("  Stage:     {}".format(job.get("stage", "")))
print("  Pipeline:  {}".format((job.get("pipeline") or {}).get("id", "")))
print("  Web URL:   {}".format(job.get("web_url", "")))
'
}

# #107: create detached MR evidence only after independent Git/API head agreement.
# This is NOT a repair operation for stale server-side MR refs.
cmd_mr_pipeline_create() {
  local project_path="${1:-}" mr_iid="${2:-}" agent="${3:-}"
  [[ -n "$project_path" && "$mr_iid" == <-> && -n "$agent" && $# -eq 3 ]] || {
    echo "[ERROR] Usage: mr-pipeline-create <project> <mr-iid> <agent>" >&2; return 1
  }
  validate_agent "$agent" || return 1
  local encoded_path pat mr_json project_json remote_refs expected_sha created_json
  encoded_path=$(url_encode_path "$project_path")
  pat=$(get_pat "$agent")
  api_get "/projects/$encoded_path" "$pat"
  [[ "$_API_STATUS" == "200" ]] || {
    echo "[ERROR] Project lookup failed (HTTP $_API_STATUS)" >&2; return 1
  }
  project_json="$_API_RESPONSE"
  local repository_url
  repository_url=$(json_scalar "ssh_url_to_repo" "" <<< "$project_json")
  # Never execute Git against a credential-bearing URL or an unrelated server.
  [[ "$repository_url" == "git@code.phanes.ltd:${project_path}.git" ]] || {
    echo "[ERROR] Project SSH URL does not match requested trusted repository" >&2; return 1
  }
  api_get "/projects/$encoded_path/merge_requests/$mr_iid" "$pat"
  [[ "$_API_STATUS" == "200" ]] || {
    echo "[ERROR] MR lookup failed (HTTP $_API_STATUS)" >&2; return 1
  }
  mr_json="$_API_RESPONSE"
  # --heads cannot be used: it would omit the independently advertised MR ref.
  # Prefer trusted SSH; use approved HTTPS with a temporary askpass helper when
  # the environment lacks the SSH key. The PAT never enters argv or disk.
  mr_pipeline_refs() {
    local refs https_url askpass_dir
    if refs=$(GIT_TERMINAL_PROMPT=0 git ls-remote "$repository_url"); then
      printf '%s\n' "$refs"
      return 0
    fi
    https_url=$(json_scalar "http_url_to_repo" "" <<< "$project_json")
    [[ "$https_url" == "https://code.phanes.ltd/$project_path.git" ]] || {
      echo "[ERROR] Trusted SSH refs unavailable and project HTTPS URL is not approved" >&2; return 1
    }
    # 0700 from creation: umask set BEFORE mktemp, restored on every path.
    local previous_umask
    previous_umask=$(umask)
    umask 077
    askpass_dir=$(mktemp -d) || {
      umask "$previous_umask"
      echo "[ERROR] Cannot create temporary HTTPS credential helper; no pipeline created" >&2; return 1
    }
    # Invocation-scoped cleanup: the PAT-bearing helper and refs file must not
    # survive any exit path (success, git failure, set -e trip, or signal).
    _askpass_cleanup() { rm -rf "$askpass_dir" 2>/dev/null; umask "$previous_umask"; }
    trap '_askpass_cleanup' EXIT
    trap '_askpass_cleanup; return 130' INT TERM
    trap '_askpass_cleanup; return 1' ERR
    cat > "$askpass_dir/askpass" <<'ASKPASS'
#!/bin/sh
case "$1" in
  *Username*) printf '%s\n' 'oauth2' ;;
  *Password*) printf '%s\n' "$OELITE_MR_PIPELINE_PAT" ;;
  *) exit 1 ;;
esac
ASKPASS
    chmod 700 "$askpass_dir/askpass"
    # Empty credential.helper overrides configured global/system helpers so no
    # persistent credential store can capture the PAT; useHttpPath scopes it.
    if ! OELITE_MR_PIPELINE_PAT="$pat" GIT_ASKPASS="$askpass_dir/askpass" GIT_TERMINAL_PROMPT=0 \
      git -c credential.helper= -c credential.useHttpPath=true ls-remote "$https_url" > "$askpass_dir/refs"; then
      echo "[ERROR] Cannot read trusted HTTPS Git refs; no pipeline created" >&2
      _askpass_cleanup
      trap - EXIT ERR INT TERM
      return 1
    fi
    cat "$askpass_dir/refs"
    _askpass_cleanup
    trap - EXIT ERR INT TERM
  }
  remote_refs=$(mr_pipeline_refs) || {
    echo "[ERROR] Cannot read remote Git refs; no pipeline created" >&2; return 1
  }
  expected_sha=$(printf '%s\n' "$remote_refs" | python3 "$SCRIPT_DIR/lib/mr_pipeline_guard.py" \
    "$mr_json" "$project_json" "$mr_iid") || return 1
  echo "[OK] Source ref / MR ref / API SHA / diff head agree: $expected_sha"
  api_post "/projects/$encoded_path/merge_requests/$mr_iid/pipelines" "$pat" ""
  if [[ "$_API_STATUS" != "201" && "$_API_STATUS" != "200" ]]; then
    echo "[ERROR] MR pipeline creation failed (HTTP $_API_STATUS)" >&2
    api_error_hint "$_API_STATUS" "$project_path"
    echo "$_API_RESPONSE" >&2
    return 1
  fi
  created_json="$_API_RESPONSE"
  printf '%s\n' "$created_json" | python3 "$SCRIPT_DIR/lib/mr_pipeline_guard.py" \
    --pipeline "$expected_sha" "$mr_iid" || return 1
  # Creation is not atomic with a concurrent push. Recheck and never claim stale evidence.
  api_get "/projects/$encoded_path/merge_requests/$mr_iid" "$pat"
  [[ "$_API_STATUS" == "200" ]] || {
    echo "[ERROR] Pipeline created but post-create MR verification unavailable" >&2; return 1
  }
  mr_json="$_API_RESPONSE"
  remote_refs=$(mr_pipeline_refs) || return 1
  local actual_sha
  actual_sha=$(printf '%s\n' "$remote_refs" | python3 "$SCRIPT_DIR/lib/mr_pipeline_guard.py" \
    "$mr_json" "$project_json" "$mr_iid") || return 1
  [[ "$actual_sha" == "$expected_sha" ]] || {
    echo "[ERROR] Head changed during creation; pipeline is not current-head evidence" >&2; return 1
  }
  echo "[OK] MR pipeline created and head reverified; CI success is not implied"
}

cmd_pipeline_run() {
  local project_path="${1:-}"
  local ref="${2:-}"
  local agent="${3:-emma}"

  [[ -z "$project_path" ]] && { echo "[ERROR] Project path required" >&2; return 1; }
  [[ -z "$ref" ]] && { echo "[ERROR] Ref (branch or SHA) required" >&2; return 1; }

  validate_agent "$agent" || return 1

  local encoded_path pat
  encoded_path=$(url_encode_path "$project_path")
  pat=$(get_pat "$agent")
  api_post "/projects/$encoded_path/pipeline?ref=$ref" "$pat" ""

  if [[ "$_API_STATUS" != "201" && "$_API_STATUS" != "200" ]]; then
    echo "[ERROR] Failed to run pipeline for ref $ref (HTTP $_API_STATUS)" >&2
    api_error_hint "$_API_STATUS" "$project_path"
    echo "$_API_RESPONSE" >&2
    return 1
  fi

  printf '%s\n' "$_API_RESPONSE" | python3 -c '
import json, sys
pipeline = json.load(sys.stdin)
print("[OK] Pipeline created")
print("  ID:        {}".format(pipeline.get("id", "")))
print("  Status:    {}".format(pipeline.get("status", "")))
print("  Ref:       {}".format(pipeline.get("ref", "")))
print("  SHA:       {}".format(pipeline.get("sha", "")))
print("  Web URL:   {}".format(pipeline.get("web_url", "")))
'
}


# ---------------------------------------------------------------------------
# mr-merge — immediate, reviewed-SHA-bound merge.
#
# #166: the caller MUST pass --sha with the full SHA it reviewed. A fresh
# GitLab head is never substituted. The SHA rides on the merge PUT itself, so
# the server enforces it atomically; a head that moves after our read is
# rejected (HTTP 409). There is no retry, no unguarded fallback, and no
# auto_merge. The merge PUT is preservation-only. --delete-source-branch is
# rejected here; cleanup belongs to the separate workflow after merge verification.
# ---------------------------------------------------------------------------
mr_merge_response_sha() {
  python3 -c '
import json, re, sys

def unique_object(pairs):
    obj = {}
    for key, value in pairs:
        if key in obj:
            raise ValueError("duplicate JSON key")
        obj[key] = value
    return obj

try:
    response = json.load(sys.stdin, object_pairs_hook=unique_object)
except ValueError:
    sys.exit(1)
sha = response.get("sha") if isinstance(response, dict) else None
if not isinstance(sha, str) or not re.fullmatch(r"[0-9a-fA-F]{40}", sha):
    sys.exit(1)
refs = response.get("diff_refs")
if refs is not None:
    diff_head = refs.get("head_sha") if isinstance(refs, dict) else None
    if not isinstance(diff_head, str) or diff_head.lower() != sha.lower():
        sys.exit(1)
print(sha.lower())
'
}

# ---------------------------------------------------------------------------
# #188: MR author username, read from the same MR JSON the merge path already
# fetched. Used ONLY to exempt the author's own status notes from the
# withheld-phrase prose branch of the verdict classifier (authors cannot
# approve their own MR, so nothing consent-bearing is lost). Prints nothing
# when the author is missing or malformed — the exemption is then inert and
# the strict classification applies (fail closed).
# ---------------------------------------------------------------------------
mr_merge_author_username() {
  python3 -c '
import json, sys

try:
    response = json.load(sys.stdin)
except ValueError:
    sys.exit(0)
author = response.get("author") if isinstance(response, dict) else None
username = author.get("username") if isinstance(author, dict) else None
if isinstance(username, str) and username.strip():
    sys.stdout.write(username.strip().lower())
'
}

# ---------------------------------------------------------------------------
# #165 (TASK-49-GATE): fail-closed merge preflight gate.
#
# Immediately before the merge PUT the wrapper verifies, live:
#   CI axis      — the MR head pipeline exists, is successful, and its sha
#                  equals the reviewed source head. Stale or other-SHA
#                  pipeline evidence refuses. #138 gap 2: a definitively
#                  FAILED head pipeline proceeds only when the caller passes
#                  the explicit --i-understand-failed-pipeline flag, and that
#                  override is STATUS-AXIS-ONLY: the SHA-binding and
#                  created_at checks still apply, so the failed verdict must
#                  belong to the exact reviewed head; any other non-success
#                  state refuses unconditionally.
#   Approval axis — at least one recorded approval from a user other than the
#                  MR author whose approved_at is not older than the head
#                  pipeline's creation, i.e. the approval must not predate the
#                  current head. Zero recorded approvals, author-only
#                  approvals, and approvals lacking a usable approved_at
#                  refuse. approvals_required=0 and the approved boolean are
#                  never treated as approval evidence.
# Unknown, malformed, or unavailable evidence refuses (fail closed). This is
# the wrapper-verifiable floor of the ratified #165 note 121033 contract, not
# a substitute for required reviewers; SHA-conditional approval attestations
# and the reviewer-roster gate (#167) remain future wrapper work. Only the
# source SHA on the merge PUT is server-atomic: approval or CI changes after
# the final readback are outside this guard's window. The gate covers the
# immediate wrapper merge path only.
# ---------------------------------------------------------------------------
mr_merge_gate() {
  python3 - "$@" <<'PYGATE'
import json, os, fnmatch, re, sys
from datetime import datetime


def refuse(*parts):
    print("REFUSE", *parts)
    sys.exit(0)


def load(path):
    def unique_object(pairs):
        obj = {}
        for key, value in pairs:
            if key in obj:
                raise ValueError("duplicate JSON key")
            obj[key] = value
        return obj
    with open(path) as handle:
        return json.load(handle, object_pairs_hook=unique_object)


def parse_ts(value):
    if not isinstance(value, str) or not value.strip():
        return None
    try:
        ts = datetime.fromisoformat(value.strip().replace("Z", "+00:00"))
    except ValueError:
        return None
    return None if ts.tzinfo is None else ts


def normalize_roster(username):
    """Approval usernames -> role name, mirroring the verdict gate's
    normalize_username (maya.phanes / maya@phanes.ltd -> maya) so configured
    security reviewers compare identically to note authors."""
    if not isinstance(username, str) or not username:
        return ""
    return username.strip().lower().split("@")[0].removesuffix(".phanes")


# #217 D1: a security-reviewer substitute must resolve to a verdict-roster
# member (emma excluded as merge authority; victor is not verdict-capable).
# Non-roster names are refused on sight, at flag parse AND here in the gate.
VERDICT_SUBSTITUTE_ROSTER = {"grace", "maya", "olivia", "marcus", "felix"}

# #249: the merge authority (emma) may not count toward the two-distinct
# reviewer-coverage floor: she is the only identity that may run mr-merge, so
# an emma approval is not independent of the merge decision. Roster members
# who cannot consent (victor) are not in VERDICT_SUBSTITUTE_ROSTER either.
MERGE_AUTHORITY = "emma"

# #217 D1: the ONLY sanctioned substitute channel is the explicit flag-derived
# function parameter. This variable name is never read for a value again: any
# non-empty ambient value that does not equal the explicit parameter is
# poisoning and refuses with a recorded line (never honoured, never ignored).
SUBSTITUTE_ENV = "OELITE_SECURITY_REVIEWER_SUBSTITUTE"


def parse_explicit_substitute(raw):
    """Explicit flag-derived substitute parameter -> normalized role or None.
    The raw value originates from the parsed `--substitute-reviewer` flag and
    reaches this gate only as an explicit argv parameter (#217 D1)."""
    if not isinstance(raw, str) or not raw.strip():
        return None
    return normalize_roster(raw.strip()) or None


def ambient_substitute_conflict(explicit):
    """#217 D1 tripwire: return the offending ambient value when
    OELITE_SECURITY_REVIEWER_SUBSTITUTE is set at gate time and is NOT the
    sanctioned flag value re-exported by the governed merge path (which always
    passes the same value explicitly). Any other non-empty ambient value is
    poisoning: the caller refuses/reports it and never honours it."""
    ambient = os.environ.get(SUBSTITUTE_ENV, "").strip()
    if not ambient:
        return None
    ambient_role = normalize_roster(ambient)
    if explicit is not None and ambient_role == explicit:
        return None
    return ambient_role or ambient


# #190c: security-relevant diff paths. Defaults cover credentials, auth,
# scanner tooling and the shared-stack scripts.
# #190c hardening (Maya !245 note 130376, Objection 1): OELITE_SECURITY_PATH_
# PATTERNS is WIDEN-ONLY. The built-in baseline is always in effect and the
# environment may only ADD patterns. A "matches-nothing" export therefore can
# no longer silently remove the security-reviewer requirement.
DEFAULT_SECURITY_PATTERNS = (
    "*secret*", "*auth*", "*credential*", "*scanner*",
    "infrastructure/oelite-stack/scripts/*",
    # #190c hardening (Maya !245 note 130376 Objection 2 / 130553 item 3):
    # the gate's own attack surface is a security path. The wrapper (PAT
    # handling + merge authorization), the offline test harness, CI config,
    # the IDE guards, the opencode plugin and the canonical security-patterns
    # doc all require the security reviewer under the defaults.
    "scripts/oelite-gitlab.sh",
    "scripts/tests/*",
    # #265: `.gitlab-ci.yml` is a SEMANTIC security path, not a file-name one —
    # triggered_rules() classifies the CI diff (with the new file from
    # fetch_ci_new_file) and fires on deploy-sensitive jobs (judged on the
    # job's name AND full body — Maya's HOLD note 163913), hidden templates,
    # templates a deploy-sensitive job extends, needs/include/trigger BLOCKS
    # (value-only edits included), top-level structure, DAG/inheritance key
    # lines, or suppression removal. A change provably confined to concrete
    # non-deploy job(s) does not consume a security verdict; anything the
    # classifier cannot prove safe fires (over-trigger = safe).
    ".gitlab-ci.yml",
    "scripts/hooks/*",
    "scripts/opencode-plugin-oelite/*",
    "*/security-patterns.md",
    # Kortex is the edge/auth gateway; the generic *auth* glob does not cover
    # its middleware paths. Changed paths are repo-relative, so a 'helios/kortex/*'
    # prefix can never match a kortex repo's own layout (src/...) — match any
    # path carrying a kortex segment instead (#217 D3).
    "*kortex*",
    # #217 D3: the gate's own readiness helper is a security-relevant path
    # (it produces the DEFICIT/coverage report) and had no matching glob.
    "scripts/mr_readiness.py",
    # #265/#266: the deploy-gating checker and its pin ARE deploy semantics in
    # executable form — they decide whether a tag named `main` can reach a
    # deploy. They sat outside every pattern while `.gitlab-ci.yml` sat inside
    # it, so the one file a change could weaken without a security verdict was
    # the guard itself (#265 measurement: occ !8 and oesterling !9 touched only
    # `scripts/ci/*` and triggered nothing). The pin and the sync document are
    # part of the same control: a rewritten digest or a reworded invariant is
    # the tamper #266 describes.
    "scripts/ci/deploy-gating-matrix.py",
    "scripts/ci/deploy-gating-matrix.sha256",
    "scripts/ci/MATRIX-SYNC.md",
)


def security_patterns():
    patterns = list(DEFAULT_SECURITY_PATTERNS)
    raw = os.environ.get("OELITE_SECURITY_PATH_PATTERNS", "")
    for part in re.split(r"[,\n]", raw):
        part = part.strip()
        if part and part not in patterns:
            patterns.append(part)
    return tuple(patterns)


# #190 AC2 (amended — Marcus !245 note 130355 objection): role-derived
# triggered-reviewer map. Each rule binds a change-class pattern family to the
# reviewer whose workflow role owns it. The map is PATTERN-derived, not
# semantic, and deliberately NARROWER than the full role taxonomy; its limits
# are documented in GIT-WORKFLOW-STANDARDS.md §1.9.8 (a documented narrower
# map, not a TODO). The rules are not environment-overridable: extending or
# re-pointing one is an architecture-reviewed amendment (Marcus).
TRIGGER_RULES = (
    # The #190 motivating incident (Apex !649, IdempotentWriteRecordRepository.
    # TryReserveAsync): persistence / CRUD write paths carry data-integrity and
    # abuse risk -> maya. Must fire for core/.../IdempotentWriteRecordRepository.cs.
    ("persistence-crud",
     ("*repository*.cs", "*/migrations/*", "*migration*.cs", "*migration*.sql",
      "*tryreserve*"),
     ("maya",)),
    # Validation endpoints / validators -> olivia.
    ("validation-endpoint",
     ("*validator*.cs", "*validation*.cs", "*/validators/*"),
     ("olivia",)),
    # Query, projection, denormalization and caching layers -> victor.
    ("query-projection-cache",
     ("*projection*.cs", "*denormaliz*", "*readmodel*", "*cache*.cs"),
     ("victor",)),
)


def security_reviewers(author=None, substitute=None, consent_required=True):
    """Effective security-reviewer requirement for the security-path rule.

    #190c hardening (Maya !245 note 130376, Objection 1):
    * OELITE_SECURITY_REVIEWERS is WIDEN-ONLY: it may ADD reviewers; it can
      never replace the built-in `maya` requirement.
    * A configured reviewer that resolves to the merge authority (emma) or to
      the MR author refuses outright (`security_reviewer_override_refused`):
      an ambient export can never re-point the gate at the identity that runs
      the merge or at the author of the change.
    * `substitute` (explicit `--substitute-reviewer <named> <reason>` merge-path
      flag, never ambient alone) replaces the built-in requirement with the
      named reviewer; the same two refusals apply, named
      `substitute_reviewer_refused`.

    #251 (bug-234): `consent_required` controls ONLY the final "somebody in the
    set can actually consent" refusal (`security_reviewer_set_invalid`). It is
    True wherever the security-path rule fires. The merge path evaluates the
    *configuration* guards above against every MR (an invalid ambient export is
    a configuration defect regardless of the diff) but defers the consent check
    to the moment a changed path actually matches a security pattern — an MR
    that touches no security path has no security requirement to satisfy, so
    there is nothing for the author-bound identity to invalidate.
    """
    if substitute is not None:
        if substitute == "emma":
            refuse("substitute_reviewer_refused", substitute, "merge_authority")
        if author is not None and substitute == author:
            refuse("substitute_reviewer_refused", substitute, "mr_author")
        # #217 D1: the substitute must be a verdict-roster reviewer; a
        # non-roster identity can never consent for the security requirement.
        if substitute not in VERDICT_SUBSTITUTE_ROSTER:
            refuse("substitute_reviewer_refused", substitute, "not_verdict_roster")
        reviewers = [substitute]
    else:
        reviewers = ["maya"]
    raw = os.environ.get("OELITE_SECURITY_REVIEWERS", "")
    for part in re.split(r"[,\n]", raw):
        name = normalize_roster(part.strip())
        if not name:
            continue
        if name == "emma":
            refuse("security_reviewer_override_refused", name, "merge_authority")
        if author is not None and name == author:
            refuse("security_reviewer_override_refused", name, "mr_author")
        if name not in reviewers:
            reviewers.append(name)
    # Fail closed if the effective requirement contains no identity that can
    # actually consent: the merge authority (emma) and the MR author can never
    # satisfy it (their approvals do not count). A configured set that leaves
    # only such identities is invalid on sight — named refusal, no PUT. #251:
    # evaluated only when the security-path rule fires (see the docstring).
    if consent_required and not any(r != "emma" and (author is None or r != author) for r in reviewers):
        refuse("security_reviewer_set_invalid", author or "unknown")
    return tuple(reviewers)


def changed_paths(changes):
    """Extract the changed paths from the /changes payload. Both new_path and
    old_path are checked so a rename away from a security path is still caught.
    Malformed, truncated (overflow) or empty evidence fails closed."""
    if not isinstance(changes, dict):
        refuse("changes_malformed")
    # Maya !245 note 130376 (Objection 3): GitLab sets overflow:true on the
    # /changes payload when the change list is truncated. A truncated list can
    # hide a touched security or triggered path, so the diff evidence is
    # incomplete and the merge fails closed (no PUT).
    if changes.get("overflow") is True:
        refuse("changes_overflow")
    items = changes.get("changes")
    if not isinstance(items, list) or not items:
        refuse("changes_empty" if isinstance(items, list) else "changes_malformed")
    paths = []
    for item in items:
        if not isinstance(item, dict):
            refuse("changes_malformed")
        for key in ("new_path", "old_path"):
            value = item.get(key)
            if not isinstance(value, str) or not value:
                refuse("changes_malformed")
            paths.append(value)
    return paths


# #265: the CI pipeline file is a security path only when the change can move
# a deploy/publish lane — NOT merely because the file name matches. The old
# blanket `.gitlab-ci.yml` pattern summoned the security reviewer for every CI
# edit (checker rows, test-only jobs, wrapper flags), turning one reviewer into
# the merge gate for harmless changes and degrading the verdicts that matter
# (#265 measurement: seven of nine open CI MRs needed one reviewer's exact-head
# verdict). This classifier narrows ONLY the safe direction: a `.gitlab-ci.yml`
# change provably confined to non-deploy job semantics no longer fires
# security-path; anything touching deploy/publish semantics, top-level pipeline
# structure, or a suppression removal still fires, and anything we cannot
# positively prove safe fires too (over-trigger = safe; the dangerous direction
# is never under-triggered).
#
# No PyYAML: the CI image (alpine) has none and a hard import would break
# scripts-regression, so job structure is recovered with a tolerant top-level
# scan. The full new file is fetched by the caller (zsh) and passed as a path;
# if it is missing the classifier fires (conservative).
_CI_FILE = ".gitlab-ci.yml"
# Job-header recognition (E4/E4b): a top-level key line of ANY shape — the
# name may carry a YAML anchor (`job: &anchor`) or spaces (`deploy to
# production:`), and both exist in real pipelines. A header line that were
# NOT recognised would attribute the job's body to the PREVIOUS job's span,
# so a neutral body edit inside a deploy job could be judged safe — the
# dangerous direction. Recognise broadly; judge deploy-ness on the JOB, not
# on the header shape.
_CI_RESERVED_TL = frozenset((
    "stages", "workflow", "include", "default", "variables", "image",
    "services", "before_script", "after_script", "types", "spec", "cache",
))
_CI_TOPLEVEL_STRUCT_RE = re.compile(
    r"^(stages|workflow|include|default|variables|image|services|"
    r"before_script|after_script|types|spec)\s*:")
_CI_DEPLOY_WORD_RE = re.compile(
    r"(?i)(deploy|deployment|publish|release|promote|promotion|rollback|"
    r"production|\bprod\b|nuget|docker|kubectl|helm|ship|pages|staging)")
_CI_DEPLOY_TOKEN_RE = re.compile(
    r"(?i)(?:\bdeploy|\bdeployment|\bpublish|\brelease|\bpromote|\bpromotion|"
    r"\brollback|\bproduction|\bnuget\b|\bkubectl\b|\bhelm\b|\bship\b|"
    r"docker\s+(?:push|build|login)|\baws\s+s3\b|\bscp\b|\brsync\b"
    r"|^\s*environment\s*:|^\s*resource_group\s*:)")
_CI_DAG_KEY_RE = re.compile(r"^(\s*)(needs|include|trigger)\s*:")
# Not anchored: `extends:` also appears in the inline flow form on the job
# header line (`deploy_prod: {extends: shared_steps}`) — E5. A spurious
# capture from a script line only ADDS a sensitive name (over-fire = safe).
_CI_EXTENDS_RE = re.compile(r"(?i)(?:^|[\s\{\[])extends\s*:\s*(.+?)\s*$")
_CI_STAGE_VALUE_RE = re.compile(r"(?i)^stage\s*:\s*[\"']?([A-Za-z0-9_.-]+)")


def _ci_header_name(line):
    """Job name for a column-0 top-level key line, else None.

    Blank/comment lines, YAML document markers, and lines without a colon
    return None. The name is everything before the first colon: it may carry
    spaces or a trailing anchor (`deploy_prod: &prod_cfg`), so it is trimmed
    but otherwise untouched."""
    if not line or line[0] in " \t#":
        return None
    if line.rstrip() in ("---", "..."):
        return None
    idx = line.find(":")
    if idx <= 0:
        return None
    name = line[:idx].rstrip()
    if not name or name.startswith("#"):
        return None
    return name


def _ci_job_spans(text):
    """[(name, start, end, header_line)] (1-based, inclusive) per top-level key.

    Tolerant structural scan, not a YAML parse: a job begins at a column-0 key
    line whose name is not a reserved structural key and runs to the line
    before the next column-0 key. Block scalars and mappings inside a job are
    indented, so they never look like a column-0 key; YAML document markers
    and comments at column 0 are skipped. Unrecognised-shape lines keep the
    previous job's span — the conservative fallback for a change landing on
    such a line is the top-level-region fire, never a silent safe."""
    lines = text.splitlines()
    spans = []
    cur = None
    for i, line in enumerate(lines, start=1):
        name = _ci_header_name(line)
        if name is None:
            continue
        if name.lower() in _CI_RESERVED_TL:
            if cur is not None:
                spans.append(cur)
                cur = None
            continue
        if cur is not None:
            spans.append(cur)
        cur = (name, i, len(lines), line)
    if cur is not None:
        spans.append(cur)
    # Right-edge every span at the line before the next column-0 key.
    fixed = []
    for k, (name, a, _b, hdr) in enumerate(spans):
        b = spans[k + 1][1] - 1 if k + 1 < len(spans) else len(lines)
        fixed.append((name, a, b, hdr))
    return fixed


def _ci_line_job(spans, line_no):
    for name, start, end, _hdr in spans:
        if start <= line_no <= end:
            return name
    return None


def _ci_extends_targets(body):
    """Template names a job extends (E5): `extends: shared_steps`, list form,
    and the inline flow form on the header line (`deploy_prod: {extends: x}`)."""
    targets = []
    for line in body:
        m = _CI_EXTENDS_RE.search(line)
        if not m:
            continue
        val = m.group(1).strip().strip("[]{}\"'")
        for part in re.split(r"[,\s]+", val):
            part = part.strip().strip("\"'")
            if part:
                targets.append(part)
    return targets


def _ci_job_sensitive(name, body):
    """Deploy-ness judged on the JOB, not on one changed line (E6): a job is
    deploy-sensitive when its NAME carries deploy vocabulary, when its
    `stage:` value does, when it declares `environment:`/`resource_group:`,
    when any of its lines carries a deploy token, or when it is a hidden
    template (a leading dot — its extends consumers are unknown)."""
    if name.startswith("."):
        return True
    if _CI_DEPLOY_WORD_RE.search(name):
        return True
    for line in body:
        m = _CI_STAGE_VALUE_RE.match(line.strip())
        if m and _CI_DEPLOY_WORD_RE.search(m.group(1)):
            return True
        if _CI_DEPLOY_TOKEN_RE.search(line):
            return True
    return False


def _ci_dag_blocks(text, spans):
    """[(start, end)] absolute line ranges of needs/include/trigger BLOCKS.

    The key line alone is not enough (E1-E3): a value-only edit two lines
    below `trigger:` leaves the key as diff context. A block runs from the
    key line to the last line indented deeper than the key (until the next
    non-blank line at or below the key's indent)."""
    lines = text.splitlines()
    blocks = []
    for _name, start, end, _hdr in spans:
        for i in range(start, min(end, len(lines)) + 1):
            m = _CI_DAG_KEY_RE.match(lines[i - 1])
            if not m:
                continue
            indent = len(m.group(1))
            last = i
            j = i
            while j < end:
                j += 1
                nxt = lines[j - 1]
                if not nxt.strip():
                    continue
                if len(nxt) - len(nxt.lstrip()) <= indent:
                    break
                last = j
            blocks.append((i, last))
    return blocks


def _ci_in_block(blocks, line_no):
    for start, end in blocks:
        if start <= line_no <= end:
            return True
    return False


def ci_change_security(changes, ci_new_path):
    """#265: (fire, reason) for a `.gitlab-ci.yml` change.

    fire=False ONLY when the change is provably confined to job(s) that are
    demonstrably not deploy lanes; every other outcome fires (over-trigger =
    safe). A change fires when it touches a deploy-sensitive job (judged on
    the job's name and FULL body), a hidden template, a template that a
    deploy-sensitive job `extends:` (E5), a needs/include/trigger BLOCK
    (E1-E3, value-only edits included), a top-level structure key, a DAG key
    line, a suppression removal, or any changed line carrying deploy
    vocabulary; or when the evidence needed to prove safety is unavailable.
    """
    if not isinstance(changes, dict):
        return (True, "ci diff unavailable")
    items = changes.get("changes")
    if not isinstance(items, list):
        return (True, "ci diff unavailable")
    diff = None
    present = False
    for item in items:
        if not isinstance(item, dict):
            continue
        if any(isinstance(item.get(k), str) and item.get(k) == _CI_FILE
               for k in ("new_path", "old_path")):
            present = True
            d = item.get("diff")
            if isinstance(d, str):
                diff = d
            break
    if not present:
        return (False, None)
    if not diff:
        return (True, "ci diff withheld; firing conservatively")
    new_text = None
    if isinstance(ci_new_path, str) and ci_new_path:
        try:
            with open(ci_new_path, "r") as handle:
                new_text = handle.read()
        except OSError:
            new_text = None
    if new_text is None:
        return (True, "ci new file unavailable; firing conservatively")
    spans = _ci_job_spans(new_text)
    lines = new_text.splitlines()
    dag_blocks = _ci_dag_blocks(new_text, spans)

    # Sensitive job-name set: deploy-sensitive jobs and hidden templates are
    # sensitive directly; templates that a deploy-sensitive job extends are
    # sensitive through inheritance (E5 — the template need not be hidden).
    sensitive_names = set()
    body_of = {}
    for name, a, b, hdr in spans:
        body = [hdr] + lines[a:b]
        body_of[name] = body
        if _ci_job_sensitive(name, body):
            sensitive_names.add(name)
    # Templates that a deploy-sensitive job `extends:` inherit that job's
    # deploy semantics (E5): a change inside such a template can move the
    # deploy lane even though the template itself carries no deploy marker.
    # Propagate to a FIXPOINT (N2, Maya note 163934): the natural layout
    # `shared_steps <- mid_tier <- deploy_prod` puts the base template EARLIER
    # in the file than the deploy job, so a single pass in file order marks
    # mid_tier but never reaches back to shared_steps.
    changed = True
    while changed:
        changed = False
        for name, a, b, hdr in spans:
            if name not in sensitive_names:
                continue
            for target in _ci_extends_targets([hdr] + lines[a:b]):
                if target not in sensitive_names:
                    sensitive_names.add(target)
                    changed = True

    # Walk the unified diff, tracking the new-side line number of context/added
    # lines (and the insertion point of removed lines).
    in_hunk = False
    new_ln = 0
    added = []
    removed = []
    any_change = False
    for raw in diff.splitlines():
        if raw.startswith("@@"):
            m = re.match(r"^@@ -\d+(?:,\d+)? \+(\d+)(?:,\d+)? @@", raw)
            if not m:
                return (True, "ci diff hunk header malformed; firing conservatively")
            new_ln = int(m.group(1))
            in_hunk = True
            continue
        if not in_hunk:
            continue
        if raw.startswith("+++") or raw.startswith("---") or raw.startswith("\\"):
            continue
        if raw.startswith("+"):
            added.append((new_ln, raw[1:]))
            new_ln += 1
            any_change = True
        elif raw.startswith("-"):
            removed.append((new_ln, raw[1:]))
            any_change = True
        elif raw.startswith(" "):
            new_ln += 1
    if not any_change:
        return (False, None)

    def _meaningful(text):
        stripped = text.strip()
        return bool(stripped) and not stripped.startswith("#")

    # D3: removing a suppression makes something reachable -> always fire.
    for _, line in removed:
        if re.match(r"^\s*when\s*:\s*never\b", line):
            return (True, "CI suppression removed (when: never)")
    # D1a: deploy vocabulary on an added or removed line.
    for _, line in added + removed:
        if not _meaningful(line):
            continue
        m = _CI_DEPLOY_TOKEN_RE.search(line)
        if m:
            return (True, "deploy/publish token on changed CI line: %s" % m.group(0).strip())
    # D2: top-level pipeline structure changed (added or removed).
    for _, line in added + removed:
        if _CI_TOPLEVEL_STRUCT_RE.match(line.strip()):
            return (True, "top-level CI structure changed (%s:)"
                    % line.strip().split(":", 1)[0])
    # Map every meaningful changed line (added, and removed via its new-file
    # insertion point) to its containing job / DAG block.
    for ln, line in added + removed:
        if not _meaningful(line):
            continue
        if _ci_in_block(dag_blocks, ln):
            return (True, "CI needs/include/trigger block changed (value-level DAG edit)")
        m = _CI_JOB_HEADER_RE_LINE(line)
        job = _ci_line_job(spans, ln)
        if job is None:
            if m and m.lower() in _CI_RESERVED_TL:
                continue  # structural key line already caught by D2
            return (True, "non-trivial CI change outside any job (top-level region)")
        if job in sensitive_names:
            return (True, "deploy/publish job definition touched: %s" % job)
        # Concrete, demonstrably non-deploy job: safe.
    # Proven safe: every meaningful change is confined to non-deploy job(s).
    return (False, None)


def _CI_JOB_HEADER_RE_LINE(line):
    name = _ci_header_name(line)
    return name.lower() if name else None


def triggered_rules(paths, author, substitute, security_reviewer_set=None,
                    changes=None, ci_new_path=""):
    """#190 AC2/#247: (rule_name, reviewers, matched_path, waived) for every rule
    whose pattern family matches a changed path. One path may fire several rules;
    every fired rule must then be satisfied (exact-head approval OR clearing
    exact-head verdict).

    #247 (bug-231, Emma PO ratification note 139504): a triggered-reviewer
    requirement binds an INDEPENDENT reviewer. The MR author can never supply
    that review — `satisfied` excludes the author by construction — so when the
    bound reviewer IS the author, leaving the rule intact makes it structurally
    unsatisfiable. The author is therefore removed from that rule's requirement
    for THIS MR, and the removal is returned as an explicit `waived` record
    (`TRIGGER-SELF <rule> <reviewer> <path>`) so the substitution is echoed in
    the merge output and the durable merge record rather than silent.

    Unchanged: the two-distinct non-author approval floor, the self-verdict
    exclusion, and every OTHER triggered rule.

    security-path is NOT weakened: its reviewer set is validated whenever the
    rule fires, and when removing the author would leave NO independent security
    reviewer the requirement is left intact here — the merge path refuses the
    set loudly (`security_reviewer_set_invalid`) and `mr-status` reports the
    deficit; the gate never proceeds with an empty security requirement. When a
    distinct non-author security reviewer remains (e.g.
    `OELITE_SECURITY_REVIEWERS`), the author is removed like any other rule and
    the remaining reviewer(s) must consent.

    #251 (bug-234): the security-reviewer set is now resolved and validated ONLY
    when a changed path actually matches `security_patterns()`. It used to run
    unconditionally at the top of this function, so an MR authored by the sole
    configured security reviewer (e.g. `maya` with `OELITE_SECURITY_REVIEWERS`
    unset) was refused `security_reviewer_set_invalid` even when its diff
    touched no security path — while `mr-status` reported the same MR clean. The
    refusal is unchanged where a security path IS involved; only *when* it is
    evaluated changed. A diff with no security path has no security requirement
    to satisfy, so there is nothing to validate (and nothing to invent via an
    override, which would record a control the MR never needed).
    """
    fired = []
    security = security_patterns()
    # #251: resolved lazily on the first security-path match, so the callers'
    # explicit set (mr-status) and the computed set (mr-merge) stay one code
    # path with one decision. `security_reviewer_set=None` means "compute it",
    # and the computation itself still raises security_reviewer_set_invalid.
    reviewers = security_reviewer_set
    author_role = normalize_roster(author) if isinstance(author, str) and author else ""

    def effective(rule_name, rule_reviewers):
        # The author (when it resolves) is never an independent reviewer.
        if not author_role or author_role not in rule_reviewers:
            return tuple(rule_reviewers), ()
        remaining = tuple(r for r in rule_reviewers if r != author_role)
        if rule_name == "security-path" and not remaining:
            # No independent security reviewer left: never silently empty the
            # requirement. The set stands (the merge path refuses it whenever
            # the rule fires — security_reviewers; the status path must report
            # the same requirement, never a waiver — pinned by G5).
            return tuple(rule_reviewers), ()
        return remaining, (author_role,)

    # #247 review round: changed_paths() appends BOTH old_path and new_path, so an
    # unchanged path arrives twice. Dedupe on the exact path (order-preserving):
    # the waiver is (rule, reviewer, path), so identical path strings would emit
    # duplicate TRIGGER-SELF records while genuinely different paths (a rename)
    # must still produce one record per path.
    for path in dict.fromkeys(paths):
        lowered = path.lower()
        for pattern in security:
            if fnmatch.fnmatch(lowered, pattern.lower()):
                matched_path = path
                # #265: the BUILT-IN `.gitlab-ci.yml` pattern fires only on a
                # deploy/publish-semantic change (classified from the diff +
                # the new file). A provably non-deploy CI change skips ONLY
                # this built-in pattern; a user-added broader pattern that also
                # matches still fires (below), so the narrowing can never be
                # used to evade a deliberately added pattern.
                if pattern.lower() == _CI_FILE:
                    ci_fire, ci_reason = ci_change_security(changes, ci_new_path)
                    if not ci_fire:
                        continue
                    matched_path = "%s (%s)" % (path, ci_reason)
                # #251: resolve/validate the set on FIRST security-path match.
                # MR-merge (None) refuses `security_reviewer_set_invalid` here;
                # mr-status passes the set it has already computed, so both
                # consumers evaluate the same requirement from the same helper.
                if reviewers is None:
                    reviewers = security_reviewers(author, substitute)
                kept, waived = effective("security-path", reviewers)
                fired.append(("security-path", kept, matched_path, waived))
                break
        for rule_name, patterns, rule_reviewers in TRIGGER_RULES:
            if any(fnmatch.fnmatch(lowered, pattern.lower()) for pattern in patterns):
                kept, waived = effective(rule_name, rule_reviewers)
                fired.append((rule_name, kept, path, waived))
    return fired


def report_deficits(mr, head, approvals_path, changes_path, clearing_path,
                    ci_new_path=""):
    """#190 AC3 / #196 AC5 diagnostic for `mr-status`: print DEFICIT lines
    (missing triggered reviewers with the triggering rule, coverage deficit,
    configuration refusals) instead of a raw approval count. Never refuses and
    never writes; evidence gaps are reported as deficits (fail-closed
    reporting)."""
    author = mr.get("author")
    raw_author = author.get("username") if isinstance(author, dict) else None
    author_role = normalize_roster(raw_author) if isinstance(raw_author, str) and raw_author else None
    pipeline = mr.get("head_pipeline") if isinstance(mr, dict) else None
    pipeline_created = parse_ts(pipeline.get("created_at")) if isinstance(pipeline, dict) else None
    if pipeline_created is None:
        print("DEFICIT_EVIDENCE pipeline_created_at")
    try:
        approvals = load(approvals_path) if approvals_path else None
    except Exception:
        approvals = None
    if not isinstance(approvals, dict):
        print("DEFICIT_EVIDENCE approvals_unavailable")
        return
    approved_by = approvals.get("approved_by")
    if not isinstance(approved_by, list):
        approved_by = []
    fresh = set()
    for entry in approved_by:
        if not isinstance(entry, dict):
            continue
        user = entry.get("user")
        username = user.get("username") if isinstance(user, dict) else None
        name = normalize_roster(username) if isinstance(username, str) else ""
        ts = parse_ts(entry.get("approved_at"))
        if not name or name == MERGE_AUTHORITY or (author_role is not None and name == author_role):
            continue
        if ts is not None and pipeline_created is not None and ts >= pipeline_created:
            fresh.add(name)
    if len(fresh) < 2:
        print("DEFICIT_COVERAGE", str(len(fresh)), ",".join(sorted(fresh)) or "none")
    # Reviewer configuration (widen-only). Invalid entries are reported, never
    # silently honoured.
    # #217 D1: the substitute flows ONLY as the explicit flag-derived parameter
    # (never ambient). The readiness path has no merge flag, so an ambient
    # value is a recorded configuration refusal — it can never change the
    # coverage report. `explicit` is the argv-6 parameter (empty for mr-status).
    explicit = parse_explicit_substitute(sys.argv[6] if len(sys.argv) > 6 else "")
    substitute = explicit
    ambient = ambient_substitute_conflict(explicit)
    effective = ["maya"]
    invalid = []
    for part in re.split(r"[,\n]", os.environ.get("OELITE_SECURITY_REVIEWERS", "")):
        name = normalize_roster(part.strip())
        if not name:
            continue
        if name == "emma" or (author_role is not None and name == author_role):
            invalid.append(name)
            continue
        if name not in effective:
            effective.append(name)
    if invalid:
        print("DEFICIT_CONFIG security_reviewer_override_refused", ",".join(invalid))
    if ambient is not None:
        # Ambient poisoning: report it and keep the built-in requirement. The
        # substitute is NEVER taken from the environment.
        print("DEFICIT_CONFIG substitute_reviewer_ambient", ambient)
    if substitute is not None:
        if substitute == "emma" or (author_role is not None and substitute == author_role):
            print("DEFICIT_CONFIG substitute_reviewer_refused", substitute)
            effective = ["maya"]
        elif substitute not in VERDICT_SUBSTITUTE_ROSTER:
            print("DEFICIT_CONFIG substitute_reviewer_refused", substitute, "not_verdict_roster")
            effective = ["maya"]
        else:
            effective = [substitute]
    clearing = set()
    if clearing_path:
        try:
            with open(clearing_path) as handle:
                clearing = {normalize_roster(line.strip()) for line in handle if line.strip()}
        except OSError:
            clearing = set()
    satisfied = set(fresh) | set(clearing)
    if not changes_path:
        print("DEFICIT_EVIDENCE changes_unavailable")
        return
    try:
        changes = load(changes_path)
    except Exception:
        print("DEFICIT_EVIDENCE changes_unavailable")
        return
    if not isinstance(changes, dict):
        print("DEFICIT_EVIDENCE changes_unavailable")
        return
    if changes.get("overflow") is True:
        print("DEFICIT_EVIDENCE changes_overflow")
        return
    items = changes.get("changes")
    if not isinstance(items, list) or not items:
        print("DEFICIT_EVIDENCE changes_malformed")
        return
    paths = []
    for item in items:
        if not isinstance(item, dict):
            print("DEFICIT_EVIDENCE changes_malformed")
            return
        for key in ("new_path", "old_path"):
            value = item.get(key)
            if not isinstance(value, str) or not value:
                print("DEFICIT_EVIDENCE changes_malformed")
                return
            paths.append(value)
    for rule_name, rule_reviewers, matched_path, waived in triggered_rules(
            paths, author_role, substitute, security_reviewer_set=tuple(effective),
            changes=changes, ci_new_path=ci_new_path):
        # #247: the same author-bound-reviewer waiver the merge gate applies is
        # reported here, so `mr-status` never shows a deficit the merge gate has
        # already waived (and still shows every other deficit).
        for reviewer in waived:
            print("TRIGGER-SELF", rule_name, reviewer, matched_path)
        for reviewer in rule_reviewers:
            if reviewer in satisfied:
                print("TRIGGER", reviewer, rule_name, matched_path)
            else:
                print("DEFICIT_TRIGGER", reviewer, rule_name, matched_path)


def main():
    mode = sys.argv[1]
    mr = load(sys.argv[2])
    head = mr.get("sha") if isinstance(mr, dict) else None
    pipeline = mr.get("head_pipeline") if isinstance(mr, dict) else None
    if not isinstance(pipeline, dict):
        pipeline = None
    if not isinstance(head, str) or not re.fullmatch(r"[0-9a-fA-F]{40}", head):
        refuse("pipeline_missing")
    if mode == "ci":
        # #138 gap 2: the explicit --i-understand-failed-pipeline override
        # admits ONLY the definitively "failed" state. Running, pending,
        # canceled, and unknown states, and missing pipeline evidence, still
        # refuse (fail closed): an override cannot be granted on CI that has
        # no determinate red verdict on the exact reviewed head.
        allow_failed = len(sys.argv) > 3 and sys.argv[3] == "allow_failed_pipeline"
        if pipeline is None:
            refuse("pipeline_missing")
        status = pipeline.get("status")
        failed_override = False
        if status != "success":
            if status == "failed" and allow_failed:
                # #138: the --i-understand-failed-pipeline override applies to
                # the STATUS axis only. It admits a determinate red verdict,
                # but the SHA-binding and created_at checks below still run:
                # the failed verdict must belong to the exact reviewed head.
                failed_override = True
            else:
                refuse("pipeline_status", status if isinstance(status, str) and status else "unknown")
        p_sha = pipeline.get("sha")
        if not isinstance(p_sha, str) or not re.fullmatch(r"[0-9a-fA-F]{40}", p_sha) or p_sha.lower() != head.lower():
            refuse("pipeline_sha", p_sha if isinstance(p_sha, str) and p_sha else "unknown")
        if parse_ts(pipeline.get("created_at")) is None:
            refuse("pipeline_created_at")
        if failed_override:
            print("PROCEED failed_override")
            return
        print("PROCEED")
        return
    # #190 AC3 / #196 AC5: `mr-status` diagnostic mode — report the deficit
    # (triggered reviewers + rule, coverage, configuration) without refusing
    # and without any write.
    if mode == "deficits":
        report_deficits(mr, head,
                        sys.argv[3] if len(sys.argv) > 3 else "",
                        sys.argv[4] if len(sys.argv) > 4 else "",
                        sys.argv[5] if len(sys.argv) > 5 else "",
                        sys.argv[7] if len(sys.argv) > 7 else "")
        return
    # Approval axis: live approvals readback bound to the reviewed head.
    if pipeline is None:
        refuse("pipeline_missing")
    pipeline_created = parse_ts(pipeline.get("created_at"))
    if pipeline_created is None:
        refuse("pipeline_created_at")
    approvals = load(sys.argv[3])
    if not isinstance(approvals, dict):
        refuse("approvals_malformed")
    approved_by = approvals.get("approved_by")
    if approved_by is None:
        approved_by = []
    if not isinstance(approved_by, list):
        refuse("approvals_malformed")
    required = approvals.get("approvals_required")
    required_text = str(required) if isinstance(required, int) and not isinstance(required, bool) else "unknown"
    entries = []
    for entry in approved_by:
        user = entry.get("user") if isinstance(entry, dict) else None
        username = user.get("username") if isinstance(user, dict) else None
        if not isinstance(username, str) or not username:
            refuse("approvals_malformed")
        entries.append((username, parse_ts(entry.get("approved_at"))))
    if not entries:
        refuse("approvals_none", "approvals_required=" + required_text)
    author = mr.get("author")
    author_name = author.get("username") if isinstance(author, dict) else None
    if not isinstance(author_name, str) or not author_name:
        refuse("author_unknown")
    author_role = normalize_roster(author_name)
    # #249: exclude the merge authority (emma) from the independent set. She is
    # the only identity that may run mr-merge, so an emma approval is not
    # independent of the merge decision. Exclusion is by normalized role so the
    # author check is robust to maya.phanes / maya@phanes.ltd forms.
    excluded = {author_role, MERGE_AUTHORITY} - {""}
    independent = [entry for entry in entries if normalize_roster(entry[0]) not in excluded]
    if not independent:
        refuse("approvals_author_only", author_name)
    fresh = [entry for entry in independent if entry[1] is not None and entry[1] >= pipeline_created]
    if not fresh:
        username, approved_at = independent[0]
        refuse(
            "approvals_not_exact_head",
            username,
            "approved_at=" + (approved_at.isoformat() if approved_at else "unknown"),
            "head_pipeline_created_at=" + pipeline_created.isoformat(),
        )
    # #190c reviewer-coverage gate. approvals_required is never sufficient: the
    # contract requires at least TWO DISTINCT non-author approvals bound to the
    # exact head, and every TRIGGERED reviewer (security path, persistence/CRUD,
    # validation, query/projection/cache) must be satisfied by an exact-head
    # approval or a clearing exact-head verdict. The path patterns and the
    # security reviewer are WIDEN-ONLY configurable (see security_patterns /
    # security_reviewers); a substitution is an explicit merge-path flag.
    fresh_names = sorted({normalize_roster(name) for name, _ts in fresh})
    if len(fresh_names) < 2:
        refuse("approvals_coverage", str(len(fresh_names)),
               ",".join(fresh_names) if fresh_names else "none")
    author_role = normalize_roster(author_name)
    # Validate the reviewer configuration up front: an override or substitution
    # that re-points the requirement at the merge authority or the MR author is
    # invalid on sight (refuses, no PUT), independent of which paths matched.
    # #217 D1: the substitute flows ONLY as the explicit flag-derived argv
    # parameter (never ambient). If the ambient variable is set at gate time
    # and is not the sanctioned flag value re-exported by the governed merge
    # path, refuse with a recorded line — never honour it, never silently
    # ignore it (ambient poisoning cannot change a gate decision).
    explicit = parse_explicit_substitute(sys.argv[6] if len(sys.argv) > 6 else "")
    ambient = ambient_substitute_conflict(explicit)
    if ambient is not None:
        refuse("substitute_reviewer_ambient", ambient)
    substitute = explicit
    # #251: configuration guards (ambient/explicit substitute validity, and the
    # widen-only OELITE_SECURITY_REVIEWERS entries) are evaluated for every MR,
    # but the "set contains somebody who can consent" refusal is deferred to
    # triggered_rules() and fires only when a changed path matches a security
    # pattern. A diff that touches no security path has no security requirement
    # to validate. changed_paths() below still runs first, so its
    # malformed/overflow refusals keep precedence.
    security_reviewers(author_role, substitute, consent_required=False)
    # #190 AC4 (Emma #190 note 132808): the single named reviewer whose
    # unavailability is waived. The merge authority and the MR author can never
    # be waived (neither can consent), and the security-path rule below admits
    # no exception at all. The two-distinct-approval floor is untouched: the
    # exception satisfies a triggered-reviewer requirement only.
    exception = normalize_roster(
        os.environ.get("OELITE_REVIEWER_EXCEPTION", "")) or None
    if exception is not None:
        if exception == "emma":
            refuse("reviewer_exception_refused", exception, "merge_authority")
        if author_role is not None and exception == author_role:
            refuse("reviewer_exception_refused", exception, "mr_author")
    changes = load(sys.argv[4])
    paths = changed_paths(changes)
    # #265: the fetched new `.gitlab-ci.yml` (empty when the caller did not
    # supply it) lets the classifier map changed lines to jobs. Absent -> the
    # classifier fires conservatively (today's behaviour).
    ci_new_path = sys.argv[7] if len(sys.argv) > 7 else ""
    # #190 AC2: a triggered reviewer is satisfied by an exact-head approval OR
    # a clearing exact-head verdict (reported by the verdict gate via CLEARING
    # records). Missing clearing evidence degrades to approval-only, the
    # stricter direction.
    clearing = set()
    if len(sys.argv) > 5:
        try:
            with open(sys.argv[5]) as handle:
                clearing = {normalize_roster(line.strip()) for line in handle if line.strip()}
        except OSError:
            clearing = set()
    satisfied = set(fresh_names) | set(clearing)
    self_records = []
    for rule_name, rule_reviewers, matched_path, waived in triggered_rules(paths, author_role, substitute, changes=changes, ci_new_path=ci_new_path):
        # #190 AC4: NO security exception. Naming the security reviewer on a
        # security-triggered path refuses outright — even if that reviewer has
        # already consented — because the flag itself asserts a security waiver.
        if rule_name == "security-path" and exception is not None and exception in rule_reviewers:
            refuse("reviewer_exception_security", exception, matched_path)
        missing = [name for name in rule_reviewers if name not in satisfied]
        # #247: collect the author-bound-reviewer waivers; they are emitted after
        # the loop, so a refusal never carries a waiver record as if the rule had
        # been accepted.
        for reviewer in waived:
            self_records.append((rule_name, reviewer, matched_path))
        if not missing:
            continue
        if rule_name == "security-path":
            refuse("approvals_security_reviewer", matched_path, ",".join(rule_reviewers))
        if exception is not None and exception in missing:
            # AC4: waive the named reviewer's unavailability for this rule.
            # Exactly one reviewer is ever named; every other missing reviewer
            # still refuses on the next rule or below.
            continue
        # #247 review round: no separate author-bound refusal branch. `effective()`
        # removes the author from every rule it can waive, and a security-path set
        # that cannot be waived is refused by security_reviewers() the moment the
        # rule fires (#251), before `missing` is computed; an author-bound
        # reviewer therefore cannot reach `missing` here. A guard for that state
        # would be unreachable and untestable, so the reachable refusals carry
        # the decision (G1/G2/G3/G5/Z-cases pin them).
        refuse("approvals_triggered_reviewer", missing[0], rule_name, matched_path)
    # #247: emit the author-bound-reviewer waivers as merge-record lines. The
    # merge is still authorized ONLY by the exact PROCEED line below, so these
    # audit records can never authorize a merge on their own.
    for rule_name, reviewer, matched_path in self_records:
        print("TRIGGER-SELF", rule_name, reviewer, matched_path)
    raw_patterns = os.environ.get("OELITE_SECURITY_PATH_PATTERNS", "").strip()
    if raw_patterns:
        print("SECURITY_PATTERN_OVERRIDE", raw_patterns.replace("\n", " "))
    raw_reviewers = os.environ.get("OELITE_SECURITY_REVIEWERS", "").strip()
    if raw_reviewers:
        print("SECURITY_REVIEWER_OVERRIDE", raw_reviewers.replace("\n", " "))
    if substitute is not None:
        print("SECURITY_SUBSTITUTION", substitute)
    print("PROCEED")


try:
    main()
except Exception:
    refuse("gate_error")
PYGATE
}

# Map a gate refusal verdict to its diagnostic. Refusals name exactly which
# check failed and never disclose credential material.
mr_merge_gate_refuse() {
  local mr_iid="$1" expected_sha="$2" verdict="$3"
  shift 3
  rm -f "$@"
  case "$verdict" in
    REFUSE\ pipeline_missing)
      echo "[ERROR] MR !$mr_iid has no head pipeline evidence for the reviewed SHA $expected_sha; CI cannot be verified on the exact head. No merge sent." >&2
      echo "[HINT] Check mr-status for CI evidence on the current head before merging." >&2 ;;
    REFUSE\ pipeline_status\ *)
      echo "[ERROR] MR !$mr_iid head pipeline is '${verdict#REFUSE pipeline_status }' (not success) at the reviewed SHA $expected_sha. No merge sent." >&2
      if [[ "${verdict#REFUSE pipeline_status }" == failed ]]; then
        echo "[HINT] Resolve CI on the reviewed head, or merge only with the explicit override: --i-understand-failed-pipeline (issue #138)." >&2
      else
        echo "[HINT] Resolve CI on the reviewed head before merging." >&2
      fi ;;
    REFUSE\ pipeline_sha\ *)
      echo "[ERROR] MR !$mr_iid head pipeline evidence belongs to a different head (${verdict#REFUSE pipeline_sha }), not the reviewed SHA $expected_sha; stale or other-SHA evidence cannot authorize a merge. No merge sent." >&2
      echo "[HINT] Wait for CI on the current head, re-review it, then merge with its SHA." >&2 ;;
    REFUSE\ pipeline_created_at)
      echo "[ERROR] MR !$mr_iid head pipeline creation time is unavailable; approval freshness cannot be evaluated (fail closed). No merge sent." >&2 ;;
    REFUSE\ approvals_http*)
      echo "[ERROR] MR !$mr_iid approval evidence unavailable ${verdict#REFUSE approvals_http}; approvals cannot be assumed (fail closed). No merge sent." >&2
      echo "[HINT] Check mr-status; if approvals remain unreadable the merge cannot proceed." >&2 ;;
    REFUSE\ approvals_malformed)
      echo "[ERROR] MR !$mr_iid approval evidence is unreadable or malformed (fail closed). No merge sent." >&2 ;;
    REFUSE\ approvals_none\ *)
      echo "[ERROR] MR !$mr_iid has zero recorded approvals (${verdict#REFUSE approvals_none }); approval cannot be inferred from the requirement. No merge sent." >&2
      echo "[HINT] Record an independent approval first: oelite-gitlab.sh mr-approve <project-path> $mr_iid <agent>" >&2 ;;
    REFUSE\ approvals_author_only\ *)
      echo "[ERROR] MR !$mr_iid only recorded approval(s) belong to the MR author ${verdict#REFUSE approvals_author_only }; the approver must be independent. No merge sent." >&2
      echo "[HINT] Record an independent approval first: oelite-gitlab.sh mr-approve <project-path> $mr_iid <agent>" >&2 ;;
    REFUSE\ approvals_not_exact_head\ *)
      local approver detail
      approver="${verdict#REFUSE approvals_not_exact_head }"
      approver="${approver%% *}"
      detail="${verdict#REFUSE approvals_not_exact_head }"
      detail="${detail#* }"
      echo "[ERROR] MR !$mr_iid independent approval by $approver ($detail) is not bound to the head pipeline for the reviewed SHA $expected_sha; the approval must cover the current head. No merge sent." >&2
      echo "[HINT] The approver must re-approve the current head: oelite-gitlab.sh mr-unapprove <project-path> $mr_iid <agent> && oelite-gitlab.sh mr-approve <project-path> $mr_iid <agent>" >&2 ;;
    REFUSE\ author_unknown)
      echo "[ERROR] MR !$mr_iid author identity is unavailable; approver independence cannot be verified (fail closed). No merge sent." >&2 ;;
    REFUSE\ changes_http*)
      echo "[ERROR] MR !$mr_iid changed-path evidence unavailable ${verdict#REFUSE changes_http}; the security-path coverage requirement cannot be evaluated (fail closed). No merge sent." >&2
      echo "[HINT] Check mr-status; if the MR diff remains unreadable the merge cannot proceed." >&2 ;;
    REFUSE\ changes_malformed|REFUSE\ changes_empty)
      echo "[ERROR] MR !$mr_iid changed-path evidence is missing, empty or malformed (${verdict#REFUSE }); reviewer coverage cannot be verified (fail closed). No merge sent." >&2 ;;
    REFUSE\ changes_overflow)
      echo "[ERROR] MR !$mr_iid changed-path evidence is truncated (overflow:true); a truncated change list can hide a touched security or triggered path, so the coverage rules cannot be evaluated (fail closed). No merge sent." >&2
      echo "[HINT] Fetch the full diff evidence (smaller MR or explicit file evidence) before merging." >&2 ;;
    REFUSE\ security_reviewer_override_refused\ *)
      local override_name override_reason
      override_name="${verdict#REFUSE security_reviewer_override_refused }"
      override_reason="${override_name#* }"
      override_name="${override_name%% *}"
      echo "[ERROR] MR !$mr_iid security_reviewer_override_refused: OELITE_SECURITY_REVIEWERS re-points the security requirement at '$override_name' ($override_reason), which is the merge authority or the MR author; the override is refused (fail closed) and the built-in requirement stands. No merge sent." >&2
      echo "[HINT] Unset OELITE_SECURITY_REVIEWERS (it may only ADD reviewers, never replace maya), or use the explicit --substitute-reviewer <named> <reason> merge-path flag for a named, echoed substitution." >&2 ;;
    REFUSE\ substitute_reviewer_refused\ *)
      local substitute_name substitute_reason
      substitute_name="${verdict#REFUSE substitute_reviewer_refused }"
      substitute_reason="${substitute_name#* }"
      substitute_name="${substitute_name%% *}"
      if [[ "$substitute_reason" == not_verdict_roster ]]; then
        echo "[ERROR] MR !$mr_iid substitute_reviewer_refused: '$substitute_name' is not a verdict-roster reviewer (valid: grace, maya, olivia, marcus, felix); only a verdict-capable reviewer may substitute for the security path (#217 D1). No merge sent." >&2
      else
        echo "[ERROR] MR !$mr_iid substitute_reviewer_refused: the substitute reviewer '$substitute_name' cannot be the merge authority ($substitute_reason == merge_authority) or the MR author. No merge sent." >&2
      fi
      echo "[HINT] Name a verdict-roster reviewer other than emma and the MR author, and record the reason; the substitution is echoed into the merge record (§1.9.8)." >&2 ;;
    REFUSE\ substitute_reviewer_ambient\ *)
      local ambient_name
      ambient_name="${verdict#REFUSE substitute_reviewer_ambient }"
      echo "[ERROR] MR !$mr_iid substitute_reviewer_ambient: OELITE_SECURITY_REVIEWER_SUBSTITUTE is set in the environment to '$ambient_name' without (or differing from) the explicit --substitute-reviewer flag. The ambient channel is prohibited (#217 D1); the value is refused, never honoured. No merge sent." >&2
      echo "[HINT] Unset OELITE_SECURITY_REVIEWER_SUBSTITUTE and use the explicit merge-path flag: --substitute-reviewer <grace|maya|olivia|marcus|felix> <reason>." >&2 ;;
    REFUSE\ security_reviewer_set_invalid\ *)
      local invalid_author
      invalid_author="${verdict#REFUSE security_reviewer_set_invalid }"
      echo "[ERROR] MR !$mr_iid security_reviewer_set_invalid: the security-reviewer requirement resolves only to identities that cannot consent (the merge authority emma and/or the MR author '$invalid_author'). The configured set is refused (fail closed). No merge sent." >&2
      echo "[HINT] Add a distinct non-author, non-emma reviewer via OELITE_SECURITY_REVIEWERS, or use --substitute-reviewer <named> <reason>." >&2 ;;
    REFUSE\ approvals_coverage\ *)
      local coverage_detail covered approvers
      coverage_detail="${verdict#REFUSE approvals_coverage }"
      covered="${coverage_detail%% *}"
      approvers="${coverage_detail#* }"
      echo "[ERROR] MR !$mr_iid has only $covered distinct exact-head non-author, non-merge-authority approval(s) (${approvers:-none}); the merge gate requires >= 2 distinct non-author, non-merge-authority approvals bound to the reviewed SHA $expected_sha (#190/#249). approvals_required=0 is not sufficient. No merge sent." >&2
      echo "[HINT] Record a second independent exact-head approval: oelite-gitlab.sh mr-approve <project-path> $mr_iid <agent>" >&2 ;;
    REFUSE\ approvals_security_reviewer\ *)
      # #265: the matched path may carry a semantic-reason suffix containing
      # spaces and nested parentheses ("... (deploy/publish token on changed
      # CI line: kubectl)"). The reviewer list is the LAST space-separated
      # token (a comma-joined roster never contains spaces); everything before
      # it is path + optional " (reason)".
      local security_detail security_path required_reviewers ci265_reason=""
      security_detail="${verdict#REFUSE approvals_security_reviewer }"
      required_reviewers="${security_detail##* }"
      security_detail="${security_detail%"$required_reviewers"}"
      security_detail="${security_detail% }"
      if [[ "$security_detail" == *" ("* && "$security_detail" == *")" ]]; then
        security_path="${security_detail%% \(*}"
        ci265_reason="${security_detail#* \(}"
        ci265_reason="${ci265_reason%\)}"
      else
        security_path="$security_detail"
      fi
      echo "[ERROR] MR !$mr_iid diff touches the security-relevant path '$security_path'${ci265_reason:+ (reason: $ci265_reason)}; the security reviewer (${required_reviewers:-maya}) must be among the exact-head approvals (#190). No merge sent." >&2
      echo "[HINT] Have the security reviewer approve the current head: oelite-gitlab.sh mr-approve <project-path> $mr_iid ${required_reviewers%%,*}" >&2 ;;
    REFUSE\ approvals_triggered_reviewer\ *)
      local triggered_detail triggered_reviewer triggered_rule triggered_path
      triggered_detail="${verdict#REFUSE approvals_triggered_reviewer }"
      triggered_reviewer="${triggered_detail%% *}"
      triggered_rule="${triggered_detail#* }"
      triggered_rule="${triggered_rule%% *}"
      triggered_path="${triggered_detail#* $triggered_reviewer }"
      triggered_path="${triggered_path#* $triggered_rule }"
      echo "[ERROR] MR !$mr_iid diff touches '$triggered_path' (rule $triggered_rule): the triggered reviewer '$triggered_reviewer' is neither among the exact-head approvals nor the holder of a clearing exact-head verdict (#190 AC2). No merge sent." >&2
      echo "[HINT] Record an exact-head approval by the INDEPENDENT reviewer $triggered_reviewer (oelite-gitlab.sh mr-approve <project-path> $mr_iid $triggered_reviewer) or a bare clearing verdict at $expected_sha. The MR author can never satisfy a triggered rule (#247); an author-bound reviewer is waived with a TRIGGER-SELF record, so this refusal always names a distinct reviewer." >&2 ;;
    REFUSE\ reviewer_exception_refused\ *)
      local exc_detail exc_name exc_reason
      exc_detail="${verdict#REFUSE reviewer_exception_refused }"
      exc_reason="${exc_detail##* }"
      exc_name="${exc_detail% *}"
      echo "[ERROR] MR !$mr_iid --reviewer-exception refuses: '$exc_name' ($exc_reason) can never be the waived reviewer. No merge sent." >&2
      echo "[HINT] Name a triggered reviewer other than the merge authority (emma) and the MR author." >&2 ;;
    REFUSE\ reviewer_exception_security\ *)
      local exc_sec_detail exc_sec_reviewer exc_sec_path
      exc_sec_detail="${verdict#REFUSE reviewer_exception_security }"
      exc_sec_reviewer="${exc_sec_detail%% *}"
      exc_sec_path="${exc_sec_detail#* }"
      echo "[ERROR] MR !$mr_iid --reviewer-exception refuses: '$exc_sec_reviewer' is the security reviewer and the diff touches the security-relevant path '$exc_sec_path'. There is NO security exception (fail closed). No merge sent." >&2
      echo "[HINT] Have the security reviewer approve the current head or record a bare clearing verdict at $expected_sha." >&2 ;;
    *)
      echo "[ERROR] MR !$mr_iid merge preflight could not be evaluated ($verdict); refusing (fail closed). No merge sent." >&2 ;;
  esac
  return 1
}

# Reject --delete-source-branch before any merge request is built or sent.
# Immediate merge is preservation-only; the flag also passes through sourced
# callers that invoke cmd_mr_merge directly.
reject_merge_deletion() {
  local arg
  for arg in "$@"; do
    if [[ "$arg" == --delete-source-branch ]]; then
      echo '[ERROR] Immediate mr-merge is preservation-only: --delete-source-branch is not supported.' >&2
      return 1
    fi
  done
  return 0
}

# ---------------------------------------------------------------------------
# #173: mandatory verdict-aware consent gate (the legacy flag is compatibility-only).
#
# SHA binding (#166) proves identity, not consent. This gate classifies the
# LATEST verdict statement per reviewing agent from the MR's non-system notes
# and fails closed when that verdict withholds consent at the reviewed SHA
# (Marcus blockers on !208 note 124959, all three closed here):
#
#   1. ONE fail-closed grammar. Every recognised verdict form — bare/heading
#      token lines, `Verdict: <statement>`, `### Verdict` followed by the
#      statement — routes through the single strict classifier
#      classify_statement(). A clearing token clears ONLY when the statement is
#      a bare, unquoted, unconditional token: any qualifier (`PASS pending
#      checks`), colon text (`PASS: pending checks`), quoted/embedded form, or
#      out-of-vocabulary text leaves the verdict withholding (refusal
#      verdict_ambiguous names the note). WITHHELD phrases (approval withheld)
#      classify HOLD. Unfamiliar explicit verdict labels also refuse
#      (verdict_ambiguous) rather than being silently ignored.
#   2. A CONDITIONAL verdict may only be cleared by an authorization that
#      names the verdict note, reviewer, token, SHA AND each condition with
#      per-condition discharge evidence:
#        AUTHORIZATION: clears <reviewer> CONDITIONAL note <id> at <40-hex SHA>;
#        discharge <condition> => <evidence>[; discharge <condition> => <evidence>]
#      (`verdict_conditional_undischarged` otherwise, naming the note and
#      reviewer). The conditions are parsed from the CONDITIONAL statement
#      itself (`## CONDITIONAL: <condition A>; <condition B>`), so a generic
#      authorization can never clear an unevidenced conditional.
#   3. SHA scope comes ONLY from the verdict/authorization line itself via the
#      dedicated closing clause `... at <40-hex SHA>` (or
#      `... at exact head <40-hex SHA>`) on the statement line. SHAs anywhere
#      else in the note never set scope. A verdict with NO scope clause binds
#      every head (the original #173 documented contract) until superseded or
#      cleared. A scope-like fragment that is not a full 40-hex SHA
#      (`at d8c9f2e`, `at 0123...` short hex) refuses as verdict_scope_ambiguous
#      rather than guessing; two distinct SHAs in one note's records also
#      refuse. The authorization record always names its SHA explicitly.
#   * Recognised tokens — blocking: HOLD, BLOCKED, CHANGES REQUESTED;
#     conditional: CONDITIONAL; clearing: PASS, APPROVED/APPROVE, CLEARED,
#     RELEASED. APPROVE is accepted as an alias of APPROVED (reconciled with
#     the documented approval terminology). AUTHORIZATION note binding: the
#     authorization names the exact verdict note id, so it discharges that
#     specific withholding record, not any matching verdict.
#   * Reviewer roster: grace, maya, olivia, marcus, emma, felix (GitLab usernames such
#     as grace.phanes normalise to grace). Felix (felix.phanes) is the designated
#     frontend reviewer (#191): he routinely posts exact-head verdicts on Orion
#     frontend MRs. All other authors remain unknown evidence and fail closed.
#     Other reviewer roles (sophia, daniel, ethan, isabella, jonathan, victor) are
#     deliberately NOT on the roster: the #188 author-exemption regression suite
#     depends on implementer roles being non-roster (their status prose stays
#     unknown-reviewer evidence, not a binding HOLD). Extending the roster to
#     additional roles is a separate, architecture-reviewed change (Marcus), not
#     a tooling micro-fix.
#   * MR-author status prose (#188, precision fix): when the caller supplies
#     the MR author via `--mr-author <username>`, a statement whose ONLY
#     verdict property is a consent-withholding phrase in prose (no leading
#     verdict token, no scope) is NOT a verdict record — it is the author's
#     own honest status report ("No approval or merge action taken."). Authors
#     cannot approve their own MR, so nothing consent-bearing is lost. This
#     exempts ONLY the WITHHELD_PHRASE prose branch: a bare HOLD/BLOCKED/
#     CHANGES REQUESTED/CONDITIONAL line, a `Verdict:` statement, or any
#     scoped verdict from the MR author still classifies and fails closed, and
#     every other author is classified exactly as before, with the #219
#     non-roster prose exemption below. Without the flag
#     (or with an unparseable author) the exemption is inert: the strict
#     pre-#188 classification applies.
#   * Non-roster technical prose (#219, precision fix): the WITHHELD_PHRASE
#     prose branch ALSO yields no record for a note author who resolves, is
#     NOT the MR author (a resolvable --mr-author is required, so the merge
#     path always supplies one; inert without it) and sits outside the
#     reviewer roster. "No approval, merge, or state change performed."
#     (orion !307 note 130054) is ordinary implementer commentary, not
#     reviewer consent: it can neither withhold nor consent and never refuses
#     verdict_unknown_reviewer, and — creating no record — the evaluation
#     automatically spans the author's whole note set (Emma #219 132318).
#     The exemption is prose-only and mirrors #188: a leading-token line, a
#     `Verdict:` statement (including a label whose tail is withheld prose)
#     or any scoped verdict from a non-roster author still fails closed
#     (verdict_unknown_reviewer), and a roster reviewer's prose still
#     withholds (#222).
#   * Latest note wins per reviewer (created_at, note-id tie-break); a mixed
#     note (several distinct verdict tokens, or several records with
#     inconsistent conditions/scope) is ambiguous and fails closed. Per-note
#     multi-verdict resolution: ANY multi-distinct-verdict note is ambiguous ->
#     refuse (chosen over per-reviewer latest-wins-within-one-note; reviewers
#     must post ONE verdict per note, per the #174 hygiene rule).
#   * Line anchoring (#190a). Verdict detection is anchored on the
#     statement-leading position. Once a note has produced an explicit clean
#     clearing statement, a later clearing-token line — whether line-initial
#     ("Approved at the head SHA.") or embedded in a `Verdict:` label — is
#     prose restatement, not a second verdict. This is the !243 note
#     130017/130075 shape: a `Verdict: PASS at <sha>` line followed by a
#     trailing "Approved at the head SHA. No merge, no close." sentence used to
#     record a second, ambiguous record and made the note un-clearable. A
#     later WITHHOLDING token is never suppressed, so a PASS/HOLD mix still
#     fails closed as multi-distinct.
#   * Pipeline-pending withhold scoping (#190b). Once a note has produced an
#     explicit verdict statement, a withheld-phrase prose line that is
#     explicitly scoped to a pipeline-pending qualifier ("... head pipeline
#     remains failed ... so no approval is cast at this head", apex !648 note
#     129980) is commentary on CI state, not a second HOLD. A note that LEADS
#     with a withhold phrase still withholds. Precision (Maya !245 note 130376):
#     the withheld phrase and the pipeline-pending qualifier must share ONE
#     sentence — an incidental red-pipeline mention in a different sentence or
#     clause never scopes the withhold, so a withhold for an unrelated reason
#     still fails closed.
#   * Self-author verdicts (#196, AC4-plus-conditions — Emma note 130446).
#     A roster member who authored the MR cannot be the consenting reviewer for
#     their own MR: their verdict statements are excluded from the reviewer
#     verdict set and surfaced as `SELF_VERDICT <note-id> <reviewer> <token>`
#     records. The reviewer-coverage gate (#190) independently requires distinct
#     non-author exact-head approvals, so a self-verdict can never satisfy
#     consent. Condition A: a WITHHOLDING self-verdict (HOLD / BLOCKED /
#     CHANGES REQUESTED / CONDITIONAL, bare or explicit-label) REFUSES as
#     `verdict_self_author_withheld` unless a LATER emma-authored override note
#     clears that specific note at the exact reviewed head with the §1.9.4
#     AUTHORIZATION grammar. A later clearing self-verdict from the same author
#     supersedes an earlier withholding one ONLY when it is itself a VALID
#     clearing verdict under the same strict classifier as a reviewer verdict
#     (bare, unquoted, unconditional, scope-consistent; #217 D2) — any validity
#     defect keeps the original refusal and surfaces the defective note on
#     stderr as SELF_VERDICT_DEFECTIVE.
#     Clearing self-verdicts (PASS / APPROVED / CLEARED / RELEASED) stay
#     excluded-and-surfaced, non-blocking. Condition C: `--self-verdicts-only`
#     prints the SELF_VERDICT records for `mr-status`'s DEFICIT line without
#     evaluating verdicts.
#   * `Superseded:` / `[superseded]` withdraw only as affirmative, line-anchored
#     markers (B4 unchanged); `Durable: yes` / `[durable]` makes a verdict
#     non-withdrawable by a superseded marker (W6, unchanged); a later verdict
#     from the same reviewer still wins.
#   * Fenced code blocks are never verdict evidence and inline code spans are
#     masked (a backticked token is documentation, not a decision); quoted or
#     indented verdict statements never clear.
#   * Unavailable notes evidence (HTTP failure, malformed payload, or an
#     unfetchable page) fails closed.
#   * Verdict ABSENCE fails closed (#209). Consent is positive evidence: when
#     the reviewed head has no recognised clearing verdict (and no authorized
#     CONDITIONAL discharge) from the roster at that exact SHA, the gate refuses
#     `verdict_absent <head>` — even though approvals_required may be 0 and the
#     pipeline green. An empty verdict set, an author-only history (the #188
#     exemption creates no record), and a withdrawn verdict all leave the
#     absence in place. This is an ADDITIONAL refusal; no pre-existing refusal
#     or approvals_required semantic is weakened by it.
#   * Known non-atomicity (documented, Marcus 124959): notes are read before
#     the PUT and a verdict recorded in that window is invisible to this
#     read; --expect-sha still binds the PUT to the reviewed head. Manual
#     consent verification remains in force during rollout.
#
# Inputs: `mr_merge_verdict_gate <expected-40-hex-sha> [--mr-author <username>]
# <page1.json> [page2.json ...]`. `--mr-author` is the MR's API-reported author
# username (the merge path already fetched it); see the #188 bullet above.
# `--page-count <page.json>` prints the note count. `--scan-body <body-file>`
# (#235) is a read-only preflight used by the `mr-comment` post-time warning: it
# prints the distinct verdict token(s) the SAME grammar would classify a body as,
# or nothing for a body with no verdict vocabulary. It never refuses and never
# evaluates consent. `--is-roster <agent>` (#235, Grace !273 136696) is the
# companion read-only probe: it prints `1` when the normalised identity is in the
# gate's own ROSTER and `0` otherwise (empty/unknown included), always exits 0,
# so the warning's roster decision is derived from the single source above rather
# than a second shell copy of the names. Both probes are best-effort.
#
# Output: `PROCEED` (optionally followed by one `SELF_VERDICT <note-id>
# <reviewer> <token>` line per excluded self-author verdict, #196), or
# `REFUSE verdict <note-id> <reviewer> <verdict>` /
# `REFUSE verdict_self_author_withheld <note-id> <reviewer> <token>`
# (`#196` Condition A) /
# `REFUSE verdict_ambiguous <note-id>` / `REFUSE verdict_scope_ambiguous
# <note-id>` / `REFUSE verdict_conditional_undischarged <note-id> <reviewer>` /
# `REFUSE verdict_unknown_reviewer <note-id> <reviewer>` /
# `REFUSE verdict_authorization_untrusted <note-id> <author>` /
# `REFUSE verdict_prose_only_withhold <note-id> <reviewer>` (#222: a roster
# reviewer's WITHHOLDING verdict whose cause is the withheld-phrase prose
# branch — no leading token, `Verdict:` label or bare `Verdict` label present;
# the classification name is diagnostic only, the decision is unchanged) /
# `REFUSE verdict_notes_*`. Evaluation is UNCONDITIONAL on the governed merge
# path (Marcus !211 125836): omission of --verdict-gate can never bypass it;
# the flag is accepted as a compatibility no-op. No network access beyond the
# notes GET the caller already owns.
# ---------------------------------------------------------------------------
mr_merge_verdict_gate() {
  python3 - "$@" <<'PYVERDICT'
import json, re, sys, unicodedata
from datetime import datetime

ROSTER = {"grace", "maya", "olivia", "marcus", "emma", "felix"}
MERGE_AUTHORITY = "emma"
BLOCKING = {"HOLD", "BLOCKED", "CHANGES REQUESTED"}
CONDITIONAL = {"CONDITIONAL"}
WITHHOLDING = BLOCKING | CONDITIONAL
CLEARING = {"PASS", "APPROVED", "APPROVE", "CLEARED", "RELEASED"}
PAGE_SIZE = 100
PAGE_CAP = 10
NOTE_CAP = PAGE_SIZE * PAGE_CAP
TOKEN_ALT = r"CHANGES[ \t]+REQUESTED|CONDITIONAL|BLOCKED|APPROVED|APPROVE|CLEARED|RELEASED|HOLD|PASS"
LEADING = re.compile(r"^(" + TOKEN_ALT + r")(?!\w)", re.I)
LABEL = re.compile(r"\bverdict\b\s*[:\u2014\u2013]\s*(.*)$", re.I)
BARE_LABEL = re.compile(r"^verdict\s*[:\u2014\u2013]?$", re.I)
FENCE = re.compile(r"^(?:[ \t]*>[ \t]*)*[ \t]*(?:[-+*] +)?(`{3,}|~{3,})(.*)$")
HEX_SHA = r"[0-9a-f]{40}"
SCOPE = re.compile(r"^ at (?:exact head )?(?P<sha>" + HEX_SHA + r")(?P<tail>\.?|:.*)$", re.I)
SCOPE_START = re.compile(r"^ at (?:exact head\b|[0-9a-f]{7,}\b)", re.I)
# #253: the phrase must be a CONSENT phrase, not the bare descriptive participle.
# The old alternation matched any "\bwithheld\b", so ordinary re-review prose
# ("Delta from the withheld head 82d6e1d8") opened a HOLD record (or made the
# note verdict_ambiguous) before the real PASS line.
#
# #291 (BUG-253-FU) STRUCTURAL RULE (replaces the closed enumeration).
# Successive reviews (Maya !291 notes 160562, 160640; Grace !291 note 160589)
# showed the "enumerated retraction shapes + connective list" approach is
# provably unbounded: every finite list of English retraction phrasings leaves a
# gap — first retention verbs (stands/stayed/continues), then modals
# (shall/will/must), interposed adverbs (explicitly/formally/deliberately/hereby/
# intentionally) and active progressive voice (are withholding / continue to
# withhold). Adding the missing forms only moves the gap. So detection is now
# lexical and total, not phrase-enumerated:
#
#   CONSENT_OBJECT = approval(s) | consent(s) | verdict(s) | sign-off(s) | signoff(s)
#   WITHHOLD_WORD  = withhold | withholds | withheld | withholding
#
# A note WITHDRAWS consent when, on any non-fenced, non-code-span line, a
# CONSENT_OBJECT and a WITHHOLD_WORD co-occur — in EITHER order, with any
# intervening words, and in any voice / mood / adverb / negation. That single
# rule covers "approval shall remain withheld", "approval explicitly withheld",
# "I continue to withhold approval", "we are withholding approval", "approval has
# not been lifted but is withheld", "the approval hereby stands withheld", etc.,
# because none of those variants change the two anchor words. There is NO
# negation exemption: a reviewer who means "nothing is withheld" must post a bare
# clearing verdict line to clear (consent must be explicit).
#
# Closing condition (applied in verdicts_in, not here): the prose is DESCRIPTIVE,
# not a retraction, when the note's final non-empty line is a bare scoped clearing
# verdict (`Verdict: PASS/APPROVED/CLEARED/RELEASED at <40-hex>`). The explicit
# final clear re-establishes consent, so a consent+withhold sentence earlier in the
# note ("The approval was withheld from the published report for privacy.") must
# not open a withhold record. See note_ends_with_bare_scoped_clear().
#
# Fail-closed tradeoff (accepted, Marcus ruling): "the withheld approval" /
# "a previously withheld approval" — a withhold word before the consent object —
# now matches even when it is descriptive. A reviewer who writes it must end the
# note with a bare scoped clear, which the #253 descriptive scenarios always do.
# Bare descriptive objects that are NOT consent nouns ("the withheld head",
# "a previously withheld head", "the diff was withheld") never match — the #253
# scope is preserved.
_CONSENT_OBJECT = r"(?:approvals?|consents?|verdicts?|sign[- ]?offs?)"
_WITHHOLD_WORD = r"(?:withhold|withholds|withheld|withholding)"
WITHHELD_PHRASE = re.compile(
    # A. STRUCTURAL consent-retraction rule: consent object and withhold word
    #    co-occurring on one line, EITHER order, any intervening words. This is
    #    the total replacement for the enumerated retraction shapes.
    r"\b" + _CONSENT_OBJECT + r"\b[^\n]*?\b" + _WITHHOLD_WORD + r"\b"
    r"|\b" + _WITHHOLD_WORD + r"\b[^\n]*?\b" + _CONSENT_OBJECT + r"\b"
    # B. Statement-anchored bare retraction (issue AC7): the whole statement is
    #    a retention adverb + "withheld", optionally tailed by "at <40-hex>" /
    #    "until …" / "pending …". Anchored at ^ and terminated at $ so that
    #    descriptive prose with a mid-line "still withheld" (e.g. "Material from
    #    the earlier round is still withheld pending archive") does NOT match —
    #    it does not START with the adverb. This is ADDITIVE; the co-occurrence
    #    branches above are unchanged.
    r"|^[ \t]*(?:still|currently|now|presently)[ \t]+withheld\b"
    r"[ \t]*[.!;,:\u2014\u2013-]*"
    r"(?:(?:at[ \t]+(?:exact[ \t]+head[ \t]+)?[0-9a-f]{40}|until\b|pending\b)"
    r"[^.;!?]*)?[ \t]*$"
    # C. Negated consent forms are unchanged (#253 scope was 'withheld' only).
    #    These are a fail-closed superset beyond the co-occurrence rule: they name
    #    no withhold word ("no approval", "not approved", "without approval") but
    #    are retained because a lone negated-consent note is itself a retraction
    #    signal and must not silently clear an earlier record.
    r"|\b(?:no approval|not approved|without approval)\b",
    re.I)
# #190b: a consent-withholding phrase that is explicitly scoped to a
# pipeline-pending qualifier (a red/queued/unfinished pipeline) is a statement
# about CI state, not a second verdict. Only consulted AFTER the note has
# already produced an explicit verdict statement, so a note that LEADS with a
# withhold phrase still withholds exactly as before.
PIPELINE_PENDING = re.compile(
    r"(?i)(?:\b(?:pipeline|ci)\b[^.\n]{0,200}?\b(?:fail(?:ed|ing|s)?|red|pending|running|awaiting"
    r"|not[ \t]+(?:green|successful|passed))\b"
    r"|\b(?:fail(?:ed|ing|s)?|red|pending|running)\b[^.\n]{0,200}?\b(?:pipeline|ci)\b"
    r"|\b(?:until|while|pending|awaiting|waiting[ \t]+(?:on|for))\b[^.\n]{0,200}?\b(?:pipeline|ci)\b"
    r"|\b(?:pipeline|ci)\b[ \t]+(?:is[ \t]+)?not[ \t]+green\b)")
NEGATION = re.compile(
    r"(?i)\b(?:not|no|never|cannot|can't|don't|doesn't|didn't|won't|wouldn't|isn't"
    r"|aren't|wasn't|weren't|reject(?:s|ed|ing)?|refus(?:e|es|ed|ing)|deny|denies"
    r"|denied|declin(?:e|es|ed)|retract(?:s|ed)?|rescind(?:s|ed)?|withdraw(?:s|n)?"
    r"|withdrew|revok(?:e|es|ed)|void|invalid|ineffective|without|unless|except)\b")
RETENTION = re.compile(r"\b(?:still|stands?|remains?|keeps?|upheld|retain(?:s|ed)?|unchanged|persists?)\b", re.I)
AUTH_LINE = re.compile(
    r"^AUTHORIZATION: clears (?P<reviewer>[a-z]+) (?P<verdict>" + TOKEN_ALT
    + r") note (?P<id>[1-9][0-9]*) at (?P<sha>" + HEX_SHA + r")(?P<tail>.*)$", re.I)
SUPERSEDED_LINE = re.compile(r"^(?:#{1,6}\s*)?superseded[ \t]*:", re.I)
SUPERSEDED_TOKEN = re.compile(r"^\[superseded\][ \t]*[.!]?[ \t]*$", re.I)


def refuse(*parts):
    print("REFUSE", *parts)
    # Classifier convention (mr_merge_gate): exits 0 and prints `REFUSE ...`;
    # the caller parses the verdict text. Never exit non-zero here: the merge
    # path assigns this output under `set -euo pipefail`, where a non-zero
    # status could abort the command before the caller renders the fail-closed
    # diagnostic (test-verdict-gate.sh documents this contract).
    sys.exit(0)


def note_lines(body):
    """Split a note body into (line, fenced) pairs. Fenced code blocks (``` /
    ~~~, including block-quoted fences) yield ("", True): documentation inside
    a fence is never verdict evidence."""
    fence = None
    for line in body.splitlines():
        marker = FENCE.match(line)
        if fence:
            if marker and marker[1][0] == fence[0] and len(marker[1]) >= len(fence) and not marker[2].strip():
                fence = None
            # #295/#267: keep the fenced line's raw text. Every consumer gates
            # on `fenced` before reading `raw`, so content is still never
            # CLASSIFIED — but the gate can now REPORT verdict-like text it
            # ignored inside a fence instead of staying silent.
            yield line, True
        elif marker:
            fence = marker[1]
            yield line, True
        else:
            yield line, False


def governing_paragraph_text(masked, plain):
    """#292 (BUG-253-FU, Maya !296 note 162209): decide which joined paragraph
    text governs the withheld-phrase match.

    Inline-code masking must NEVER erase an anchor word of an otherwise-real
    retraction. The rule, in order:

      1. The MASKED text is checked first. When it matches, it governs. This
         honours the B52-6 carve-out: a retraction shape that sits WHOLLY
         inside one inline-code span is documentation (masking leaves no
         substantive word behind, so branch 2 below is not taken).
      2. If masking erased an ANCHOR of an otherwise-real retraction — the
         masked text no longer matches, the plain (de-corated but un-masked)
         text DOES match, and the paragraph still carries prose outside its
         code spans — the PLAIN text governs, so the retraction still withholds.
         A paragraph whose only remaining content is a masked sentinel (plus
         punctuation) is the whole-shape-in-one-span documentation case and is
         left unmatched.
      3. Otherwise the masked text governs unchanged (no match either way).

    `re.search(r"\\w", masked)` is the "still carries prose" test: the U+FFFC
    sentinel and punctuation are not word characters, and a backticked 40-hex
    SHA is kept visible by the mask (it is scope, not prose)."""
    if WITHHELD_PHRASE.search(masked):
        return masked
    if WITHHELD_PHRASE.search(plain) and re.search(r"\w", masked):
        return plain
    return masked


_INVISIBLE_RE = re.compile(
    "[\u200b-\u200d\u2060\ufeff\u00ad]|"
    "[\u0000-\u0008\u000b\u000c\u000e-\u001f\u007f]")
# Confusable lookalikes that can hide the withhold vocabulary from every
# matching pass (Maya 164389 F2: Cyrillic е/о/а/с/р/х/у inside
# withhеld / HОLD; Maya 164451 round-6: Greek omicron ο, capital Cyrillic Н,
# shha һ, л/д/н). Folded ONLY for classification — the note text itself is
# never rewritten; excerpts still show what the reviewer wrote. The map is
# bounded and documented; NFKC (below) covers the fullwidth and Mathematical
# Alphanumeric planes structurally.
_CONFUSABLES = {
    "\u0435": "e", "\u043e": "o", "\u0430": "a", "\u0441": "c",
    "\u0440": "p", "\u0445": "x", "\u0443": "y", "\u0456": "i",
    "\u0455": "s", "\u0458": "j",
    "\u0415": "E", "\u041e": "O", "\u0410": "A", "\u0421": "C",
    "\u0420": "P", "\u0425": "X", "\u0423": "Y",
    # Maya 164451: Greek omicron, capital Cyrillic Н/О, shha һ, л/д/н (+caps)
    "\u03bf": "o", "\u039f": "O",
    "\u041d": "H", "\u043d": "n", "\u043b": "l", "\u041b": "L",
    "\u0434": "d", "\u0414": "D", "\u04bb": "h", "\u04bb": "h",
    "\u03bd": "n",
    # Maya 164664 R8-H2: Greek capital eta + В/К/Т + lunate/final sigma —
    # the retraction-word shapes ("witΗeld", "witВeld", "ϹHANGES
    # REQUESTED") must classify, never stay silent.
    "\u0397": "H", "\u03b7": "H",
    "\u0412": "B", "\u0432": "B", "\u041a": "K", "\u043a": "K",
    "\u0422": "T", "\u0442": "T", "\u03a4": "T", "\u03c4": "T",
    "\u03f9": "c", "\u03c2": "s", "\u03c3": "s",
}
_CONFUSABLE_RE = re.compile("[" + "".join(_CONFUSABLES) + "]")


# #295 (Maya HOLD 164569): TOKEN-context fold — homoglyph-true, oriented to
# the uppercase verdict-token vocabulary. The paragraph map folds н->n (right
# for "coнsent"), which is WRONG for a token line ("нOLD" is a lookalike
# HOLD); in token position every homoglyph folds to its uppercase Latin
# homoglyph, so a lookalike WITHHOLDING token is classified (withholds — the
# safe direction) and no homoglyph class stays silent.
_TOKEN_FOLD_MAP = {
    "\u041d": "H", "\u043d": "H", "\u0397": "H", "\u03b7": "H",
    "\u04bb": "H", "\u04ba": "H",
    "\u041e": "O", "\u043e": "O", "\u039f": "O", "\u03bf": "O",
    "\u0415": "E", "\u0435": "E", "\u0410": "A", "\u0430": "A",
    "\u0421": "C", "\u0441": "C", "\u0420": "P", "\u0440": "P",
    "\u0425": "X", "\u0445": "X", "\u0423": "Y", "\u0443": "Y",
    "\u0406": "I", "\u0456": "I", "\u0405": "S", "\u0455": "S",
    "\u0408": "J", "\u0458": "J", "\u041b": "L", "\u043b": "L",
    "\u0414": "D", "\u0434": "D", "\u039d": "N", "\u03bd": "V",
    # Maya 164664 R8-H1: BLOCKED/CONDITIONAL token lookalikes — В/К/Κ/Т/τ,
    # and lunate/final sigma for CHANGES REQUESTED
    "\u0412": "B", "\u0432": "B", "\u041a": "K", "\u043a": "K",
    "\u039a": "K", "\u03ba": "K", "\u0422": "T", "\u0442": "T",
    "\u03a4": "T", "\u03c4": "T",
    "\u03f9": "C", "\u03c2": "s", "\u03c3": "s",
}
_TOKEN_FOLD_RE = re.compile("[" + "".join(_TOKEN_FOLD_MAP) + "]")


def _token_fold(text):
    """NFKC + invisible strip + token-context homoglyph fold (see
    _TOKEN_FOLD_MAP). Used ONLY for the line-path lookalike check — never to
    classify a CLEAR (folding the verdict-token path wholesale could bind a
    scope from a confusable hex)."""
    text = _INVISIBLE_RE.sub("", text)
    text = _TOKEN_FOLD_RE.sub(lambda m: _TOKEN_FOLD_MAP[m.group(0)], text)
    return unicodedata.normalize("NFKC", text)


def _normalize_invisible(text):
    """NFKC-normalize (folds the fullwidth and Mathematical Alphanumeric
    planes structurally — Maya 164451), strip invisible/format codepoints
    (anywhere, not just leading) and fold Cyrillic/Greek confusables of the
    withhold vocabulary, so zero-width-split or lookalike-spelled keep-backs
    are classified instead of silently skipped (#295, Maya HOLDs 164389
    F2 / 164451). Classification only — the note text is never rewritten."""
    text = _INVISIBLE_RE.sub("", text)
    text = _CONFUSABLE_RE.sub(lambda m: _CONFUSABLES[m.group(0)], text)
    return unicodedata.normalize("NFKC", text)


def paragraph_texts(lines, notes_out=None):
    """#292 (BUG-253-FU): join each PARAGRAPH — a maximal run of consecutive
    non-blank, non-FENCED lines — into ONE statement for withheld-phrase
    matching, so a hard-wrapped retraction whose consent object and withhold
    word land on separate physical lines is still recognised as a retraction.

    Returns two lists aligned 1:1 with `lines`:
      * `para_of[i]`  — the joined, de-decorated text of the paragraph
                        containing line i, or None when line i is a fence
                        sentinel or blank line (it belongs to no statement).
                        Inline code spans are masked to U+FFFC, EXCEPT that a
                        mask which would erase an anchor of an otherwise-real
                        retraction falls back to the unmasked text (see
                        governing_paragraph_text, #292 Maya !296 note 162209).
      * `para_start[i]` — the index of line i's paragraph's FIRST line, used to
                        emit at most one prose record per paragraph.

    Fenced blocks (`fenced` is True) and inline code spans are documentation and
    are NEVER joined into a statement: fence sentinels bound a paragraph, and a
    backticked span is masked to U+FFFC before matching (a backticked 40-hex SHA
    stays scope-visible, exactly as `visible` does in verdicts_in). A blank line
    separates paragraphs and is never crossed."""
    count = len(lines)
    para_of = [None] * count
    para_start = [None] * count
    index = 0
    while index < count:
        raw, fenced = lines[index]
        if fenced or not raw.strip():
            index += 1
            continue
        stop = index
        masked_parts = []
        plain_parts = []
        while stop < count:
            body, is_fence = lines[stop]
            if is_fence or not body.strip():
                break
            decorated = decorate(body)
            masked_parts.append(re.sub(
                r"(`+)(.+?)\1",
                lambda m: m[0] if re.fullmatch(HEX_SHA, m[2], re.I) else "\ufffc",
                decorated))
            plain_parts.append(decorated)
            stop += 1
        raw_joined = " ".join(plain_parts).strip()
        masked_joined = _normalize_invisible(" ".join(masked_parts).strip())
        plain_joined = _normalize_invisible(raw_joined)
        # #295 (Maya 164451 remedy c — structural guarantee): when the fold
        # CHANGED a consent-bearing paragraph, say so — an unmapped lookalike
        # class can then never be silent, only annotated.
        if raw_joined != masked_joined and (
                _CONSENT_NOUN_RE.search(raw_joined)
                or _WITHHOLD_WORD.search(masked_joined)):
            _annotate(notes_out, "lookalike-normalized", index + 1, raw_joined)
        joined = governing_paragraph_text(masked_joined, plain_joined)
        for offset in range(index, stop):
            para_of[offset] = joined
            para_start[offset] = index
        index = stop
    return para_of, para_start


def decorate(line):
    """Strip markdown decoration so house-style verdict lines are visible
    (Grace B1). Bold markers are removed only at word boundaries; quotes and
    backticks are PRESERVED so de-decoration cannot manufacture a clear.

    #192: strip leading Unicode format/invisible codepoints (category Cf,
    plus U+200B-200D/U+2060/U+FEFF) BEFORE any other decoration so a
    zero-width prefix cannot defeat the ^-anchored verdict token match. The
    strip is leading-only so it can never fabricate a mid-line token; quoted/
    indented fail-closed behaviour is preserved (the quoted flag is computed
    from the raw line, separately).
    """
    text = line
    # Drop leading invisible/format codepoints and surrounding whitespace.
    changed = True
    while changed and text:
        changed = False
        if text[0].isspace():
            text = text[1:]
            changed = True
            continue
        if unicodedata.category(text[0]) == "Cf":
            text = text[1:]
            changed = True
            continue
    text = re.sub(r"^(?:>\s*)+", "", text)
    text = re.sub(r"^#{1,6}\s+", "", text)
    text = re.sub(r"^(?:[-*+]\s+|\d+[.)]\s+)", "", text)
    return re.sub(r"(?:^|(?<=\s))(?:\*\*|__)(?=\S)|(?:\*\*|__)(?=\s|$)", "", text).strip()


def classify_statement(statement, quoted):
    """The single strict classifier (Marcus finding 1): route EVERY recognised
    verdict form through here. Returns (token, sha, conditions, refusal).

    * A clearing token clears ONLY when the statement is a bare, unquoted,
      unconditional token (`## PASS`, `Verdict: APPROVED`) — optionally scoped
      by the dedicated `at <40-hex>` clause. Any other trailing text
      (`PASS pending checks`, `PASS: pending checks`, `PASS because ...` is
      ACCEPTED as a reason-free clear? No — see below), quoted context, or an
      out-of-vocabulary leading token (PASSED) withholds/refuses.
    * Scope: only the closing `at <40-hex>` / `at exact head <40-hex>` clause on
      the statement line sets the SHA scope (Marcus finding 3). A scope-like
      fragment that is not a full 40-hex SHA refuses as
      verdict_scope_ambiguous rather than guessing. No scope clause = the
      verdict binds every head (the original #173 contract).
    * CONDITIONAL captures its trailing text as the condition list an
      authorization must discharge (Marcus finding 2).
    """
    match = LEADING.match(statement)
    if not match:
        return ("HOLD", None, None, None) if WITHHELD_PHRASE.search(statement) else (None, None, None, "verdict_ambiguous")
    token = " ".join(match[1].upper().split())
    tail = statement[match.end():]
    sha = None
    # A backticked SHA is still a SHA (grace quoted the head); a backticked
    # verdict token is never a decision.
    scope = SCOPE.fullmatch(re.sub(r"`(" + HEX_SHA + r")`", r"\1", tail, flags=re.I))
    if scope:
        sha, tail = scope["sha"].lower(), scope["tail"]
    elif SCOPE_START.match(tail):
        # `at d8c9f2e` / `at <short hex>` — an ambiguous scope declaration.
        return token, None, None, "verdict_scope_ambiguous"
    if token in CLEARING:
        # Fail-closed: a clearing token never survives decoration, qualifiers,
        # reasons or quotes. `PASS because CI passed` is a reason clause the
        # writer should record as prose; the bare token is the decision.
        if quoted or tail:
            return token, sha, None, "verdict_ambiguous"
        return token, sha, None, None
    conditions = None
    if token == "CONDITIONAL" and tail.startswith(":"):
        parts = tuple(part.strip() for part in tail[1:].split(";"))
        if all(parts) and len(parts) == len(set(parts)):
            conditions = parts
    return token, sha, conditions, None


def note_line_is_bare_scoped_clear(raw, expected_sha):
    """True when ONE physical line is a bare, unquoted, SCOPED clearing verdict
    (`Verdict: PASS/APPROVED/CLEARED/RELEASED at <40-hex>`, or the same token
    leading its own line with the same scope) whose scope is the reviewed head.

    Shared by the #291 closing condition (the note's FINAL such line) and the
    #295 leading condition (the note's FIRST non-empty line): both treat
    withheld-phrase PROSE elsewhere in the note as descriptive — the explicit
    clear re-establishes consent."""
    text = decorate(raw)
    # Mask inline code exactly as verdicts_in does: a backticked verdict token is
    # documentation, never a decision (a backticked full SHA stays scope-visible).
    visible = re.sub(r"(`+)(.+?)\1",
                     lambda m: m[0] if re.fullmatch(HEX_SHA, m[2], re.I) else "\ufffc",
                     text)
    quoted = raw.startswith(("    ", "\t")) or raw.lstrip().startswith(">")
    label = LABEL.search(visible)
    if label and label.start() == 0:
        statement = label[1]
    elif LEADING.match(visible):
        statement = visible
    else:
        return False
    token, sha, _conditions, refusal = classify_statement(statement, quoted)
    if refusal is not None or token not in CLEARING or sha is None or quoted:
        return False
    # #293: scope-blindness fix. classify_statement() returns a lower-cased,
    # full 40-hex scope (a short/ambiguous scope already refused above), so a
    # case-insensitive equality against the reviewed head is the gate's own
    # normalisation — no other form reaches here.
    if expected_sha is None:
        return False
    return sha.lower() == expected_sha.lower()


def note_ends_with_bare_scoped_clear(lines, expected_sha):
    """#291 structural rule closing condition: True when the note's FINAL
    non-empty, non-fenced line is a bare, unquoted, SCOPED clearing verdict
    (`Verdict: PASS/APPROVED/CLEARED/RELEASED at <40-hex>`, or the same token
    leading its own line with the same scope) AND that scope is the reviewed
    head.

    #293 (BUG-253-FU): the closing clear must be scoped to the reviewed head.
    A clear at any other 40-hex SHA is NOT consent at this head, so it must not
    re-establish consent and suppress a genuine retraction. Before this check
    the helper only required `sha is not None`, so a note that retracted at the
    reviewed head but ended with a clear at an older head silently PROCEEDed
    (fail-open). Measured refusal for an off-head closing clear; the same-head
    case keeps the intended #291 behaviour. When `expected_sha` is None there
    is no head to compare against, so the closing condition does not hold
    (fail-closed: the prose line still classifies).

    When this holds, a consent+withhold prose line earlier in the note is
    DESCRIPTIVE — the explicit final clear re-establishes consent — so it must
    not open a HOLD record. This helper is consulted ONLY for the prose branch
    of verdicts_in; a WITHHOLDING *token* line (`## HOLD`) is never affected, so
    a real HOLD followed by a bare PASS still fails closed as multi-distinct.
    """
    last = None
    for raw, fenced in lines:
        if fenced or not raw.strip():
            continue
        last = raw
    if last is None:
        return False
    return note_line_is_bare_scoped_clear(last, expected_sha)


def parse_ts(value):
    if not isinstance(value, str) or not value.strip():
        return None
    try:
        ts = datetime.fromisoformat(value.strip().replace("Z", "+00:00"))
    except ValueError:
        return None
    return ts if ts.tzinfo is not None else None


def withheld_prose(statement):
    """#188: True only when the statement's ONLY verdict property is a
    consent-withholding phrase in prose — no leading verdict token, hence no
    token or scope of its own. classify_statement() classifies exactly these
    as HOLD; for the MR author they are honest status prose ("No approval or
    merge action taken.", "approval withheld on CI"), not a reviewer's consent
    record. Token-led statements (`## HOLD`, `Verdict: BLOCKED`) and scoped
    verdicts are never matched here, so the exemption cannot hide them."""
    return LEADING.match(statement) is None and WITHHELD_PHRASE.search(statement) is not None


def pipeline_scoped_withhold(text):
    """#190b precision (Maya !245 note 130376): True only when the withheld
    phrase and the pipeline-pending qualifier share ONE sentence (split on
    sentence punctuation). An incidental red-pipeline mention in a separate
    clause or sentence never scopes a withhold for an unrelated reason — that
    withhold still fails closed."""
    for sentence in re.split(r"[.;!?]", text):
        if WITHHELD_PHRASE.search(sentence) and PIPELINE_PENDING.search(sentence):
            return True
    return False


# #295/#242 (remedy for Maya HOLD note 164205): prose after a leading scoped
# clear is descriptive ONLY when it grammatically says the withhold is over —
# the lifted-withhold construction ("no longer withheld") with the marker
# ADJACENT to the withhold word, or a withhold scoped to a DIFFERENT full
# 40-hex head (definitionally about another head). A bare-word proximity list
# swallowed live withholds ("The earlier concern is addressed; approval
# withheld for now." — maya probes P05/P06/P07/P10), so temporal words are
# never accepted on their own.
_PRIOR_STATE_LIFTED = re.compile(
    r"(?i)(?:no\s+longer|not\s+any\s+longer)\s+"
    r"(?:withheld|withholding|withholds|hold)"
    r"|(?:withheld|withholding)\s+no\s+longer")


_CONSENT_NOUN_RE = re.compile(
    r"(?i)\b(?:approvals?|consents?|verdicts?|sign[- ]?offs?)\b")
_WITHHOLD_WORD = re.compile(
    # #295 (Maya HOLD 164343, Grace HOLD 164342): the accounting unit is the
    # withhold WORD itself — including the base verb "withhold" (Grace
    # N2b/N3: "I withhold my approval for Y" was never accounted) and the
    # bare verb "hold" (Maya M1b: "I no longer hold my approval" — and its
    # live twin "I hold my approval for Y" must not be unaudited). Cost,
    # accepted and documented: benign "on hold" prose in a note that LEADS
    # with a scoped clear now withholds too — the safe direction.
    r"(?i)\b(withheld|withholding|withholds|withhold|hold)\b")
_LIFTED_BEFORE = re.compile(r"(?i)(no\s+longer|not\s+any\s+longer)\s*$")
_LIFTED_AFTER = re.compile(r"(?i)^\s+no\s+longer\b")


def _describes_prior_state(text, expected_sha=None):
    """#295/#242 (Maya HOLD 164343 + Grace HOLD 164342 remedies): True when
    EVERY withhold-word occurrence in the paragraph is lifted or
    different-head-scoped, with TIGHT LOCAL ADJACENCY:

      1. lifted — the marker ends immediately before the word ("no longer
         withheld", "not any longer withheld") or "no longer" opens
         immediately after it ("withheld no longer"); the #242 evidence
         shape; or
      2. scoped to a DIFFERENT full 40-hex head — the word is immediately
         followed by "at <other-sha>" ("approval withheld at <sha-b>" is
         definitionally about another head; a SHA merely cited later in the
         sentence — "until the fix reviewed at <sha> lands" — is NOT the
         withhold's scope).

    A windowed search reached a NEIGHBOURING occurrence's construction (the
    N2b/N3/N4 bridge), so the adjacency is local by construction. Every
    withhold word is accounted — including consent-object-less sentences
    ("However, still withholding on the new billing defect", Maya M3), which
    the WITHHELD_PHRASE filter used to skip. Semicolons, periods, colons,
    exclamation and question marks all bound a sentence; a comma-joined mix
    inside one sentence keeps the live occurrence withholding (fail closed)."""
    if not WITHHELD_PHRASE.search(text) and not _WITHHOLD_WORD.search(text):
        return False
    # #295 (Maya 164664 R8-H1/H2): descriptiveness requires at least ONE
    # accounted occurrence. A keep-back whose folded shape is a withholding
    # TOKEN (ВLOCKED, ΚONDITIONAL, ϹHANGES REQUESTED) or a retraction-word
    # lookalike (witΗeld) contains NO scanned withhold word — a vacuous True
    # here classified it descriptive and swallowed it. No occurrences = live.
    saw_occurrence = False
    for sentence in re.split(r"[.;!?]", text):
        for wmatch in _WITHHOLD_WORD.finditer(sentence):
            saw_occurrence = True
            before = sentence[max(0, wmatch.start() - 24):wmatch.start()]
            after = sentence[wmatch.end():wmatch.end() + 70]
            if _LIFTED_BEFORE.search(before) or _LIFTED_AFTER.search(after):
                continue
            sm = re.match(r"(?i)^\s+at\s+(" + HEX_SHA + r")\b", after)
            if sm and expected_sha and sm.group(1).lower() != expected_sha.lower():
                # #295 (Grace HOLD 164367 class C, Maya N4/N9 + 164389 F1): the
                # different-head scope counts as descriptive ONLY when it ends
                # the SENTENCE — checked against the FULL sentence remainder,
                # not the truncated window (a 26-space pad pushed "and here
                # pending the new scan" out of a 70-char window and the scope
                # looked sentence-final). Nothing but closing punctuation may
                # follow the SHA.
                tail = sentence[wmatch.end() + sm.end():]
                if re.fullmatch(r"[\s.,;:!?)\]]*", tail):
                    continue
            return False
    return saw_occurrence


def _annotate(notes_out, kind, line_no, excerpt):
    """#295 machine-readable annotation channel: the gate REPORTS what it
    ignored (and where a prose withhold came from) instead of staying silent —
    silence on ignored verdict-like text was indistinguishable from absence
    (#267). The excerpt is whitespace-collapsed, inline-code-masked (a code
    span's content must never reach the VERDICT-NOTE/[DETAIL] surface — Maya
    HOLD 164205 G8), and truncated to <=60 chars. Annotation lines are
    documentation printed after the gate's decision line and are never consent
    evidence."""
    if notes_out is None:
        return
    text = re.sub(r"(`+)(.+?)\1",
                  lambda m: m[0] if re.fullmatch(HEX_SHA, m[2], re.I) else "\ufffc",
                  excerpt or "")
    text = re.sub(r"\s+", " ", text).strip()
    notes_out.append({"kind": kind, "line": line_no, "excerpt": text[:60]})


def verdicts_in(lines, author_is_mr_author=False, author_prose_exempt=False,
                expected_sha=None, notes_out=None):
    """Yield (token, sha, conditions, refusal) per verdict statement found in
    the note's (line, fenced) pairs. Bare `Verdict` labels consume the next
    non-empty line as the statement; inline code spans are masked with a
    sentinel so a backticked `PASS` can never clear; a label embedded in prose
    (label.start() != 0) marks the statement quoted, so it can never clear.

    #188: when `author_is_mr_author` is set, the WITHHELD_PHRASE prose branch
    yields no record (the MR author's own status prose is not reviewer
    consent). Every other branch is unchanged.

    #219: when `author_prose_exempt` is set, the same prose branch yields no
    record for a NON-roster author who is not the MR author either — ordinary
    technical commentary ("No approval, merge, or state change performed.",
    orion !307 note 130054) is not reviewer consent and never refuses
    verdict_unknown_reviewer. Explicit verdict forms (leading token,
    `Verdict:` label, scope clause) are unaffected and still fail closed; a
    roster reviewer's prose still withholds (#222).

    #190a (line anchoring): a CLEARING token only opens a verdict at the
    statement-leading position. Once a note has produced an explicit clean
    clear, a later clearing-token line (line-initial OR embedded in a
    `Verdict:` label) is a restatement in prose, not a second verdict — the
    !243 note 130017/130075 shape, a `Verdict: PASS at <sha>` line followed by
    "Approved at the head SHA." That trailing sentence used to record a second
    (ambiguous) record and make the note un-clearable. A later WITHHOLDING
    token is never suppressed, so a mixed PASS/HOLD note still fails closed as
    multi-distinct.

    #190b (pipeline-pending scoping): once a note has produced an explicit
    verdict statement, a withheld-phrase prose line that is explicitly scoped
    to a pipeline-pending qualifier ("... pipeline remains failed ... so no
    approval is cast at this head", apex !648 note 129980) is a CI-qualified
    statement, not a second HOLD. A note that LEADS with a withhold phrase is
    classified exactly as before.

    #293 (BUG-253-FU): `expected_sha` is the reviewed head. It threads into the
    #291 closing-clear condition so a final bare scoped clear re-establishes
    consent ONLY when its scope equals the reviewed head; a clear at any other
    head never suppresses a retraction. Callers without a head (the #235
    `--scan-body` probe) pass None, which keeps the prose line classified
    (the probe reports the token, warn-only)."""
    pending = False
    seen_clear = False
    explicit_seen = False
    # `lines` is normally a generator (note_lines); the closing-condition helper
    # must inspect it too, so materialise it once to avoid consuming it.
    lines = list(lines)
    # #292 (BUG-253-FU) paragraph join: a PARAGRAPH — consecutive non-blank,
    # non-fenced lines — is ONE statement for withheld-phrase matching, so a
    # hard-wrapped retraction whose consent object and withhold word land on
    # separate physical lines still withholds. The join feeds the WITHHELD_PHRASE
    # prose branch below, so every prose consumer inherits it unchanged: the
    # #188 author-prose exemption, the #219 non-roster prose rule, the #222
    # roster-reviewer prose rule, and the #291 final-bare-clear closing
    # condition (which still keys off the FINAL statement's scope — the
    # closing clear must be the note's final line; an earlier paragraph never
    # re-establishes consent). Verdict-token parsing (LEADING/LABEL/BARE_LABEL)
    # stays line-anchored so an explicit blocking token is classified exactly as
    # before; fences and inline code spans are never joined.
    para_of, para_start = paragraph_texts(lines, notes_out=notes_out)
    prose_para_done = set()
    # #291 structural closing condition: when the note's FINAL non-empty line is
    # a bare scoped clearing verdict, a consent+withhold PROSE line is descriptive
    # (the explicit final clear re-establishes consent) and must not open a HOLD.
    # Token-led withholding (`## HOLD`) is deliberately NOT suppressed by this.
    ends_bare_clear = note_ends_with_bare_scoped_clear(lines, expected_sha)
    # #295 (#242): the note's FIRST non-empty line being a bare scoped clear
    # makes later withheld-phrase prose DESCRIPTIVE — but only when that prose
    # actually REFERENCES the prior withholding as past/lifted (a prior-state
    # marker near the withhold word). A fresh conditional withhold after a
    # leading clear ("Approval withheld until the security addendum lands",
    # B25/D14) still withholds: the marker gate keeps the fail-closed
    # direction, and #242's evidence shape ("the earlier HOLD was resolved")
    # is exactly a prior-state reference. Token-led withholding (`## HOLD`)
    # is never affected.
    starts_bare_clear = False
    for raw, fenced in lines:
        if fenced or not raw.strip():
            continue
        starts_bare_clear = note_line_is_bare_scoped_clear(raw, expected_sha)
        break
    for idx, (raw, fenced) in enumerate(lines):
        if fenced:
            if pending:
                yield None, None, None, "verdict_ambiguous"
                pending = False
            # #267: verdict-like text inside a fence is documentation — the
            # gate must SAY it ignored it rather than reporting absence.
            if raw.strip() and (LEADING.match(decorate(raw)) or LABEL.search(raw)
                                or WITHHELD_PHRASE.search(raw)):
                _annotate(notes_out, "ignored-fenced", idx + 1, raw)
            continue
        if not raw.strip() or re.match(r"^\s*(?:AUTHORIZATION|Superseded|Durable)\s*:", raw, re.I):
            continue
        text = decorate(raw)
        quoted = raw.startswith(("    ", "\t")) or raw.lstrip().startswith(">")
        # Mask inline code: a backticked token is documentation, never a
        # decision; a backticked full SHA is still scope-visible via the
        # dedicated clause handling in classify_statement.
        visible = re.sub(r"(`+)(.+?)\1",
                         lambda m: m[0] if re.fullmatch(HEX_SHA, m[2], re.I) else "\ufffc",
                         text)
        if BARE_LABEL.fullmatch(visible) and not pending:
            pending = True
            continue
        label = LABEL.search(visible)
        if label:
            statement = label[1]
            # Grace !211 126119: an embedded label (label.start() != 0)
            # whose tail does not BEGIN with a recognised verdict token is
            # prose about a verdict, not a verdict statement — its tail used
            # to record a spurious verdict_ambiguous that made a note carrying
            # a valid verdict line multi-distinct. Ignore it. When the tail
            # DOES begin with a recognised token, keep the quoted treatment:
            # an embedded statement can withhold but never clear.
            if label.start() != 0 and not LEADING.match(statement):
                continue
            if label.start() != 0:
                # #190a: an embedded CLEARING restatement is prose after an
                # explicit clear — never a second verdict. Embedded
                # WITHHOLDING tokens stay quoted statements (B11).
                embedded = LEADING.match(statement)
                if " ".join(embedded[1].upper().split()) in CLEARING and seen_clear:
                    continue
            quoted |= label.start() != 0
        elif pending or LEADING.match(visible):
            statement = visible
        elif LEADING.match(text.lstrip("`\"'\u201c\u2018")):
            # A verdict-token-shaped line whose leading token exists ONLY inside
            # inline code (masking erased it from the visible text) is
            # documentation: ignore it and say so (#267). A token wrapped in
            # plain quotation marks is NOT a code span: it still refuses
            # (quoted tokens can withhold but never clear, and an ambiguous
            # refusal is the fail-closed reading).
            if LEADING.match(visible):
                # unreachable in practice (caught by the earlier branch), kept
                # fail-closed: treat as an ambiguous statement.
                yield None, None, None, "verdict_ambiguous"
                continue
            if text.lstrip().startswith("`") and not author_is_mr_author:
                _annotate(notes_out, "ignored-inline", idx + 1, raw)
                continue
            yield None, None, None, "verdict_ambiguous"
            continue
        elif WITHHELD_PHRASE.search(para_of[idx]) or (
                starts_bare_clear and _WITHHOLD_WORD.search(para_of[idx])):
            # "approval withheld" is an unambiguous consent-withholding phrase
            # even when it is not in the canonical verdict position (house
            # style: "*OFFLINE PASS; approval withheld on CI.*"). Fail closed.
            # #292: the search runs over the whole PARAGRAPH (para_of[idx]),
            # not one physical line, so a hard-wrapped retraction still matches.
            # #295 (Maya HOLD 164343 remedy b): with a LEADING bare scoped
            # clear, ANY withhold-word paragraph is examined — including
            # consent-object-less keep-backs ("However, still withholding on
            # the new billing defect") that the WITHHELD_PHRASE structural
            # rule used to skip; the per-word accounting then decides live
            # (withhold) vs lifted (descriptive). Without a leading clear the
            # structural rule is unchanged.
            # Emit at most one prose record per paragraph.
            pkey = para_start[idx]
            if pkey in prose_para_done:
                continue
            prose_para_done.add(pkey)
            # #291 closing condition: if the note's FINAL non-empty line is a bare
            # scoped clearing verdict, this consent+withhold PROSE is descriptive
            # (the explicit final clear re-establishes consent) — no HOLD record.
            # Token-led withholding never reaches this branch (it is classified
            # by the LEADING/LABEL paths above), so a real `## HOLD` is untouched.
            if ends_bare_clear or (starts_bare_clear
                                   and _describes_prior_state(para_of[idx],
                                                              expected_sha)):
                # #291 the FINAL bare scoped clear re-establishes consent;
                # #295 (#242) a LEADING bare scoped clear does too — but only
                # for prose that SAYS the withhold is over ("no longer
                # withheld", or a withhold scoped to a different head).
                # Anything else still withholds (fail closed) and is
                # annotated below. Token-led withholding (`## HOLD`) is never
                # affected.
                if starts_bare_clear:
                    _annotate(notes_out, "descriptive-withheld-prose",
                              idx + 1, para_of[idx])
                continue
            # #190b: if the note already carries an explicit verdict and this
            # line scopes the withhold to a pipeline-pending qualifier, it is
            # commentary about CI, not a second verdict.
            if explicit_seen and PIPELINE_PENDING.search(para_of[idx]):
                # Precision (#190b, Maya !245 note 130376): an incidental
                # red-pipeline mention in a *different* sentence or clause must
                # not scope a withhold for an unrelated reason. The withheld
                # phrase and the pipeline qualifier must share one sentence.
                if not pipeline_scoped_withhold(para_of[idx]):
                    yield "HOLD", None, None, None
                    explicit_seen = True
                continue
            # #188: the MR author's own status prose ("No approval or merge
            # action taken.") is NOT a consent record — an author cannot
            # approve their own MR, so nothing consent-bearing is lost by
            # skipping this prose-only branch for that author.
            # #219: the same holds for a NON-roster author who is not the MR
            # author — ordinary technical commentary ("No approval, merge, or
            # state change performed.", orion !307 note 130054) is not
            # reviewer consent. Token-led or scoped verdicts from either still
            # reach the classifier and refuse exactly as before (the
            # `Verdict:` label path below is exempted for the MR author only,
            # #188), and a roster reviewer's prose still withholds (#222).
            if not author_prose_exempt:
                _annotate(notes_out, "prose-withhold", idx + 1, para_of[idx])
                yield "HOLD", None, None, None
                explicit_seen = True
            continue
        else:
            # #295 (Maya 164451 remedy c): a line whose FOLDED form would
            # classify but whose raw form does not (lookalike token lines,
            # e.g. fullwidth ＨＯＬＤ, Cyrillic НOLD) is never silent.
            # Asymmetric by design: a lookalike WITHHOLDING token withholds
            # (the safe direction); a lookalike CLEARING token NEVER clears —
            # folding the verdict-token path wholesale could bind a scope from
            # a confusable hex (consent manufacture), so lookalike clears are
            # annotated only.
            folded_line = _token_fold(visible)
            if folded_line != visible:
                # #295 (Maya 164569 remedy c / Grace 164388; corrected per
                # Maya 164664): EVERY fold-changed line is annotated. Silence
                # is structurally impossible for MAPPED classes; an UNMAPPED
                # homoglyph leaves the line unchanged (no fold, no annotation)
                # and is handled by extending the maps — the guarantee is over
                # mapped classes, not "any homoglyph".
                _annotate(notes_out, "lookalike-normalized", idx + 1, raw)
                fmatch = LEADING.match(folded_line)
                if fmatch and " ".join(fmatch[1].upper().split()) in WITHHOLDING:
                    # asymmetric: a lookalike WITHHOLDING token withholds;
                    # a lookalike CLEAR never clears (a folded verdict-token
                    # path could bind a scope from a confusable hex).
                    yield "HOLD", None, None, None
                    continue
                if fmatch or LABEL.search(folded_line) or BARE_LABEL.fullmatch(folded_line) \
                        or WITHHELD_PHRASE.search(folded_line):
                    continue
            continue
        pending = False
        # #188: the same withheld-phrase prose exemption for statements that
        # arrive via the `Verdict:`/bare-label path — classify_statement()
        # would classify these as HOLD only because WITHHELD_PHRASE matched
        # (no leading token, no scope). Token/scoped statements are untouched.
        # #291: the same prose statements are descriptive (not a HOLD) when the
        # note ends with a bare scoped clearing verdict.
        if withheld_prose(statement) and (author_is_mr_author or ends_bare_clear):
            continue
        token, sha, conditions, refusal = classify_statement(statement, quoted)
        # #190a: after an explicit clean clear, ANY later clearing-token line
        # — whether its tail is empty, scope-like prose, or otherwise
        # ambiguous — is prose restatement, never a second verdict. A
        # WITHHOLDING token is never suppressed, so a PASS/HOLD mix still
        # fails closed as multi-distinct.
        if token in CLEARING and seen_clear:
            continue
        # #267: a QUOTED clearing statement is ignored and reported — quoted
        # text can never clear (that is the standing rule), so the ambiguous
        # refusal only poisoned notes that quoted their own earlier verdict
        # line or documented waiver shapes. Quoted WITHHOLDING statements keep
        # withholding (fail-closed), and a NON-quoted ambiguous clear (e.g. a
        # bad scope clause on an unquoted line) still refuses.
        if quoted and token in CLEARING and not author_is_mr_author:
            _annotate(notes_out, "ignored-quoted-clear", idx + 1, raw)
            continue
        if refusal is None and token in CLEARING:
            seen_clear = True
            explicit_seen = True
        elif refusal is None:
            explicit_seen = True
        yield token, sha, conditions, refusal
    if pending:
        yield None, None, None, "verdict_ambiguous"


def authorization_matches(raw, reviewer, note_id, token, sha, conditions):
    """Structured authorization record (Marcus finding 2): one affirmative
    decision line binding the trusted author to the SPECIFIC verdict note
    (reviewer + note id + token + SHA), with per-condition discharge evidence
    for CONDITIONAL verdicts. Quoted examples (indented/fenced) never match
    because they never reach this matcher."""
    match = AUTH_LINE.fullmatch(raw)
    if not match or NEGATION.search(raw):
        return False
    if (match["reviewer"].lower(), match["id"], " ".join(match["verdict"].upper().split()),
            match["sha"].lower()) != (reviewer, str(note_id), token, sha):
        return False
    tail = match["tail"]
    if token != "CONDITIONAL":
        return not tail or bool(re.fullmatch(r" because \S.*", tail))
    if not conditions or not tail.startswith("; discharge "):
        return False
    discharged = set()
    for clause in tail.removeprefix("; discharge ").split("; discharge "):
        condition, arrow, evidence = clause.partition(" => ")
        if not arrow or condition not in conditions or condition in discharged:
            return False
        if ";" in evidence or not any(char.isalnum() for char in evidence):
            return False
        discharged.add(condition)
    return discharged == set(conditions)


def withdrawn(body):
    """True only for an affirmative, line-anchored withdrawal (B4).

    `Superseded:` must be line-anchored, must name a recognised verdict token,
    and must carry no negation/retention wording. `[superseded]` must occupy the
    whole line. A prose mention never withdraws.
    """
    for raw in body.splitlines():
        # #209: a blockquoted withdrawal marker (`> Superseded: ...`) is quoted
        # evidence, not an affirmative line-anchored marker. Quoted markers
        # never withdraw (fail-closed; self-heals via a fresh verdict note).
        if re.match(r"^[ \t]{0,3}>", raw):
            continue
        text = decorate(raw)
        if SUPERSEDED_TOKEN.match(text):
            return True
        if SUPERSEDED_LINE.match(text):
            if NEGATION.search(text) or RETENTION.search(text):
                continue
            after = text.split(":", 1)[1].strip() if ":" in text else ""
            if WITHHELD_PHRASE.search(after):
                return True
            has_token = any(
                re.search(r"(?i)(?<![A-Za-z])" + alt + r"(?![A-Za-z])", after)
                for alt in ("CHANGES[ \t]+REQUESTED", "CONDITIONAL", "BLOCKED",
                            "APPROVED", "APPROVE", "CLEARED", "RELEASED", "HOLD", "PASS"))
            if has_token:
                return True
    return False


def durable(body):
    """`Durable: yes` / whole-line `[durable]` makes a verdict non-withdrawable.

    Implemented rather than documented-but-dead (Grace W6): a durable hold can
    still be superseded by a later verdict from the same reviewer (latest wins),
    so this cannot deadlock the MR.
    """
    for raw in body.splitlines():
        text = decorate(raw)
        if re.match(r"(?i)^\[durable\][ \t]*[.!]?[ \t]*$", text):
            return True
        if re.match(r"(?i)^durable[ \t]*:[ \t]*(yes|true)[ \t]*[.!]?[ \t]*$", text):
            return True
    return False


def withdrawal_after(ordered, reviewer, created, note_id):
    """#233: True when a LATER note by the SAME author carries a valid §1.9.3
    withdrawal marker (same strict `withdrawn()` grammar: line-anchored,
    negation-free, retention-free, naming the retired token or whole-line
    `[superseded]`).

    Used ONLY for out-of-roster authors, whose LATEST STATE (not merely their
    latest verdict-bearing note) governs the provenance refusal: a valid
    withdrawal note retires the author's earlier verdict. Roster reviewers keep
    the §1.9.3 same-note rule byte-for-byte — their consent records are never
    retired by a separate note."""
    this_key = (created, note_id if isinstance(note_id, int) else 0)
    for later_created, later_id, later_lines, later_author in ordered:
        if later_author != reviewer:
            continue
        if (later_created, later_id if isinstance(later_id, int) else 0) <= this_key:
            continue
        body = "\n".join(raw for raw, fenced in later_lines if not fenced)
        if withdrawn(body):
            return True
    return False


def normalize_username(username):
    """GitLab username -> role name (grace.phanes / grace@phanes.ltd -> grace).
    Used for note authors AND for the --mr-author input, so both sides of the
    #188 author comparison normalise identically."""
    if not isinstance(username, str) or not username:
        return None
    return username.lower().split("@")[0].removesuffix(".phanes")


def author_of(note):
    author = note.get("author") if isinstance(note, dict) else None
    username = author.get("username") if isinstance(author, dict) else None
    return normalize_username(username)


def page_count(path):
    try:
        with open(path) as handle:
            notes = json.load(handle)
    except Exception:
        refuse("verdict_notes_malformed")
    if not isinstance(notes, list):
        refuse("verdict_notes_malformed")
    print(len(notes))


def scan_body(path):
    """#235 warn-only preflight. Report the distinct verdict tokens a single note
    body would classify as under the SAME grammar `verdicts_in` uses for the
    merge gate — so the post-time warning can never drift from the token set the
    gate actually enforces. Prints one token per line (e.g. PASS, HOLD) and
    nothing at all for a body with no verdict vocabulary. This mode is read-only:
    it never evaluates consent, never refuses, and never touches merge state."""
    try:
        with open(path) as handle:
            body = handle.read()
    except Exception:
        refuse("verdict_notes_malformed")
    seen = []
    for token, _sha, _conditions, _refusal in verdicts_in(note_lines(body), expected_sha=None):
        if token and token not in seen:
            seen.append(token)
    for token in seen:
        print(token)


def is_roster(agent):
    """#235 roster single-source probe (Grace !273 136696). Prints `1` when the
    normalised identity is a member of the authoritative ROSTER, `0` otherwise --
    including an empty, unknown or unresolvable value. Always exits 0: this is a
    read-only membership probe for the `mr-comment` post-time warning, so a
    missing or odd value must degrade the guard (warn if the body carries
    vocabulary), never abort the caller's post. It reads no notes and mutates no
    state, and it introduces no second copy of the roster -- ROSTER above is the
    only list of reviewer names."""
    print("1" if normalize_username(agent) in ROSTER else "0")


def main():
    args = sys.argv[1:]
    if args and args[0] == "--page-count":
        page_count(args[1])
        return
    if args and args[0] == "--scan-body":
        scan_body(args[1])
        return
    if args and args[0] == "--is-roster":
        is_roster(args[1] if len(args) > 1 else "")
        return
    # Condition C (#196, Emma 130446): disclosure-only mode for `mr-status`.
    self_verdicts_only = False
    if args and args[0] == "--self-verdicts-only":
        self_verdicts_only = True
        args = args[1:]
    if len(args) < 2:
        refuse("verdict_notes_malformed")
    expected_sha = args[0].lower()
    # #188: optional --mr-author <username>. The merge path passes the MR's
    # API-reported author; only that author's WITHHELD_PHRASE prose is
    # exempted from verdict classification (see withheld_prose()). Absent or
    # unparseable -> None -> the strict pre-#188 classification applies.
    mr_author = None
    page_paths = []
    index = 1
    while index < len(args):
        if args[index] == "--mr-author":
            if index + 1 >= len(args):
                refuse("verdict_notes_malformed")
            mr_author = normalize_username(args[index + 1])
            index += 2
            continue
        page_paths.append(args[index])
        index += 1
    if not page_paths:
        refuse("verdict_notes_malformed")
    notes = []
    for path in page_paths:
        try:
            with open(path) as handle:
                page = json.load(handle)
        except Exception:
            refuse("verdict_notes_malformed")
        if not isinstance(page, list):
            refuse("verdict_notes_malformed")
        notes.extend(page)
    if len(notes) > NOTE_CAP:
        refuse("verdict_notes_truncated")
    ordered = []
    for note in notes:
        if not isinstance(note, dict):
            refuse("verdict_notes_malformed")
        if note.get("system") is True:
            continue
        created = parse_ts(note.get("created_at"))
        if created is None:
            refuse("verdict_notes_malformed")
        raw = note.get("body")
        if not isinstance(raw, str):
            refuse("verdict_notes_malformed")
        ordered.append((created, note.get("id"), list(note_lines(raw)), author_of(note)))
    ordered.sort(key=lambda item: (item[0], item[1] if isinstance(item[1], int) else 0))

    latest = {}
    # #233: latest verdict state per OUT-OF-ROSTER author. The provenance
    # refusal (`verdict_unknown_reviewer`) is evaluated only after latest-state
    # classification (withdrawal inertness first), so a validly withdrawn
    # out-of-roster verdict statement is inert and never refuses — mirroring
    # the latest-state semantics roster reviewers already get. These authors
    # never add consent (a withdrawal never supplies consent, #209).
    out_of_roster = {}
    # #196: roster-member MR authors' own verdict statements are excluded from
    # the reviewer verdict set and surfaced as SELF_VERDICT records so that
    # author self-approval can never clear (or block) a gate silently.
    # Condition A (Emma 130446): a WITHHOLDING self-verdict additionally
    # REFUSES unless a later emma-authored override note clears it at the
    # exact reviewed head (§1.9.4 AUTHORIZATION grammar), or a later clearing
    # self-verdict from the same author supersedes it (latest wins).
    self_verdicts = []
    # #295/#267: machine-readable report of what the classifier IGNORED
    # (fenced / inline-code / quoted verdict-like text) and where each
    # withheld-phrase prose record came from. Printed after the decision line
    # as VERDICT-NOTE records — documentation, never consent evidence.
    annotations = []
    for created, note_id, lines, reviewer in ordered:
        # #188: only the MR author's own withheld-phrase prose is exempt; every
        # other author (including a note author that cannot be resolved) is
        # classified strictly.
        author_is_mr_author = mr_author is not None and reviewer == mr_author
        # #219: a NON-roster note author who is not the MR author gets the same
        # prose-only exemption — implementer-role commentary ("No approval,
        # merge, or state change performed.", orion !307 note 130054) is not
        # consent evidence and never refuses verdict_unknown_reviewer.
        # Provenance-guarded like #188: both the MR author and the note author
        # must resolve (an unresolvable author leaves the exemption inert and
        # classification strict), the note author must differ from the MR
        # author, and must sit outside ROSTER — a roster reviewer's prose
        # always classifies (#222). Explicit verdict forms (leading token,
        # `Verdict:` label, scope clause) never reach this flag.
        author_prose_exempt = author_is_mr_author or (
            mr_author is not None and reviewer is not None
            and reviewer not in ROSTER)
        records = list(verdicts_in(lines, author_is_mr_author, author_prose_exempt,
                                   expected_sha, notes_out=annotations))
        for ann in annotations:
            if "note" not in ann:
                ann["note"] = note_id
        if not records:
            continue
        if author_is_mr_author and reviewer in ROSTER:
            # #196: an author who is also on the reviewer roster cannot be the
            # consenting reviewer for their own MR (#238: grace.phanes authored
            # and cleared the same MR). Their statements neither clear nor
            # withhold AS CONSENT; they are reported so the attempt is visible,
            # and the reviewer-coverage gate requires independent exact-head
            # approvals.
            # #196 scope (#245 round 2, Grace 130987): a self-verdict obeys the
            # same scope rule as a reviewer verdict — a scoped self-verdict
            # binds only the named head, a scope-less one binds every head. A
            # self-verdict whose statements are all scoped to other heads does
            # not bind the reviewed head, so it neither blocks nor clears here
            # (fixes the fail-open supersede AND the symmetric over-refusal).
            scopes = {sha for _t, sha, _c, _r in records}
            if expected_sha not in scopes and None not in scopes:
                continue
            tokens_seen = sorted({token for token, _s, _c, _r in records if token})
            withholding = any(token in WITHHOLDING for token, _s, _c, _r in records)
            reasons_seen = {reason for _t, _s, _c, reason in records}
            # #214 (Grace 131827 residual): do NOT drop the bare (unconditional)
            # CONDITIONAL record before the ambiguity comparison. Filtering with
            # `and c` made a note mixing a bare `## CONDITIONAL` with a
            # conditioned `## CONDITIONAL: list A` reduce to ["list A"], so an
            # emma override discharging list A cleared it — while the identical
            # non-author shape refuses verdict_ambiguous (the reviewer path
            # compares EVERY record's condition value, None included). Compare
            # over all CONDITIONAL records, bare ones included.
            cond_records = [c for t, _s, c, _r in records if t == "CONDITIONAL"]
            # #245 round 3 (Marcus 131264 must-fix 2): the self-verdict path must
            # fail closed on the SAME ambiguity shapes as the non-author path.
            # Reducing several CONDITIONAL records to the FIRST condition list
            # let an emma override that discharges only list A silently drop
            # list B, while the non-author path refuses that shape as
            # verdict_ambiguous. Multi-token, multi-scope and multi-condition-
            # list self-verdicts are therefore ambiguous: no override can clear
            # them (single-token / single-condition-list grammar only).
            self_reason = None
            if len(tokens_seen) > 1 or "verdict_ambiguous" in reasons_seen:
                self_reason = "verdict_ambiguous"
            elif len(scopes) > 1 or "verdict_scope_ambiguous" in reasons_seen:
                self_reason = "verdict_scope_ambiguous"
            elif cond_records and any(other != cond_records[0] for other in cond_records):
                self_reason = "verdict_ambiguous"
            conditions = cond_records[0] if cond_records else None
            self_verdicts.append((created, note_id, reviewer,
                                  tuple(tokens_seen), frozenset(scopes),
                                  conditions, withholding, self_reason))
            continue
        scopes = {sha for _t, sha, _c, _r in records}
        if len(scopes) == 1 and None not in scopes and expected_sha not in scopes:
            # Every statement in this note is scoped to a different head: the
            # note does not bind the current head (older-head verdict).
            continue
        tokens = {token for token, _s, _c, _r in records}
        reasons = {reason for _t, _s, _c, reason in records}
        token, _s, conditions, _ = records[0]
        reason = None
        if len(tokens) > 1 or "verdict_ambiguous" in reasons:
            reason = "verdict_ambiguous"
        elif len(scopes) > 1 or "verdict_scope_ambiguous" in reasons:
            reason = "verdict_scope_ambiguous"
        elif any(other != conditions for _, _, other, _ in records):
            reason = "verdict_ambiguous"
        if reviewer not in ROSTER:
            # #233: do NOT refuse here. The provenance refusal must fire only
            # after the author's LATEST verdict state is classified (§1.9.3
            # withdrawal inertness), so a validly withdrawn out-of-roster
            # verdict statement — same-note line-anchored negation-free
            # `Superseded:`/`[superseded]` marker, `Durable: yes`/`[durable]`
            # still blocking withdrawal — renders the verdict inert instead of
            # leaving an unmergeable tombstone (orion !361 note 135411). The
            # refusal itself is evaluated in the phase below, ONLY for an
            # ACTIVE out-of-roster verdict statement.
            text = "\n".join(raw for raw, fenced in lines if not fenced)
            out_of_roster[reviewer] = (created, note_id, token, conditions, reason, text, "explicit-token")
            continue
        text = "\n".join(raw for raw, fenced in lines if not fenced)
        # Determine cause: prose-only-withhold when no explicit verdict form
        # (leading token, `Verdict:` label, or bare `Verdict` label) is present
        # and the HOLD arises solely from the withheld-phrase prose branch.
        # Cross-references §1.9.5's MR-author prose exemption: that exemption
        # is status-reporting-only, never consent; here the classification
        # cause is recorded so the refusal names it (issue #222).
        def _explicit_form(raw):
            visible = decorate(raw)
            return bool(LEADING.match(visible) or LABEL.search(visible)
                        or BARE_LABEL.fullmatch(visible))
        prose_only_withhold = (token == "HOLD" and reason is None
                               and not any(_explicit_form(raw)
                                           for raw, fenced in lines if not fenced))
        cause = "prose-only-withhold" if prose_only_withhold else "explicit-token"
        latest[reviewer] = (created, note_id, token, conditions, reason, text, cause)

    def emit_self_verdicts():
        for _c, self_note, self_reviewer, self_tokens, _scopes, _cond, _withholding, _reason in self_verdicts:
            print("SELF_VERDICT",
                  str(self_note) if self_note is not None else "unknown",
                  self_reviewer or "unknown",
                  " ".join(self_tokens) if self_tokens else "ambiguous")

    # Condition C (#196, Emma 130446): `mr-status` asks for the disclosure
    # records only. This mode never evaluates verdicts (an unrelated reviewer
    # HOLD must not suppress the self-verdict disclosure), and it never refuses
    # on Condition A (it is a report, not a merge).
    if self_verdicts_only:
        emit_self_verdicts()
        return

    # #233: latest-state classification precedes the provenance refusal. The
    # out-of-roster authors' LATEST verdict state is evaluated FIRST, in the
    # same order the collection loop observed (created_at, then note-id), so
    # the refusal precedence is unchanged (an out-of-roster refusal still
    # fires before any roster-evaluation refusal, exactly as the pre-#233
    # collection-time refusal did).
    #
    # A valid §1.9.3 withdrawal (same-note line-anchored, negation-free,
    # retention-free `Superseded:` marker naming the retired token, or a
    # whole-line `[superseded]`) makes the verdict INERT: it neither refuses
    # nor consents. `Durable: yes`/`[durable]` still blocks withdrawal (W6).
    # A later verdict note from the same author replaces the state (latest
    # wins) and re-activates the classification, so a re-posted verdict after
    # a withdrawal refuses exactly as an original active verdict does. Only
    # an ACTIVE out-of-roster verdict statement reaches the provenance
    # refusal; a withdrawn one is not an unmergeable tombstone.
    for reviewer, (created, note_id, token, conditions, reason, text, cause) in sorted(out_of_roster.items()):
        retired = withdrawn(text) or withdrawal_after(ordered, reviewer, created, note_id)
        if retired and not durable(text):
            continue
        refuse("verdict_unknown_reviewer", note_id or "unknown", reviewer or "unknown")

    # #209: consent is positive evidence. While applying the pre-existing
    # refusals unchanged, track which roster reviewers demonstrably consent at
    # the exact reviewed head: a recognised clearing token (also reported as a
    # CLEARING record for the #190 coverage gate) or an authorized CONDITIONAL
    # discharge (§1.9.4). A withdrawal removes a verdict record — a retired
    # PASS is no more consent than a retired HOLD. If that set is empty, the
    # absence check after Condition A refuses `verdict_absent`.
    clearing_records = []
    consent = set()
    for reviewer, (created, note_id, token, conditions, reason, text, cause) in sorted(latest.items()):
        if reason:
            refuse(reason, note_id or "unknown")
        if withdrawn(text) and not durable(text):
            continue
        if token in CLEARING:
            # #190 AC2: a clearing exact-head verdict satisfies a triggered
            # reviewer even without a GitLab approval. Report it as a CLEARING
            # record; the merge path passes the reviewer set to the
            # approvals/trigger gate.
            clearing_records.append((reviewer, note_id, token))
            consent.add(reviewer)
            continue
        untrusted = None
        cleared = False
        for auth_created, auth_id, lines, author in ordered:
            if auth_created <= created:
                continue
            if not any(authorization_matches(raw, reviewer, note_id, token, expected_sha, conditions)
                       for raw, fenced in lines if not fenced):
                continue
            if author in {MERGE_AUTHORITY, reviewer}:
                cleared = True
                break
            untrusted = (auth_id or "unknown", author or "unknown")
        if cleared:
            consent.add(reviewer)
            continue
        if untrusted is not None:
            refuse("verdict_authorization_untrusted", *untrusted)
        if token == "CONDITIONAL":
            refuse("verdict_conditional_undischarged", note_id or "unknown", reviewer)
        if cause == "prose-only-withhold":
            detail = next((a for a in annotations
                           if a.get("note") == note_id
                           and a.get("kind") == "prose-withhold"), None)
            if detail is not None:
                # #295/#242: the refusal diagnostic names WHERE the withhold
                # came from. Stderr, not the machine refusal line: the refusal
                # contract stays 3-field (note, reviewer) and the operator
                # still sees the phrase and line on the merge path.
                print("[DETAIL] #242 withheld phrase at note %s line %d: %s"
                      % (note_id or "unknown", detail["line"], detail["excerpt"]),
                      file=sys.stderr)
            refuse("verdict_prose_only_withhold", note_id or "unknown", reviewer)
        refuse("verdict", note_id or "unknown", reviewer, token)

    # Condition A (#196, Emma 130446): a WITHHOLDING self-verdict blocks the
    # merge unless a LATER emma-authored override note clears that specific
    # note at the exact reviewed head. Clearing self-verdicts never block.
    for created, self_note, self_reviewer, self_tokens, self_scopes, self_conditions, withholding, self_reason in self_verdicts:
        if not withholding:
            continue
        # Defensive re-check: an off-head self-verdict does not bind the
        # reviewed head (already dropped at collection, kept for clarity).
        if None not in self_scopes and expected_sha not in self_scopes:
            continue
        # Latest wins within the author's own self-verdict notes, but ONLY when
        # the later clearing self-verdict is scope-consistent with the reviewed
        # head (unscoped or scoped to expected_sha): an off-head clear cannot
        # supersede an in-scope withholding.
        # #217 D2: the later note must itself be a VALID clearing verdict —
        # same strict classifier as the reviewer path. Any validity defect
        # (qualified `PASS: pending checks`, `PASS because ...`, quoted/
        # backticked token, multi-token/multi-scope/multi-condition-list) means
        # NO supersession: the original withholding record stands, the merge
        # stays refused naming the original note, and the defective note is
        # surfaced on stderr instead of being silently dropped.
        superseded = False
        defective_supersedes = []
        for later_created, later_note, later_reviewer, later_tokens, later_scopes, _lc, _lw, later_reason in self_verdicts:
            if later_reviewer != self_reviewer or later_created <= created:
                continue
            if not any(t in CLEARING for t in later_tokens) and later_reason is None:
                continue
            if None not in later_scopes and expected_sha not in later_scopes:
                continue
            if later_reason is None:
                superseded = True
            else:
                defective_supersedes.append(
                    (later_note, later_reviewer, later_tokens, later_reason))
        if superseded:
            continue
        for defect_note, defect_reviewer, defect_tokens, defect_reason in defective_supersedes:
            # Surface the defective candidate on stderr alongside the existing
            # SELF_VERDICT echo contract; stdout stays a single refusal line
            # (the classifier output contract is exact-line REFUSE).
            print("SELF_VERDICT_DEFECTIVE",
                  str(defect_note) if defect_note is not None else "unknown",
                  defect_reviewer or "unknown",
                  " ".join(defect_tokens) if defect_tokens else "ambiguous",
                  defect_reason,
                  file=sys.stderr)
        # #245 round 3 (Marcus 131264 must-fix 2): an ambiguous self-verdict note
        # (multi-token, multi-scope, or several CONDITIONAL records with
        # different condition lists) cannot be matched by the single-token /
        # single-condition-list AUTHORIZATION grammar. Fail closed exactly as
        # the non-author path does, so an override that discharges only one of
        # two condition lists can NEVER clear the note.
        if self_reason:
            refuse(self_reason, str(self_note) if self_note is not None else "unknown")
        cleared = False
        untrusted = None
        # A multi-token self-verdict note cannot be matched by the single-token
        # AUTHORIZATION grammar; fail closed (no override can apply).
        if len(self_tokens) == 1:
            for auth_created, auth_id, auth_lines, auth_author in ordered:
                if auth_created <= created:
                    continue
                if not any(authorization_matches(raw, self_reviewer, self_note,
                                                 self_tokens[0], expected_sha, self_conditions)
                           for raw, fenced in auth_lines if not fenced):
                    continue
                if auth_author == MERGE_AUTHORITY:
                    cleared = True
                    break
                untrusted = (auth_id or "unknown", auth_author or "unknown")
        if cleared:
            continue
        if untrusted is not None:
            refuse("verdict_authorization_untrusted", *untrusted)
        refuse("verdict_self_author_withheld",
               str(self_note) if self_note is not None else "unknown",
               self_reviewer or "unknown",
               " ".join(self_tokens) if self_tokens else "ambiguous")

    # #209: verdict ABSENCE is fail-closed. Consent is positive evidence: with
    # no recognised clearing verdict and no authorized CONDITIONAL discharge at
    # this exact head, the MR is mergeable and CI may be green but no roster
    # reviewer has consented at the reviewed SHA (author self-verdicts are
    # excluded from `latest` by #196 and never count). Refuse with a distinct
    # reason so the refusal is diagnosable and never reported as an ambiguity.
    if not consent:
        refuse("verdict_absent", expected_sha)

    print("PROCEED")
    # #267: report what the classifier ignored instead of staying silent —
    # silence was indistinguishable from absence. These lines are
    # documentation after the decision; the shell consumers match only the
    # exact PROCEED/REFUSE/CLEARING/SELF_VERDICT prefixes.
    for ann in annotations:
        print("VERDICT-NOTE", ann["kind"], "note", ann["note"], "line",
              ann["line"], "--", ann["excerpt"])
    for clearing_reviewer, clearing_note, clearing_token in clearing_records:
        print("CLEARING", clearing_reviewer,
              str(clearing_note) if clearing_note is not None else "unknown",
              clearing_token)
    emit_self_verdicts()


try:
    main()
except SystemExit:
    raise
except Exception:
    refuse("verdict_gate_error")
PYVERDICT
}


cmd_mr_merge() {
  local agent=emma
  if [[ -n "${3:-}" && "${3:-}" != -* ]]; then
    agent="$3"
  fi
  validate_agent "$agent" || return 1
  identity_audit_run "mr-merge" "$agent" "${1:-} !${2:-}" cmd_mr_merge_impl "$@"
}

cmd_mr_merge_impl() {
  local project_path="${1:-}"
  local mr_iid="${2:-}"
  local agent=emma expected_sha="" automation_id=""
  local allow_failed_pipeline=0 pipeline_override_arg=""
  local substitute_reviewer="" substitute_reason=""
  local reviewer_exception="" reviewer_exception_hours="" reviewer_exception_control=""
  reject_merge_deletion "$@" || return 1

  [[ -n "$project_path" ]] || { echo "[ERROR] Project path required" >&2; return 1; }
  # #190d: argument-order disambiguation — an integer in the project slot with
  # a known agent name in the IID slot means the caller transposed the order
  # (`mr-merge <iid> <agent> ...`). Report the correct order instead of a
  # misleading "Unknown agent" diagnostic. Checked BEFORE the IID shape so the
  # transposed call is never reported as a malformed IID.
  if [[ "$project_path" =~ ^[1-9][0-9]*$ && -n "${AGENT_IDS[$mr_iid]:-}" ]]; then
    echo "[ERROR] argument order: use mr-merge <project> <iid> [agent]" >&2
    return 1
  fi
  [[ "$mr_iid" =~ '^[1-9][0-9]*$' ]] || { echo "[ERROR] MR IID must be a positive integer" >&2; return 1; }
  shift 2
  if [[ $# -gt 0 && "$1" != -* ]]; then
    agent="$1"
    shift
  fi
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --keep-source-branch|--preserve-worktree)
        # Accepted for compatibility; immediate merge always preserves.
        shift ;;
      --sha|--expect-sha)
        [[ -z "$expected_sha" ]] || { echo "[ERROR] Supply --sha or --expect-sha only once" >&2; return 1; }
        if [[ ! "${2:-}" =~ '^[0-9a-fA-F]{40}$' ]]; then
          echo "[ERROR] $1 must be a full 40-character hexadecimal SHA-1" >&2
          return 1
        fi
        expected_sha="${2:l}"
        shift 2 ;;
      --verdict-gate)
        # #173 (Marcus !211 125836): accepted for backward compatibility only.
        # Verdict evaluation is unconditional on this path; omission can never
        # bypass the consent gate.
        shift ;;
      --i-understand-failed-pipeline)
        # #138 gap 2: explicit acknowledgement required to merge while the
        # head pipeline is definitively FAILED (the !1297 incident merged
        # with a red pipeline; see the gate below for the enforced scope).
        allow_failed_pipeline=1
        shift ;;
      --automation-id)
        # #278: merge attribution. An automation with merge authority
        # self-declares its provenance with this flag; the record is emitted as
        # a [MERGE-RECORD] merged-by line in the merge output and appended to
        # the MR as a note. Optional — an interactive session's invoking session
        # id (identity-audit session chain) is the default attribution — but a
        # self-declared automation id takes precedence over the ambient session.
        [[ -z "$automation_id" ]] || { echo "[ERROR] Supply --automation-id only once" >&2; return 1; }
        if [[ -z "${2:-}" || "${2:-}" == -* || ! "${2:-}" =~ '^[A-Za-z0-9._-]{1,128}$' ]]; then
          echo "[ERROR] --automation-id must be a single token (letters, digits, dot, underscore, hyphen; 1..128 chars) so it can never smuggle record text" >&2
          return 1
        fi
        automation_id="$2"
        shift 2 ;;
      --substitute-reviewer)
        # #190c / Maya !245 note 130376: the ONE sanctioned way to change the
        # security-reviewer requirement for this merge. Explicit on the command
        # line (never ambient), a named reviewer and a recorded reason, echoed
        # into the merge record, and refused for the merge authority (emma) or
        # the MR author (checked again in the gate against the API-reported
        # author). Ambient OELITE_SECURITY_REVIEWERS may only ADD reviewers.
        [[ -z "$substitute_reviewer" ]] || { echo "[ERROR] Supply --substitute-reviewer only once" >&2; return 1; }
        local sub_named="${2:-}" sub_reason="${3:-}"
        if [[ -z "$sub_named" || -z "$sub_reason" || "$sub_named" == -* || "$sub_reason" == -* ]]; then
          echo "[ERROR] --substitute-reviewer requires <named> <reason> (both required, reason recorded in the merge record)" >&2
          return 1
        fi
        if [[ "$sub_reason" == *$'\n'* || "$sub_reason" == *$'\r'* ]]; then
          echo "[ERROR] --substitute-reviewer reason must be a single line" >&2
          return 1
        fi
        validate_agent "$sub_named" || return 1
        if [[ "$sub_named" == emma ]]; then
          echo "[ERROR] --substitute-reviewer refuses: the substitute reviewer cannot be the merge authority (emma). No merge attempted." >&2
          return 1
        fi
        # #217 D1: non-roster names are not acceptable. validate_agent only
        # checks the 12-agent identity list; the substitute requirement must
        # resolve to a verdict-roster member (grace/maya/olivia/marcus/felix).
        # Enforced here at parse AND again inside the gate against the
        # API-reported MR author.
        if ! is_verdict_substitute "$sub_named"; then
          echo "[ERROR] --substitute-reviewer refuses: '$sub_named' is not a verdict-roster reviewer (valid: ${(j:, :)VERDICT_SUBSTITUTE_ROSTER}). No merge attempted." >&2
          return 1
        fi
        substitute_reviewer="$sub_named"
        substitute_reason="$sub_reason"
        shift 3 ;;
      --reviewer-exception)
        # #190 AC4 (Emma #190 note 132808): the ONE sanctioned, time-bounded,
        # recorded waiver of a triggered reviewer's unavailability. emma-only
        # (mr_merge_validate_agent refuses any other caller before any request).
        # It waives reviewer UNAVAILABILITY only: it can never convert a stale
        # approval, a missing verdict or an ambiguous note into consent, never
        # overrides a recorded withholding verdict, never waives the security
        # reviewer on a security-triggered path, and never persists past the
        # 24h window. Every accepted exception is echoed and durably appended
        # to the MR as `[MERGE-RECORD] EXCEPTION reviewer=<name> until=<UTC>
        # control=<text>` and is bound to the reviewed SHA.
        [[ -z "$reviewer_exception" ]] || { echo "[ERROR] Supply --reviewer-exception only once" >&2; return 1; }
        local exc_reviewer="${2:-}" exc_hours="${3:-}" exc_control="${4:-}"
        if [[ -z "$exc_reviewer" || "$exc_reviewer" == -* ]]; then
          echo "[ERROR] --reviewer-exception requires <reviewer> <hours> <compensating-control>" >&2
          return 1
        fi
        if [[ ! "$exc_hours" =~ '^[1-9][0-9]*$' ]]; then
          echo "[ERROR] --reviewer-exception <hours> must be a positive integer number of hours (absent, non-integer or non-positive windows are refused)." >&2
          return 1
        fi
        if (( exc_hours > 24 )); then
          echo "[ERROR] --reviewer-exception window ${exc_hours}h exceeds the 24h maximum; a reviewer exception is always time-bounded and never persists beyond 24h." >&2
          return 1
        fi
        if [[ -z "$exc_control" || "$exc_control" == -* ]]; then
          echo "[ERROR] --reviewer-exception requires non-empty compensating-control text (an empty or absent control is refused)." >&2
          return 1
        fi
        if [[ "$exc_control" == *$'\n'* || "$exc_control" == *$'\r'* ]]; then
          echo "[ERROR] --reviewer-exception compensating-control text must be a single line." >&2
          return 1
        fi
        validate_agent "$exc_reviewer" || return 1
        if [[ "$exc_reviewer" == emma ]]; then
          echo "[ERROR] --reviewer-exception refuses: the merge authority (emma) cannot be the waived reviewer. No merge attempted." >&2
          return 1
        fi
        reviewer_exception="$exc_reviewer"
        reviewer_exception_hours="$exc_hours"
        reviewer_exception_control="$exc_control"
        shift 4 ;;
      *) echo "[ERROR] Unknown option: $1" >&2; return 1 ;;
    esac
  done
  [[ -n "$expected_sha" ]] || { echo "[ERROR] Supply --expect-sha or --sha <full 40-hex SHA> from the reviewed source commit." >&2; return 1; }
  mr_merge_validate_agent "$agent" "$mr_iid" || return 1

  # #278: merge attribution. The invoking session id is captured from the
  # identity-audit session chain (OPENCODE_SESSION_ID / CLAUDE_* /
  # OELITE_SESSION_ID — the same resolution and sanitisation the durable
  # identity audit uses); an automation self-declares with --automation-id,
  # which takes precedence over the ambient session. Nothing is mandatory:
  # with neither source present the merge proceeds and the record says so, so
  # existing callers never break and an unattributed merge is visible, not
  # silent.
  local merged_by_kind="" merged_by_id="" attribution_record=""
  local merge_session
  merge_session=$(identity_audit_session)
  if [[ -n "$automation_id" ]]; then
    merged_by_kind="automation"
    merged_by_id="$automation_id"
  elif [[ -n "$merge_session" && "$merge_session" != "-" ]]; then
    merged_by_kind="interactive-session"
    merged_by_id="$merge_session"
  fi
  if [[ -n "$merged_by_kind" ]]; then
    attribution_record="[MERGE-RECORD] merged-by $merged_by_kind $merged_by_id"
  fi

  local encoded_path endpoint pat observed_sha data merge_http state merge_verified_post_hoc
  encoded_path=$(url_encode_path "$project_path") || return 1
  endpoint="/projects/$encoded_path/merge_requests/$mr_iid"
  pat=$(get_pat "$agent") || return 1
  # #172: bind the merge to the authenticated PAT identity before any MR request.
  local -A merge_pat_users=()
  assert_pat_identity_binding "$agent" "$pat" || return 1

  if ! api_get "$endpoint" "$pat" || [[ "$_API_STATUS" != 200 ]] ||
      ! observed_sha=$(printf '%s' "$_API_RESPONSE" | mr_merge_response_sha); then
    echo "[ERROR] MR !$mr_iid source HEAD could not be verified (HTTP ${_API_STATUS:-unknown}): expected SHA $expected_sha; observed SHA unavailable. No merge sent." >&2
    return 1
  fi
  if [[ "$observed_sha" != "$expected_sha" ]]; then
    echo "[ERROR] MR !$mr_iid source HEAD moved: expected SHA $expected_sha; observed SHA $observed_sha. Review the new head before merging." >&2
    return 1
  fi

  # #165 fail-closed preflight: exact-head CI, then an independent approval
  # bound to the current head, both verified live at merge time. Evidence is
  # never assumed from approvals_required=0 or the approved boolean.
  local mr_json="$_API_RESPONSE" gate_mr_file gate_approvals_file gate_changes_file verdict
  gate_mr_file=$(mktemp) || return 1
  gate_approvals_file=$(mktemp) || return 1
  gate_changes_file=$(mktemp) || return 1
  printf '%s' "$mr_json" > "$gate_mr_file"
  # #188: the MR author's own status notes are status prose, not reviewer
  # consent — pass the author down so the verdict classifier can exempt ONLY
  # that author's withheld-phrase prose. An empty result (missing/malformed
  # author) leaves the exemption inert (strict classification, fail closed).
  local gate_mr_author
  gate_mr_author=$(printf '%s' "$mr_json" | mr_merge_author_username) || gate_mr_author=""
  # #190c: the substitution is refused when the named reviewer resolves to the
  # MR author, and — defensively — when the merge identity is the MR author.
  # (mr-merge is emma-only, so the latter cannot normally occur.)
  if [[ -n "$substitute_reviewer" ]]; then
    local mr_author_role="${gate_mr_author%%@*}"
    mr_author_role="${${mr_author_role%.phanes}:l}"
    if [[ -n "$mr_author_role" && "$mr_author_role" == "$agent" ]]; then
      echo "[ERROR] --substitute-reviewer refuses: the merge identity ($agent) is the MR author; the author cannot relax the security requirement on their own MR. No merge sent." >&2
      return 1
    fi
    if [[ -n "$mr_author_role" && "$mr_author_role" == "$substitute_reviewer" ]]; then
      echo "[ERROR] --substitute-reviewer refuses: '$substitute_reviewer' is the MR author and cannot be the security reviewer on their own change. No merge sent." >&2
      return 1
    fi
  fi

  if [[ $allow_failed_pipeline -eq 1 ]]; then
    pipeline_override_arg="allow_failed_pipeline"
  fi
  verdict=$(mr_merge_gate ci "$gate_mr_file" "$pipeline_override_arg")
  if [[ "$verdict" != PROCEED* ]]; then
    mr_merge_gate_refuse "$mr_iid" "$expected_sha" "$verdict" "$gate_mr_file" "$gate_approvals_file" "$gate_changes_file"
    return 1
  fi
  if [[ "$verdict" == *'failed_override'* ]]; then
    echo "[WARN] MR !$mr_iid head pipeline is FAILED at the reviewed SHA $expected_sha; merging on the explicit --i-understand-failed-pipeline override (status-axis only, issue #138). The failed verdict was verified against the exact reviewed SHA, and the independent-approval check remains enforced." >&2
  fi

  if ! api_get "$endpoint/approvals" "$pat" || [[ "$_API_STATUS" != 200 ]]; then
    mr_merge_gate_refuse "$mr_iid" "$expected_sha" "REFUSE approvals_http (HTTP ${_API_STATUS:-unknown})" "$gate_mr_file" "$gate_approvals_file" "$gate_changes_file"
    return 1
  fi
  printf '%s' "$_API_RESPONSE" > "$gate_approvals_file"

  # #190c reviewer-coverage evidence: the MR diff must be read to decide
  # whether the security-relevant path rule applies. Malformed or unavailable
  # diff evidence fails closed.
  if ! api_get "$endpoint/changes" "$pat" || [[ "$_API_STATUS" != 200 ]]; then
    mr_merge_gate_refuse "$mr_iid" "$expected_sha" "REFUSE changes_http (HTTP ${_API_STATUS:-unknown})" "$gate_mr_file" "$gate_approvals_file" "$gate_changes_file"
    return 1
  fi
  printf '%s' "$_API_RESPONSE" > "$gate_changes_file"

  # #190/#196 gate order: the verdict gate runs first so its CLEARING records
  # can satisfy a triggered reviewer (AC2: exact-head approval OR clearing
  # exact-head verdict), then the approvals/trigger gate runs with that
  # evidence. Neither gate writes anything; the merge PUT comes after both.
  # (#173 verdict gate is mandatory and unconditional on this path.)
  local gate_notes_dir gate_notes_file verdict_verdict page page_file page_count
  gate_notes_dir=$(mktemp -d) || return 1
  # W5: guarantee cleanup even if the embedded classifier exits non-zero.
  trap 'rm -rf "$gate_notes_dir"' EXIT
  page=1
  while (( page <= 10 )); do
    gate_notes_file="$gate_notes_dir/page-$page.json"
    if ! api_get "$endpoint/notes?per_page=100&page=$page&sort=asc&order_by=created_at" "$pat" || [[ "$_API_STATUS" != 200 ]]; then
      echo "[ERROR] MR !$mr_iid verdict notes could not be fetched (HTTP ${_API_STATUS:-unknown}); consent cannot be verified at the reviewed SHA $expected_sha. No merge sent." >&2
      trap - EXIT; rm -rf "$gate_notes_dir"; return 1
    fi
    printf '%s' "$_API_RESPONSE" > "$gate_notes_file"
    page_count=$(mr_merge_verdict_gate --page-count "$gate_notes_file" 2>/dev/null) || page_count=0
    # Grace !211 126119 (secondary): the probe prints its refusal text with
    # exit 0, so a malformed notes body surfaced here as a non-numeric token;
    # the unguarded arithmetic emitted a zsh bad-math error, skipped the loop
    # break, fetched all ten pages and misreported the cause as the 1000-note
    # cap. Validate the token numerically and fail closed with the accurate
    # malformed-evidence diagnostic before any arithmetic.
    if [[ ! "$page_count" =~ ^[0-9]+$ ]]; then
      echo "[ERROR] MR !$mr_iid verdict notes page probe returned malformed evidence (verdict_notes_malformed); consent cannot be verified (fail closed). No merge sent." >&2
      trap - EXIT; rm -rf "$gate_notes_dir"; return 1
    fi
    if (( page_count < 100 )); then
      break
    fi
    if (( page == 10 )); then
      echo "[ERROR] MR !$mr_iid verdict note history exceeds the 1000-note safety cap (10 full pages); later verdicts may exist and cannot be evaluated (fail closed). No merge sent." >&2
      echo "[HINT] Record human adjudication as an explicit authorization note that names the reviewer, the verdict token and the reviewed SHA $expected_sha, or trim the MR's note history, then re-run the merge." >&2
      trap - EXIT; rm -rf "$gate_notes_dir"; return 1
    fi
    page=$((page + 1))
  done
  verdict_verdict=$(mr_merge_verdict_gate "$expected_sha" --mr-author "$gate_mr_author" "$gate_notes_dir"/page-*.json)
  trap - EXIT
  rm -rf "$gate_notes_dir"
  if [[ "$verdict_verdict" != PROCEED* ]]; then
    local blocking_id blocking_reviewer blocking_verdict
    blocking_id=$(printf '%s' "$verdict_verdict" | awk '{print $3}')
    blocking_reviewer=$(printf '%s' "$verdict_verdict" | awk '{print $4}')
    blocking_verdict=$(printf '%s' "$verdict_verdict" | awk '{for (i = 5; i <= NF; i++) printf "%s%s", $i, (i < NF ? " " : "")}')
    case "$verdict_verdict" in
      REFUSE\ verdict_absent\ *)
        echo "[ERROR] MR !$mr_iid has NO recognised clearing verdict at the reviewed SHA $expected_sha: no independent reviewer (grace/maya/olivia/marcus/emma/felix) has recorded a clearing verdict for this exact head. Approvals may be required=0 and the pipeline may be green, but consent is absent — not ambiguous (verdict_absent, fail closed, #209). No merge sent." >&2
        echo "[HINT] Have an independent reviewer record a bare clearing verdict at this head, e.g. 'Verdict: PASS at exact head $expected_sha' (PASS/APPROVED/APPROVE/CLEARED/RELEASED). A withdrawn, expired-SHA or author-only note is not consent; --verdict-gate stays a compatibility no-op and cannot opt out of this check." >&2 ;;
      REFUSE\ verdict\ *)
        echo "[ERROR] MR !$mr_iid has an active $blocking_verdict verdict from $blocking_reviewer (note $blocking_id) at the reviewed SHA $expected_sha; the merge is not authorized. No merge sent." >&2
        if [[ -n "$reviewer_exception" && "$blocking_reviewer" == "$reviewer_exception" ]]; then
          echo "[ERROR] --reviewer-exception '$reviewer_exception' is refused: the named reviewer holds a recorded withholding verdict at $expected_sha. An exception waives reviewer unavailability only and cannot override a recorded withhold; only a later clearing verdict or the §1.9.4 AUTHORIZATION grammar can clear it. No merge sent."
        fi
        echo "[HINT] Obtain an explicit authorization note that postdates note $blocking_id and names $blocking_reviewer, the verdict $blocking_verdict and the reviewed SHA $expected_sha, or have $blocking_reviewer record a clearing verdict at this head." >&2
        echo "[HINT] A prose update does NOT clear a machine-readable verdict (#190e, !242 note 129913 vs 130145): the remedy is a bare 'Verdict: PASS at $expected_sha' line as $blocking_reviewer's LATEST note." >&2 ;;
      REFUSE\ verdict_conditional_undischarged\ *)
        echo "[ERROR] MR !$mr_iid has an active CONDITIONAL verdict from $blocking_reviewer (note $blocking_id) whose condition(s) are not discharged at the reviewed SHA $expected_sha; a CONDITIONAL verdict may only be cleared by an authorization that names the verdict note, the reviewer, the verdict token, the reviewed SHA, each condition and its discharge evidence (fail closed). No merge sent." >&2
        if [[ -n "$reviewer_exception" && "$blocking_reviewer" == "$reviewer_exception" ]]; then
          echo "[ERROR] --reviewer-exception '$reviewer_exception' is refused: the named reviewer holds an undischarged CONDITIONAL verdict at $expected_sha. An exception waives reviewer unavailability only and cannot override a recorded withhold; discharge every condition through the §1.9.4 AUTHORIZATION grammar first. No merge sent."
        fi
        echo "[HINT] Record: AUTHORIZATION: clears $blocking_reviewer CONDITIONAL note $blocking_id at $expected_sha; discharge <condition> => <evidence>[; discharge <condition> => <evidence> ...] — one clause per condition, authored by $blocking_reviewer or emma." >&2 ;;
      REFUSE\ verdict_scope_ambiguous\ *)
        echo "[ERROR] MR !$mr_iid note $blocking_id declares more than one reviewed SHA (or a non-full-length SHA) via the verdict scope clause; the verdict scope is ambiguous and the merge is refused (fail closed). No merge sent." >&2 ;;
      REFUSE\ verdict_unknown_reviewer\ *)
        echo "[ERROR] MR !$mr_iid carries a verdict statement from an author outside the reviewer roster (note $blocking_id, author $blocking_reviewer); verdict provenance is ambiguous and the merge is refused (fail closed). No merge sent." >&2
        echo "[HINT] The remedy is an edit by the note's own author: oelite-gitlab.sh mr-note-edit <project-path> $mr_iid $blocking_reviewer $blocking_id '<body without the verdict statement>' — keep the engineering assessment, remove only the verdict statement (no note deletion, no history rewrite). The post was never blocked, and the verdict roster then governs. The same remedy is printed as a [WARN] at post time by mr-comment (#235)." >&2 ;;
      REFUSE\ verdict_ambiguous\ *)
        echo "[ERROR] MR !$mr_iid note $blocking_id carries a qualified, quoted, mixed or otherwise non-unambiguous verdict statement; the latest verdict is ambiguous and the merge is refused (fail closed). No merge sent." >&2 ;;
      REFUSE\ verdict_prose_only_withhold\ *)
        echo "[ERROR] MR !$mr_iid has an active HOLD from $blocking_reviewer (note $blocking_id) at the reviewed SHA $expected_sha, classified as prose-only-withhold (verdict_prose_only_withhold): the note is not a verdict statement, but a roster reviewer's prose note binds as withholding at the current head. No merge sent." >&2
        # #295/#242: the python gate prints the withheld phrase and line to
        # stderr ([DETAIL] line) — the machine refusal stays 3-field.
        echo "[HINT] Remedy: $blocking_reviewer posts ONE bare scoped verdict as their latest note ('Verdict: PASS at $expected_sha' to clear, or '## HOLD: <reason> at $expected_sha' to keep the hold explicit), or Emma records a §1.9.4 AUTHORIZATION note. A prose update never clears a verdict; avoid verdict vocabulary in reviewer status notes (#222)." >&2 ;;
      REFUSE\ verdict_self_author_withheld\ *)
        echo "[ERROR] MR !$mr_iid carries a WITHHOLDING self-verdict (verdict_self_author_withheld): the MR author ($blocking_reviewer) records $blocking_verdict on their own MR (note $blocking_id) at the reviewed SHA $expected_sha; the author's own objection must be PO-overridden before merge. No merge sent." >&2
        echo "[HINT] A roster-member author's HOLD/BLOCKED/CHANGES REQUESTED/CONDITIONAL on their own MR blocks (#196 Condition A, Emma note 130446). The ONLY remedy is a later emma-authored override note that names the self-verdict note, the reviewer, the verdict token and the exact reviewed SHA: AUTHORIZATION: clears $blocking_reviewer $blocking_verdict note $blocking_id at $expected_sha (or the author posts a later clearing verdict at this head)." >&2 ;;
      REFUSE\ verdict_authorization_untrusted\ *)
        echo "[ERROR] MR !$mr_iid note $blocking_id is an authorization from an unauthorized author ($blocking_reviewer); only the withholding reviewer or emma may lift a verdict. No merge sent." >&2 ;;
      REFUSE\ verdict_notes_truncated)
        echo "[ERROR] MR !$mr_iid verdict note history is truncated at the safety cap; later verdicts may exist and cannot be evaluated (fail closed). No merge sent." >&2 ;;
      REFUSE\ verdict_notes_*)
        echo "[ERROR] MR !$mr_iid verdict notes evidence is unavailable or malformed ($verdict_verdict); consent cannot be verified (fail closed). No merge sent." >&2 ;;
      *)
        echo "[ERROR] MR !$mr_iid verdict gate could not be evaluated ($verdict_verdict); refusing (fail closed). No merge sent." >&2 ;;
    esac
    return 1
  fi
  # #196 (Emma 130446, Conditions A/B): a roster-member author's own verdict
  # statements are excluded from the consent set by the classifier; surface them
  # explicitly so a self-clear attempt is never silent. Withholding self-verdicts
  # refuse inside the classifier (Condition A) and never reach this merge path —
  # what reaches here is the CLEARING shape, which stays non-blocking. The
  # reviewer-coverage gate above independently requires distinct non-author
  # approvals, so this verdict cannot satisfy consent. Condition B: the marker
  # is echoed in this output block AND recorded in a GitLab note after the merge
  # is confirmed (see below).
  local -a self_verdict_lines=()
  local -a trigger_self_lines=()
  if printf '%s\n' "$verdict_verdict" | grep -q '^SELF_VERDICT '; then
    local self_line
    while IFS= read -r self_line; do
      [[ "$self_line" == SELF_VERDICT\ * ]] || continue
      self_verdict_lines+=("$self_line")
      set -- ${=self_line}
      echo "[WARN] MR !$mr_iid carries a self-author verdict (verdict_self_author): note ${2:-unknown} by ${3:-unknown} states ${4:-ambiguous} on the author's own MR; it is NOT counted as reviewer consent (#196)." >&2
    done <<< "$verdict_verdict"
  fi
  # #190c/AC2 approvals + triggered-reviewer gate, run AFTER the verdict gate so
  # a clearing exact-head verdict (CLEARING record) can satisfy a triggered
  # reviewer. The substitution is passed as the explicit flag-derived argv
  # parameter (#217 D1) — never read from the environment; the gate refuses an
  # ambient OELITE_SECURITY_REVIEWER_SUBSTITUTE that is not this flag value.
  gate_clearing_file=$(mktemp) || return 1
  printf '%s\n' "$verdict_verdict" | awk '$1 == "CLEARING" { print $2 }' > "$gate_clearing_file"
  # #217 D1 / Emma PO ruling (option A, this session): capture the inherited
  # ambient value BEFORE the flag-derived export. A non-empty ambient value that
  # differs from the explicit --substitute-reviewer flag (including when no flag
  # is passed) refuses with the same recorded line as the direct-gate and
  # readiness paths — no ambient value is ever silently overwritten, honoured,
  # or allowed to re-point the requirement. An ambient value exactly equal to
  # the flag value is the only sanctioned overlap (an ordinary recorded
  # substitution). The unset below leaves no residue for later calls.
  local ambient_substitute="${OELITE_SECURITY_REVIEWER_SUBSTITUTE:-}"
  if [[ -n "$ambient_substitute" && "$ambient_substitute" != "${substitute_reviewer:-}" ]]; then
    rm -f "$gate_clearing_file"
    mr_merge_gate_refuse "$mr_iid" "$expected_sha" "REFUSE substitute_reviewer_ambient $ambient_substitute" "$gate_mr_file" "$gate_approvals_file" "$gate_changes_file"
    return 1
  fi
  # #217 D1: the sanctioned value is passed explicitly as argv[6]; this export
  # keeps the documented flag-derived channel in sync with it.
  export OELITE_SECURITY_REVIEWER_SUBSTITUTE="${substitute_reviewer:-}"
  # #190 AC4: the exception names at most ONE triggered reviewer whose
  # unavailability is waived for this merge. It is passed to the approvals gate
  # (which refuses any security-path exception and keeps the two-approval floor
  # intact) and never to the verdict gate, so a recorded withhold always wins.
  export OELITE_REVIEWER_EXCEPTION="${reviewer_exception:-}"
  # #265: supply the new `.gitlab-ci.yml` so the classifier can map changed
  # lines to their containing jobs (empty -> classifier fires conservatively).
  local ci_new_file
  ci_new_file=$(fetch_ci_new_file "$encoded_path" "$expected_sha" "$pat" "$gate_changes_file")
  verdict=$(mr_merge_gate approvals "$gate_mr_file" "$gate_approvals_file" "$gate_changes_file" "$gate_clearing_file" "$substitute_reviewer" "$ci_new_file")
  [[ -n "$ci_new_file" ]] && rm -f "$ci_new_file"
  unset OELITE_SECURITY_REVIEWER_SUBSTITUTE
  unset OELITE_REVIEWER_EXCEPTION
  # #190c: the gate may emit audit records alongside the decision; the merge is
  # authorized ONLY by an exact PROCEED line (never by a prefix on other text).
  if ! printf '%s\n' "$verdict" | grep -qx 'PROCEED'; then
    rm -f "$gate_clearing_file"
    mr_merge_gate_refuse "$mr_iid" "$expected_sha" "$verdict" "$gate_mr_file" "$gate_approvals_file" "$gate_changes_file"
    return 1
  fi
  # Condition B / override audit: every override and substitution is printed as
  # a MERGE-RECORD line so it can be quoted into the durable merge-evidence note.
  local record_line
  while IFS= read -r record_line; do
    case "$record_line" in
      SECURITY_SUBSTITUTION\ *) set -- ${=record_line}
        echo "[MERGE-RECORD] security_reviewer_substitution: required=maya -> required=$2 (reason: ${substitute_reason:-none}; merge identity: $agent; flag: --substitute-reviewer)" ;;
      SECURITY_PATTERN_OVERRIDE\ *) set -- ${=record_line}
        shift
        echo "[MERGE-RECORD] security_pattern_override_added (widen-only): $*" ;;
      SECURITY_REVIEWER_OVERRIDE\ *) set -- ${=record_line}
        shift
        echo "[MERGE-RECORD] security_reviewer_override_added (widen-only; maya retained): $*" ;;
      TRIGGER-SELF\ *)
        # #247 (bug-231): a triggered rule bound its own MR author, who can never
        # supply independent review. The rule was removed for THIS MR with the
        # two-distinct non-author floor untouched; echo the named waiver into the
        # merge record so it is auditable rather than silent.
        trigger_self_lines+=("$record_line")
        echo "[MERGE-RECORD] $record_line (author is the bound reviewer; rule waived for this MR, two-distinct non-author approval floor unchanged)" ;;
    esac
  done <<< "$verdict"
  rm -f "$gate_clearing_file" "$gate_mr_file" "$gate_approvals_file" "$gate_changes_file"
  # #190 AC4: record the reviewer exception, then re-verify the reviewed head.
  # The exception is bound to the SHA observed at recording time: a push after
  # this point moves the head, so the merge is refused rather than carried
  # forward on a waiver issued for a different head. The PUT's sha
  # precondition remains the server-atomic guard.
  local exception_record="" exception_until="" exception_bound_sha=""
  if [[ -n "$reviewer_exception" ]]; then
    exception_until=$(python3 -c 'import sys, datetime
hours = int(sys.argv[1])
print((datetime.datetime.now(datetime.timezone.utc) + datetime.timedelta(hours=hours)).strftime("%Y-%m-%dT%H:%M:%SZ"))' "$reviewer_exception_hours") || exception_until="unknown"
    exception_bound_sha="$observed_sha"
    exception_record="[MERGE-RECORD] EXCEPTION reviewer=$reviewer_exception until=$exception_until control=$reviewer_exception_control"
    echo "$exception_record"
    # Re-read the MR: if the head moved after the exception was recorded, the
    # waiver belongs to the old head and the merge is refused (no PUT).
    if ! api_get "$endpoint" "$pat" || [[ "$_API_STATUS" != 200 ]]; then
      echo "[ERROR] MR !$mr_iid head could not be re-verified after recording the reviewer exception (HTTP ${_API_STATUS:-unknown}); the exception is bound to $exception_bound_sha. No merge sent." >&2
      return 1
    fi
    local exception_observed_sha
    exception_observed_sha=$(printf '%s' "$_API_RESPONSE" | mr_merge_response_sha) || exception_observed_sha=""
    if [[ "$exception_observed_sha" != "$expected_sha" ]]; then
      echo "[ERROR] MR !$mr_iid source HEAD moved after the reviewer exception was recorded: exception bound to $exception_bound_sha; observed SHA ${exception_observed_sha:-unavailable}. The waiver does not carry to the new head. No merge sent." >&2
      return 1
    fi
  fi
  # Only the SHA on the PUT can guard against a push after the read above.
  # The validated hex SHA needs no JSON escaping.
  data=$(printf '{"sha": "%s", "should_remove_source_branch": false, "squash": false, "auto_merge": false}' "$expected_sha")
  if ! api_put "$endpoint/merge" "$pat" "$data"; then
    echo "[ERROR] Merge request for MR !$mr_iid could not be verified: expected SHA $expected_sha; observed SHA unavailable after PUT. Check mr-status; no retry attempted; no cleanup or deletion performed." >&2
    return 1
  fi
  merge_http="$_API_STATUS"
  merge_verified_post_hoc=0
  if [[ "$merge_http" != 200 && "$merge_http" != 201 ]]; then
    # #282: GitLab answers the merge PUT with 405 Method Not Allowed when the MR
    # is ALREADY merged (the PUT landed but its response was lost, or a
    # concurrent merge won the race). Classifying every non-2xx PUT as failure
    # therefore reported "[ERROR] Failed to merge" for merges that verifiably
    # succeeded (origin-auth !1564 / !1565). Before failing, re-read the MR and
    # claim success ONLY when state=merged AND the source SHA is the reviewed
    # one. The PUT is NEVER retried and no success is reported without this
    # verified read-back — fail-closed semantics are unchanged.
    observed_sha=unavailable
    if [[ "$merge_http" == 405 ]] && api_get "$endpoint" "$pat" && [[ "$_API_STATUS" == 200 ]]; then
      local reread_state reread_sha
      reread_state=$(printf '%s' "$_API_RESPONSE" | json_scalar state '')
      reread_sha=$(printf '%s' "$_API_RESPONSE" | mr_merge_response_sha) || reread_sha=""
      observed_sha="${reread_sha:-unavailable}"
      if [[ "$reread_state" == merged && "$reread_sha" == "$expected_sha" ]]; then
        merge_verified_post_hoc=1
        state="merged"
        observed_sha="$reread_sha"
      fi
    fi
    if (( merge_verified_post_hoc == 0 )); then
      if [[ "$merge_http" == 409 ]] && api_get "$endpoint" "$pat" && [[ "$_API_STATUS" == 200 ]]; then
        # Diagnostic only; never use the refreshed HEAD for another merge PUT.
        observed_sha=$(printf '%s' "$_API_RESPONSE" | mr_merge_response_sha) || observed_sha=unavailable
      fi
      echo "[ERROR] Failed to merge MR !$mr_iid via PUT $endpoint/merge (HTTP $merge_http): expected SHA $expected_sha; observed SHA $observed_sha. No retry attempted; no cleanup performed." >&2
      if [[ "$merge_http" == 405 ]]; then
        echo "[HINT] 405 is only proof of failure when the MR is NOT merged at the reviewed SHA; re-read state (mr-status) before concluding. The merge PUT was not retried." >&2
      elif [[ "$merge_http" == 409 ]]; then
        echo "[HINT] GitLab rejected the source HEAD precondition. Review the current head before merging." >&2
      elif [[ "$merge_http" == 404 ]]; then
        echo "[HINT] Verify the MR IID and the agent's access to $project_path." >&2
      fi
      return 1
    fi
  fi

  if (( merge_verified_post_hoc == 0 )); then
    state=$(printf '%s' "$_API_RESPONSE" | json_scalar state '')
    observed_sha=$(printf '%s' "$_API_RESPONSE" | mr_merge_response_sha) || observed_sha=unavailable
  fi
  if [[ "$state" != merged || "$observed_sha" != "$expected_sha" ]]; then
    echo "[ERROR] Merge not confirmed for MR !$mr_iid: expected SHA $expected_sha; observed SHA $observed_sha. Check mr-status; no retry attempted; no cleanup performed." >&2
    return 1
  fi
  echo "[OK] MR !$mr_iid merged by $agent"
  echo "  State:      $state"
  echo "  Source SHA: $observed_sha"
  # AC (#282): surface the merge commit SHA for the audit record when the API
  # exposes it on the confirming JSON (PUT response or post-hoc re-read).
  local merge_commit_sha
  merge_commit_sha=$(printf '%s' "$_API_RESPONSE" | json_scalar merge_commit_sha '')
  if [[ -n "$merge_commit_sha" ]]; then
    echo "  Merge commit: $merge_commit_sha"
  fi
  if (( merge_verified_post_hoc == 1 )); then
    echo "  Verification: verified post-hoc (merge PUT returned HTTP 405; MR re-read as merged at the expected SHA; PUT not retried)"
  fi
  echo "  Source branch and local worktrees preserved."
  # #278: the attribution line is part of the merge output block AND the durable
  # merge record. The note body is fenced (documentation, never verdict
  # evidence) and value-free: the merged-by line and the merge identity only. A
  # failed note write cannot unmerge and is reported with the manual-record duty.
  if [[ -n "$attribution_record" ]]; then
    echo "  $attribution_record"
    local attr_payload attr_note_id
    attr_payload=$(python3 -c '
import json, sys
sha, record, agent = sys.argv[1], sys.argv[2], sys.argv[3]
body = (
    "## Merge record — attribution (#278)\n\n"
    "Merged at head `" + sha + "` by " + agent + ".\n\n"
    "```\n" + record + "\n```\n\n"
    "Recorded automatically by `oelite-gitlab.sh mr-merge`; the merged-by line is the "
    "attribution record (interactive-session = captured invoking session id; automation = "
    "self-declared --automation-id). Attribution requires no investigation and no session-history read."
)
print(json.dumps({"body": body}))
' "$expected_sha" "$attribution_record" "$agent" 2>/dev/null) || attr_payload=""
    if [[ -n "$attr_payload" ]] && api_post "$endpoint/notes" "$pat" "$attr_payload" &&
       [[ "$_API_STATUS" == "200" || "$_API_STATUS" == "201" ]]; then
      attr_note_id=$(printf '%s' "$_API_RESPONSE" | json_scalar id '')
      echo "  Attribution:    recorded in merge note ${attr_note_id:-unknown} (#278)"
    else
      echo "[WARN] MR !$mr_iid attribution merge note could not be recorded (HTTP ${_API_STATUS:-unknown}); the merge stands. Record the line above in the MR manually (#278)." >&2
    fi
  else
    echo "  Attribution:    not recorded (no invoking session id captured and no --automation-id given; #278)"
  fi
  if (( ${#self_verdict_lines[@]} > 0 )); then
    # Condition B (#196, Emma 130446): the SELF_VERDICT marker is part of this
    # merge output block, not stderr alone.
    local sv_line self_marker_text self_notes_payload sv_note_id
    self_marker_text=""
    for sv_line in "${self_verdict_lines[@]}"; do
      echo "  $sv_line"
      self_marker_text+="$sv_line"$'\n'
    done
    self_marker_text="${self_marker_text%$'\n'}"
    # Appended to the MR as a note so the marker is an auditable GitLab record
    # (a stderr WARN is not durable evidence). The body is value-free: note ids,
    # reviewer names and verdict tokens only.
    self_notes_payload=$(python3 -c '
import json, sys
sha, markers, agent = sys.argv[1], sys.argv[2], sys.argv[3]
body = (
    "## Merge record — self-verdict disclosure (#196 Conditions A/B; Emma note 130446)\n\n"
    "Merged at head `" + sha + "` by " + agent + ". The author self-verdict(s) below are excluded "
    "from reviewer consent (#196); the reviewer-coverage gate (two or more distinct non-author "
    "exact-head approvals, plus the security reviewer where a security-relevant path is touched) "
    "was verified at this head before the merge PUT.\n\n"
    "```\n" + markers + "\n```\n\n"
    "Recorded automatically by `oelite-gitlab.sh mr-merge` — Condition B requires the SELF_VERDICT "
    "marker in the merge record, not stderr alone."
)
print(json.dumps({"body": body}))
' "$expected_sha" "$self_marker_text" "$agent" 2>/dev/null) || self_notes_payload=""
    if [[ -n "$self_notes_payload" ]] && api_post "$endpoint/notes" "$pat" "$self_notes_payload" &&
       [[ "$_API_STATUS" == "200" || "$_API_STATUS" == "201" ]]; then
      sv_note_id=$(printf '%s' "$_API_RESPONSE" | json_scalar id '')
      echo "  SELF_VERDICT:   recorded in merge note ${sv_note_id:-unknown} (#196 Condition B)"
    else
      echo "[WARN] MR !$mr_iid SELF_VERDICT merge note could not be recorded (HTTP ${_API_STATUS:-unknown}); the merge stands. Record the SELF_VERDICT line(s) above in the MR manually (#196 Condition B)." >&2
    fi
  fi
  if [[ -n "$exception_record" ]]; then
    # #190 AC4: append the SAME exception line to the MR record so the waiver is
    # durable. It goes inside a fenced block: a fenced code block is never
    # verdict evidence (§1.9.1/§1.9.5), so caller-supplied control text can
    # never be classified as a reviewer verdict by the gate. A failed note write
    # cannot unmerge and is reported with the manual-record duty.
    local exc_notes_payload exc_note_id
    exc_notes_payload=$(python3 -c '
import json, sys
sha, record, agent = sys.argv[1], sys.argv[2], sys.argv[3]
body = (
    "## Merge record — reviewer exception (#190 AC4; Emma note 132808)\n\n"
    "Merged at head `" + sha + "` by " + agent + " under a time-bounded reviewer exception. "
    "The exception waives reviewer unavailability only; the two-approval coverage floor, the "
    "decision gate and every other gate were satisfied at this head. The fail-closed refusal "
    "rules (an already-recorded hold, security-path reviewer, head move after recording, >24h window) "
    "were enforced before the merge PUT.\n\n"
    "```\n" + record + "\n```\n\n"
    "Recorded automatically by `oelite-gitlab.sh mr-merge`; the waiver line is the durable record."
)
print(json.dumps({"body": body}))
' "$expected_sha" "$exception_record" "$agent" 2>/dev/null) || exc_notes_payload=""
    if [[ -n "$exc_notes_payload" ]] && api_post "$endpoint/notes" "$pat" "$exc_notes_payload" &&
       [[ "$_API_STATUS" == "200" || "$_API_STATUS" == "201" ]]; then
      exc_note_id=$(printf '%s' "$_API_RESPONSE" | json_scalar id '')
      echo "  EXCEPTION:      recorded in merge note ${exc_note_id:-unknown} (#190 AC4)"
    else
      echo "[WARN] MR !$mr_iid reviewer-exception merge note could not be recorded (HTTP ${_API_STATUS:-unknown}); the merge stands. Record the exception line above in the MR manually (#190 AC4)." >&2
    fi
  fi
  if (( ${#trigger_self_lines[@]} > 0 )); then
    # #247 (bug-231): the author-bound-reviewer waiver is part of the merge
    # output block AND the durable merge record, mirroring the SELF_VERDICT
    # control. The lines are fenced in the note so they are documentation, never
    # verdict evidence. A failed note write cannot unmerge.
    local ts_line ts_marker_text ts_notes_payload ts_note_id
    ts_marker_text=""
    for ts_line in "${trigger_self_lines[@]}"; do
      echo "  $ts_line"
      ts_marker_text+="$ts_line"$'\n'
    done
    ts_marker_text="${ts_marker_text%$'\n'}"
    ts_notes_payload=$(python3 -c '
import json, sys
sha, markers, agent = sys.argv[1], sys.argv[2], sys.argv[3]
body = (
    "## Merge record — author-bound triggered reviewer (#247; bug-231)\n\n"
    "Merged at head `" + sha + "` by " + agent + ". A triggered-reviewer rule bound the MR "
    "author, who can never supply independent consent (self-approvals and self-verdicts are "
    "excluded). The author was removed from that rule for this MR — a triggered-reviewer "
    "requirement binds an INDEPENDENT reviewer. The two-distinct non-author exact-head approval "
    "floor, the self-verdict exclusion and every OTHER triggered rule were unchanged and were "
    "verified at this head before the merge PUT; the security-path rule is never emptied.\n\n"
    "```\n" + markers + "\n```\n\n"
    "Recorded automatically by `oelite-gitlab.sh mr-merge`; the TRIGGER-SELF line is the durable waiver record."
)
print(json.dumps({"body": body}))
' "$expected_sha" "$ts_marker_text" "$agent" 2>/dev/null) || ts_notes_payload=""
    if [[ -n "$ts_notes_payload" ]] && api_post "$endpoint/notes" "$pat" "$ts_notes_payload" &&
       [[ "$_API_STATUS" == "200" || "$_API_STATUS" == "201" ]]; then
      ts_note_id=$(printf '%s' "$_API_RESPONSE" | json_scalar id '')
      echo "  TRIGGER-SELF:   recorded in merge note ${ts_note_id:-unknown} (#247)"
    else
      echo "[WARN] MR !$mr_iid TRIGGER-SELF merge note could not be recorded (HTTP ${_API_STATUS:-unknown}); the merge stands. Record the TRIGGER-SELF line(s) above in the MR manually (#247)." >&2
    fi
  fi
  return 0
}

cmd_mr_close() {
  local agent="${3:-emma}"
  validate_agent "$agent" || return 1
  identity_audit_run "mr-close" "$agent" "${1:-} !${2:-}" cmd_mr_close_impl "$@"
}

cmd_mr_close_impl() {
  local project_path="${1:-}"
  local mr_iid="${2:-}"
  local agent="${3:-emma}"

  [[ -z "$project_path" ]] && { echo "[ERROR] Project path required" >&2; return 1; }
  [[ -z "$mr_iid" ]] && { echo "[ERROR] MR IID required" >&2; return 1; }

  validate_agent "$agent" || return 1

  local encoded_path
  encoded_path=$(url_encode_path "$project_path")

  local pat
  pat=$(get_pat "$agent")

  # Close the MR via PUT /merge_requests/:iid with state_event=close
  local data
  data=$(python3 -c "import json; print(json.dumps({'state_event': 'close'}))")

  api_put "/projects/$encoded_path/merge_requests/$mr_iid" "$pat" "$data"

  if [[ "$_API_STATUS" == "200" ]] || [[ "$_API_STATUS" == "201" ]]; then
    local state
    state=$(printf '%s' "$_API_RESPONSE" | json_get "state" "")
    echo "[OK] MR !$mr_iid closed by $agent"
    echo "  State: $state"
  else
    echo "[ERROR] Failed to close MR !$mr_iid (HTTP $_API_STATUS)" >&2
    echo "$_API_RESPONSE" >&2
    return 1
  fi
}

# ── #276: mr-reopen — sanctioned inverse of mr-close ────────────────────────
# Closing an MR discards review context, and the only prior recovery path was
# a local, unauditable copy of the wrapper. This verb restores the sanctioned
# interface: state_event=reopen via the same endpoint/PAT/attribution pattern
# as mr-close. It never merges, retries, changes approvals or records a
# verdict — consent must be rebuilt separately after a reopen.
cmd_mr_reopen() {
  local agent="${3:-emma}"
  validate_agent "$agent" || return 1
  identity_audit_run "mr-reopen" "$agent" "${1:-} !${2:-}" cmd_mr_reopen_impl "$@"
}

cmd_mr_reopen_impl() {
  local project_path="${1:-}"
  local mr_iid="${2:-}"
  local agent="${3:-emma}"

  [[ -z "$project_path" ]] && { echo "[ERROR] Project path required" >&2; return 1; }
  [[ -z "$mr_iid" ]] && { echo "[ERROR] MR IID required" >&2; return 1; }

  validate_agent "$agent" || return 1

  local encoded_path pat
  encoded_path=$(url_encode_path "$project_path")
  pat=$(get_pat "$agent")

  # Read the current state first: merged is terminal and opened is a no-op, so
  # neither should issue a write.
  api_get "/projects/$encoded_path/merge_requests/$mr_iid" "$pat"

  if [[ "$_API_STATUS" != "200" ]]; then
    echo "[ERROR] Failed to read MR !$mr_iid (HTTP $_API_STATUS)" >&2
    api_error_hint "$_API_STATUS" "$project_path"
    return 1
  fi

  local state_before sha_before
  state_before=$(printf '%s' "$_API_RESPONSE" | json_get "state" "")
  sha_before=$(printf '%s' "$_API_RESPONSE" | json_get "sha" "")

  case "$state_before" in
    merged)
      echo "[ERROR] MR !$mr_iid is merged; a merged MR cannot be reopened" >&2
      return 1
      ;;
    opened)
      echo "[OK] MR !$mr_iid is already open; nothing to do"
      echo "  State: $state_before"
      echo "  Head:  $sha_before"
      return 0
      ;;
    closed) ;;
    *)
      echo "[ERROR] MR !$mr_iid is in unexpected state '$state_before'; refusing to reopen" >&2
      return 1
      ;;
  esac

  local data
  data=$(python3 -c "import json; print(json.dumps({'state_event': 'reopen'}))")

  api_put "/projects/$encoded_path/merge_requests/$mr_iid" "$pat" "$data"

  if [[ "$_API_STATUS" != "200" ]] && [[ "$_API_STATUS" != "201" ]]; then
    echo "[ERROR] Failed to reopen MR !$mr_iid (HTTP $_API_STATUS)" >&2
    api_error_hint "$_API_STATUS" "$project_path"
    return 1
  fi

  local state_after sha_after
  state_after=$(printf '%s' "$_API_RESPONSE" | json_get "state" "")
  sha_after=$(printf '%s' "$_API_RESPONSE" | json_get "sha" "")

  # Fail closed if the API did not actually reopen the MR, or if the head moved
  # (a reopen must restore the same head, never silently point at another one).
  if [[ "$state_after" != "opened" ]]; then
    echo "[ERROR] MR !$mr_iid did not reopen (state='$state_after'); verify manually" >&2
    return 1
  fi
  if [[ -n "$sha_before" && "$sha_after" != "$sha_before" ]]; then
    echo "[ERROR] MR !$mr_iid head changed during reopen ($sha_before -> $sha_after); verify manually" >&2
    return 1
  fi

  echo "[OK] MR !$mr_iid reopened by $agent"
  echo "  State: $state_after"
  echo "  Head:  $sha_after"
  echo "  Note:  reopen records no approval or verdict; consent must be recorded separately"
}

# ── #230: issue-audit linkage + pagination ──────────────────────────────────
# The post-merge issue audit must detect an OPEN issue whose linked merge
# request was MERGED. Two defects made it unreliable (#230):
#   1. close linkage was a keyword regex ('Closes #N') only — GitLab's own
#      close relation (GET .../merge_requests/:iid/closes_issues) and the
#      Refs/Part-of/branch reference forms were ignored; and
#   2. the merged-MR scan was a single per_page=100 request (truncated).
# This implementation paginates BOTH the open-issue and merged-MR scans to
# completion (hard ceiling + loud [AUDIT-OVERFLOW], never a silent partial).
# Linkage is resolved from two sources and reported separately:
#   * closes  — the authoritative GitLab close relation (closes_issues),
#               cross-checked for MRs that carry a closing keyword;
#   * refs    — explicit reference phrasing (Refs/References/Part-of/Related-to),
#               issue URLs, and the <family>/<iid>-slug branch convention.
# Bare in-prose '#N' mentions are deliberately NOT treated as linkage: they
# usually mark a parent/tracking issue rather than a merge of that issue's work.
# The Done-label branch is kept: it is keyword-independent and complete.
AUDIT_PAGE_SIZE=100
AUDIT_PAGE_CAP=1000

# Element count of one JSON-array page; -1 when the body is malformed or is not
# a JSON array.
audit_page_count() {
  printf '%s' "$1" | python3 -c '
import json, sys
try:
    data = json.load(sys.stdin)
except Exception:
    data = None
print(len(data) if isinstance(data, list) else -1)
'
}

# Fetch a project collection page by page into "$3/page-N.json", following
# offset pagination until a short page is returned. On success echoes
# "<pages> <total> <overflow>": overflow=1 when the AUDIT_PAGE_CAP ceiling was
# reached with a full final page (truncated evidence — the caller fails closed).
# On any transport/HTTP/malformed failure echoes "ERR <status|malformed>" and
# returns non-zero. The status travels in the RESULT STRING, not a shell
# variable: the caller invokes this inside $( ... ), so variables set here
# never reach the parent shell (#230 defect 2) and the caller parses the status
# out of the captured value instead.
audit_fetch_paginated() {
  local base_endpoint="$1" pat="$2" out_dir="$3"
  local page=1 total=0 pages=0 count overflow=0
  while (( page <= AUDIT_PAGE_CAP )); do
    if ! api_get "$base_endpoint&per_page=$AUDIT_PAGE_SIZE&page=$page" "$pat"; then
      print -r -- "ERR ${_API_STATUS:-000}"
      return 1
    fi
    if [[ "$_API_STATUS" != "200" ]]; then
      print -r -- "ERR $_API_STATUS"
      return 1
    fi
    printf '%s' "$_API_RESPONSE" > "$out_dir/page-$page.json"
    # Count every page actually fetched, so an empty collection reports the
    # one request it made instead of "0 page(s)".
    pages=$(( pages + 1 ))
    count=$(audit_page_count "$_API_RESPONSE")
    if [[ ! "$count" =~ ^[0-9]+$ ]]; then
      print -r -- "ERR malformed"
      return 1
    fi
    total=$(( total + count ))
    if (( count < AUDIT_PAGE_SIZE )); then
      break
    fi
    if (( page == AUDIT_PAGE_CAP )); then
      # Ceiling reached with a full final page: the collection may continue and
      # cannot be read completely. Fail closed rather than report a partial scan.
      overflow=1
      break
    fi
    page=$(( page + 1 ))
  done
  print -r -- "$pages $total $overflow"
}

# Concatenate audit page-N.json files (in page order) into one JSON array.
audit_concat_pages() {
  python3 -c '
import json, sys
merged = []
for path in sys.argv[1:]:
    try:
        with open(path) as handle:
            page = json.load(handle)
    except Exception:
        sys.exit(1)
    if not isinstance(page, list):
        sys.exit(1)
    merged.extend(page)
print(json.dumps(merged))
' "$@"
}

cmd_issue_audit() {
  local project_path="${1:-}"

  [[ -z "$project_path" ]] && { echo "[ERROR] Project path required" >&2; return 1; }

  local encoded_path
  encoded_path=$(url_encode_path "$project_path")

  local pat
  pat=$(get_pat "emma")

  local work_dir issues_dir mrs_dir open_mrs_dir
  work_dir=$(mktemp -d)
  issues_dir="$work_dir/issues"
  mrs_dir="$work_dir/mrs"
  open_mrs_dir="$work_dir/open_mrs"
  mkdir -p "$issues_dir" "$mrs_dir" "$open_mrs_dir"
  local open_json="$work_dir/open_issues.json"
  local merged_json="$work_dir/merged_mrs.json"
  local open_mrs_json="$work_dir/open_mrs.json"
  local candidates_file="$work_dir/candidates.txt"
  local closes_file="$work_dir/closes.txt"

  # ── Open issues: paginate to completion ──
  local issues_result issues_rc=0 issues_pages issues_total issues_overflow fetch_status
  # The fetch status travels inside the captured result ("ERR <status>"), never
  # through a variable set inside the $( ... ) subshell (#230 defect 2).
  issues_result=$(audit_fetch_paginated "/projects/$encoded_path/issues?scope=all&state=opened" "$pat" "$issues_dir") || issues_rc=$?
  if (( issues_rc != 0 )); then
    fetch_status="${issues_result#ERR }"
    if [[ "$fetch_status" == "$issues_result" || -z "$fetch_status" ]]; then
      fetch_status="unknown"
    fi
    rm -rf "$work_dir"
    echo "[ERROR] Failed to fetch open issues (HTTP $fetch_status)" >&2
    api_error_hint "$fetch_status" "$project_path"
    return 1
  fi
  issues_pages="${issues_result[(ws: :)1]}"
  issues_total="${issues_result[(ws: :)2]}"
  issues_overflow="${issues_result[(ws: :)3]}"
  if (( issues_overflow == 1 )); then
    rm -rf "$work_dir"
    echo "[AUDIT-OVERFLOW] Open-issue scan hit the $AUDIT_PAGE_CAP-page safety ceiling ($issues_total read): evidence is incomplete and cannot be trusted (fail closed)." >&2
    return 1
  fi
  if ! audit_concat_pages "$issues_dir"/page-*.json > "$open_json"; then
    rm -rf "$work_dir"
    echo "[ERROR] Open-issue response was malformed; refusing a partial audit (fail closed)." >&2
    return 1
  fi

  # ── Merged MRs: paginate to completion ──
  local mrs_result mrs_rc=0 mrs_pages mrs_total mrs_overflow
  mrs_result=$(audit_fetch_paginated "/projects/$encoded_path/merge_requests?scope=all&state=merged" "$pat" "$mrs_dir") || mrs_rc=$?
  if (( mrs_rc != 0 )); then
    fetch_status="${mrs_result#ERR }"
    if [[ "$fetch_status" == "$mrs_result" || -z "$fetch_status" ]]; then
      fetch_status="unknown"
    fi
    rm -rf "$work_dir"
    echo "[ERROR] Failed to fetch merged MRs (HTTP $fetch_status)" >&2
    api_error_hint "$fetch_status" "$project_path"
    return 1
  fi
  mrs_pages="${mrs_result[(ws: :)1]}"
  mrs_total="${mrs_result[(ws: :)2]}"
  mrs_overflow="${mrs_result[(ws: :)3]}"
  if (( mrs_overflow == 1 )); then
    rm -rf "$work_dir"
    echo "[AUDIT-OVERFLOW] Merged-MR scan hit the $AUDIT_PAGE_CAP-page safety ceiling ($mrs_total read): evidence is incomplete and cannot be trusted (fail closed)." >&2
    return 1
  fi
  if ! audit_concat_pages "$mrs_dir"/page-*.json > "$merged_json"; then
    rm -rf "$work_dir"
    echo "[ERROR] Merged-MR response was malformed; refusing a partial audit (fail closed)." >&2
    return 1
  fi

  # ── Open MRs: paginate to completion (#244 partially-delivered bucket) ──
  local openmrs_result openmrs_rc=0 openmrs_pages openmrs_total openmrs_overflow
  openmrs_result=$(audit_fetch_paginated "/projects/$encoded_path/merge_requests?scope=all&state=opened" "$pat" "$open_mrs_dir") || openmrs_rc=$?
  if (( openmrs_rc != 0 )); then
    fetch_status="${openmrs_result#ERR }"
    if [[ "$fetch_status" == "$openmrs_result" || -z "$fetch_status" ]]; then
      fetch_status="unknown"
    fi
    rm -rf "$work_dir"
    echo "[ERROR] Failed to fetch open MRs (HTTP $fetch_status)" >&2
    api_error_hint "$fetch_status" "$project_path"
    return 1
  fi
  openmrs_pages="${openmrs_result[(ws: :)1]}"
  openmrs_total="${openmrs_result[(ws: :)2]}"
  openmrs_overflow="${openmrs_result[(ws: :)3]}"
  if (( openmrs_overflow == 1 )); then
    rm -rf "$work_dir"
    echo "[AUDIT-OVERFLOW] Open-MR scan hit the $AUDIT_PAGE_CAP-page safety ceiling ($openmrs_total read): evidence is incomplete and cannot be trusted (fail closed)." >&2
    return 1
  fi
  if ! audit_concat_pages "$open_mrs_dir"/page-*.json > "$open_mrs_json"; then
    rm -rf "$work_dir"
    echo "[ERROR] Open-MR response was malformed; refusing a partial audit (fail closed)." >&2
    return 1
  fi

  # ── Pass 1: candidate merged MRs for the authoritative cross-check ──
  # Emits 'mr_iid <closing_flag>' per linkage candidate. closing_flag=1 means
  # the text carries a closing keyword: the authoritative closes_issues relation
  # is queried for that MR even when the text only names closed issues, because
  # the relation can name an OPEN issue the text scan did not produce (e.g. the
  # comma form Closes #1, #2). Refs-only MRs naming an open issue are candidates
  # with flag 0 (no query needed).
  if ! python3 -c '
import json, re, sys
open_path, merged_path, out_path = sys.argv[1], sys.argv[2], sys.argv[3]
try:
    with open(open_path) as handle:
        open_issues = json.load(handle)
    with open(merged_path) as handle:
        merged_mrs = json.load(handle)
except Exception:
    sys.exit(3)
if not isinstance(open_issues, list) or not isinstance(merged_mrs, list):
    sys.exit(3)
open_iids = {i.get("iid") for i in open_issues
             if isinstance(i, dict) and isinstance(i.get("iid"), int)}

# A closing keyword is authoritative only when the issue reference is its direct
# object (the GitLab closing syntax, e.g. Closes #12 or Fixes #12). A keyword
# word that merely appears near a reference elsewhere in the sentence is NOT a
# close relation.
CLOSING_RE = re.compile(
    r"(?i)\b(?:close[sd]?|closing|fix(?:e[sd])?|fixing|resolve[sd]?|resolving|"
    r"implement(?:s|ed|ing)?)\s*:?\s+(?:#(\d+)\b|https?://\S*/issues/(\d+)\b)")
REF_KEYWORD_RE = re.compile(r"(?i)\b(?:references?|refs?|part\s+of|related\s+to)\b")
ISSUE_RE = re.compile(r"(?:#(\d+)\b|/issues/(\d+)\b)")
URL_RE = re.compile(r"/issues/(\d+)\b")
BRANCH_RE = re.compile(r"(?:^|[/_])(\d+)(?:[-_/]|$)")

def scan_mr(mr):
    closing = set()
    linked = set()
    for text in (mr.get("title") or "", mr.get("description") or ""):
        for line in text.splitlines():
            for match in CLOSING_RE.finditer(line):
                iid = int(match.group(1) or match.group(2))
                linked.add(iid)
                closing.add(iid)
            keyword = REF_KEYWORD_RE.search(line)
            if keyword:
                for match in ISSUE_RE.finditer(line[keyword.end():]):
                    linked.add(int(match.group(1) or match.group(2)))
            for match in URL_RE.finditer(line):
                linked.add(int(match.group(1)))
    branch = mr.get("source_branch") or ""
    for match in BRANCH_RE.finditer(branch):
        linked.add(int(match.group(1)))
    # Return the RAW sets: the caller applies the open_iids filter, so a
    # closing-keyword match on an already-closed issue can still trigger the
    # closes_issues query (#230 defect 1: the authoritative relation must be
    # able to EXTEND the text scan, e.g. the comma form Closes #1, #2).
    return closing, linked

try:
    with open(out_path, "w") as handle:
        for mr in merged_mrs:
            if not isinstance(mr, dict):
                continue
            iid = mr.get("iid")
            if not isinstance(iid, int):
                continue
            closing, refs = scan_mr(mr)
            # Candidacy: ANY closing-keyword match (regardless of issue state,
            # because closes_issues may still name an OPEN issue the text scan
            # did not produce) OR any explicit reference to an open issue.
            open_refs = (refs | closing) & open_iids
            if closing or open_refs:
                handle.write("%d %d\n" % (iid, 1 if closing else 0))
except Exception:
    sys.exit(3)
' "$open_json" "$merged_json" "$candidates_file"; then
    rm -rf "$work_dir"
    echo "[ERROR] Audit linkage scan failed; refusing a partial audit (fail closed)." >&2
    return 1
  fi

  # ── Authoritative close linkage for closing-keyword candidates only ──
  local candidate_count checked_count
  candidate_count=$(wc -l < "$candidates_file" | tr -d ' ')
  checked_count=0
  : > "$closes_file"
  local cid flag ids
  while read -r cid flag; do
    if [[ -z "$cid" ]]; then
      continue
    fi
    if [[ "$flag" != "1" ]]; then
      printf '%s \n' "$cid" >> "$closes_file"
      continue
    fi
    if ! api_get "/projects/$encoded_path/merge_requests/$cid/closes_issues?per_page=100" "$pat"; then
      rm -rf "$work_dir"
      echo "[ERROR] Failed to fetch closes_issues for MR !$cid (HTTP ${_API_STATUS:-unknown}); refusing a partial audit (fail closed)." >&2
      return 1
    fi
    if [[ "$_API_STATUS" != "200" ]]; then
      rm -rf "$work_dir"
      echo "[ERROR] closes_issues for MR !$cid returned HTTP $_API_STATUS; refusing a partial audit (fail closed)." >&2
      return 1
    fi
    if [[ -n "$(api_header x-next-page)" ]]; then
      rm -rf "$work_dir"
      echo "[ERROR] closes_issues for MR !$cid is paginated; refusing to treat a partial close relation as complete (fail closed)." >&2
      return 1
    fi
    if ! ids=$(printf '%s' "$_API_RESPONSE" | python3 -c '
import json, sys
try:
    data = json.load(sys.stdin)
except Exception:
    sys.exit(1)
if not isinstance(data, list):
    sys.exit(1)
print(",".join(str(i.get("iid")) for i in data
               if isinstance(i, dict) and isinstance(i.get("iid"), int)))
'); then
      rm -rf "$work_dir"
      echo "[ERROR] closes_issues response for MR !$cid was malformed; refusing a partial audit (fail closed)." >&2
      return 1
    fi
    checked_count=$(( checked_count + 1 ))
    printf '%s %s\n' "$cid" "$ids" >> "$closes_file"
  done < "$candidates_file"

  # ── Pass 2: report ──
  if ! python3 -c '
import json, re, sys

open_path, merged_path, closes_path = sys.argv[1], sys.argv[2], sys.argv[3]
open_mrs_path = sys.argv[4]
project = sys.argv[5]
issues_pages = sys.argv[6]
mrs_pages = sys.argv[7]
openmrs_pages = sys.argv[8]
candidate_count = sys.argv[9]
checked_count = sys.argv[10]

def _load(path):
    try:
        with open(path) as handle:
            data = json.load(handle)
    except Exception:
        return None
    return data if isinstance(data, list) else None

open_issues = _load(open_path)
merged_mrs = _load(merged_path)
open_mrs = _load(open_mrs_path)
if open_issues is None or merged_mrs is None or open_mrs is None:
    sys.exit(3)

closes_map = {}
try:
    with open(closes_path) as handle:
        for line in handle:
            line = line.rstrip("\n")
            if not line:
                continue
            mr_part, _, ids_part = line.partition(" ")
            try:
                mr_iid = int(mr_part)
            except ValueError:
                sys.exit(4)
            ids = set()
            if ids_part:
                for piece in ids_part.split(","):
                    piece = piece.strip()
                    if piece:
                        ids.add(int(piece))
            closes_map[mr_iid] = ids
except Exception:
    sys.exit(4)

open_by_iid = {}
for issue in open_issues:
    if isinstance(issue, dict) and isinstance(issue.get("iid"), int):
        open_by_iid[issue["iid"]] = issue
open_iids = set(open_by_iid)

# A closing keyword is authoritative only when the issue reference is its direct
# object (the GitLab closing syntax, e.g. Closes #12 or Fixes #12). A keyword
# word that merely appears near a reference elsewhere in the sentence is NOT a
# close relation.
CLOSING_RE = re.compile(
    r"(?i)\b(?:close[sd]?|closing|fix(?:e[sd])?|fixing|resolve[sd]?|resolving|"
    r"implement(?:s|ed|ing)?)\s*:?\s+(?:#(\d+)\b|https?://\S*/issues/(\d+)\b)")
REF_KEYWORD_RE = re.compile(r"(?i)\b(?:references?|refs?|part\s+of|related\s+to)\b")
ISSUE_RE = re.compile(r"(?:#(\d+)\b|/issues/(\d+)\b)")
URL_RE = re.compile(r"/issues/(\d+)\b")
BRANCH_RE = re.compile(r"(?:^|[/_])(\d+)(?:[-_/]|$)")

def scan_mr(mr):
    closing = set()
    linked = set()
    for text in (mr.get("title") or "", mr.get("description") or ""):
        for line in text.splitlines():
            for match in CLOSING_RE.finditer(line):
                iid = int(match.group(1) or match.group(2))
                linked.add(iid)
                closing.add(iid)
            keyword = REF_KEYWORD_RE.search(line)
            if keyword:
                for match in ISSUE_RE.finditer(line[keyword.end():]):
                    linked.add(int(match.group(1) or match.group(2)))
            for match in URL_RE.finditer(line):
                linked.add(int(match.group(1)))
    branch = mr.get("source_branch") or ""
    for match in BRANCH_RE.finditer(branch):
        linked.add(int(match.group(1)))
    # Return the RAW sets: the caller applies the open_iids filter, so a
    # closing-keyword match on an already-closed issue can still trigger the
    # closes_issues query (#230 defect 1: the authoritative relation must be
    # able to EXTEND the text scan, e.g. the comma form Closes #1, #2).
    return closing, linked

def keyword_line(mr, iid):
    # The verbatim closing-keyword line naming this issue, or None (#244 AC4).
    if not isinstance(mr, dict):
        return None
    for text in (mr.get("title") or "", mr.get("description") or ""):
        for line in text.splitlines():
            for m in CLOSING_RE.finditer(line):
                if int(m.group(1) or m.group(2)) == iid:
                    return line.strip()
    return None

mr_by_iid = {}
for mr in merged_mrs:
    if isinstance(mr, dict) and isinstance(mr.get("iid"), int):
        mr_by_iid[mr["iid"]] = mr

# merged linkage: issue_iid -> { merged_mr_iid: is_authoritative_close }
linked = {}
for mr in merged_mrs:
    if not isinstance(mr, dict):
        continue
    mr_iid = mr.get("iid")
    if not isinstance(mr_iid, int):
        continue
    closing, refs = scan_mr(mr)
    authoritative = closes_map.get(mr_iid, set())
    # UNION, never intersect: an API-confirmed close must always reach the
    # report even when the text regex missed the id (#230 defect 1).
    linked_ids = ((refs | closing) & open_iids) | (authoritative & open_iids)
    for iid in linked_ids:
        linked.setdefault(iid, {})[mr_iid] = (iid in authoritative)

# open linkage: issue_iid -> set(open merged? no — still-open) MR iids (#244 AC3)
open_mr_refs = {}
for mr in open_mrs:
    if not isinstance(mr, dict):
        continue
    mr_iid = mr.get("iid")
    if not isinstance(mr_iid, int):
        continue
    closing, refs = scan_mr(mr)
    for iid in ((refs | closing) & open_iids):
        open_mr_refs.setdefault(iid, set()).add(mr_iid)

def fmt_mrs(iids):
    return ",".join("!%d" % iid for iid in sorted(iids))

closed_linked = []   # (iid, title, labels, evidence_str)  -- [ACTION] close now
partial = []         # (iid, title, labels, merged_str, open_str) -- [PARTIAL]
ref_linked = []      # (iid, title, labels, mrs)            -- [REVIEW]
done_label = []
for iid in sorted(open_by_iid):
    issue = open_by_iid[iid]
    title = issue.get("title") or ""
    labels = issue.get("labels") or []
    entry = linked.get(iid, {})
    auth_mrs = sorted(m for m, a in entry.items() if a)
    ref_mrs = sorted(m for m, a in entry.items() if not a)
    openm = sorted(open_mr_refs.get(iid, set()))
    if auth_mrs:
        # Authoritative close: print the closing evidence verbatim (#244 AC2/AC4):
        # the closes_issues relation AND, when present, the exact keyword line.
        parts = []
        for mid in auth_mrs:
            line = keyword_line(mr_by_iid.get(mid), iid)
            if line:
                parts.append("!%d (closes_issues + keyword: \"%s\")" % (mid, line))
            else:
                parts.append("!%d (closes_issues relation)" % mid)
        for mid in ref_mrs:
            parts.append("!%d (ref only)" % mid)
        if openm:
            parts.append("also-open:%s" % fmt_mrs(openm))
        closed_linked.append((iid, title, labels, "; ".join(parts)))
    elif entry and openm:
        # Some linked MRs merged, others still open — partially delivered (#244 AC3).
        partial.append((iid, title, labels, fmt_mrs(ref_mrs), fmt_mrs(openm)))
    elif entry:
        ref_linked.append((iid, title, labels, fmt_mrs(list(entry.keys()))))
    elif "Done" in labels:
        done_label.append((iid, title, labels))

print("=== Post-Merge Issue Audit ===")
print("Project: %s" % project)
print("Open issues: %d (complete; %s page(s))" % (len(open_issues), issues_pages))
print("Merged MRs: %d (complete; %s page(s))" % (len(merged_mrs), mrs_pages))
print("Open MRs: %d (complete; %s page(s))" % (len(open_mrs), openmrs_pages))
print("Linkage sources: GitLab closes_issues (authoritative, %s MR(s) cross-checked) + explicit" % checked_count)
print("                 Refs/References/Part-of/Related-to, issue URLs, and branch IIDs")
print("Linked MR candidates: %s merged MR(s) reference an open issue" % candidate_count)
print()

if closed_linked:
    print("[ACTION] %d issue(s) CLOSED BY a merged MR (authoritative) but still OPEN — close them:" % len(closed_linked))
    print("%-6s | %-30s | %-16s | %s" % ("IID", "Title", "Labels", "Closing evidence (verbatim)"))
    print("-" * 112)
    for iid, title, labels, evidence in closed_linked:
        print("%-6d | %-30s | %-16s | %s" % (iid, title[:30], ",".join(labels)[:16], evidence))
    print()

if partial:
    print("[PARTIAL] %d issue(s) PARTIALLY delivered — some linked MRs merged, others still OPEN (NOT closeable yet):" % len(partial))
    print("%-6s | %-30s | %-16s | %-14s | %s" % ("IID", "Title", "Labels", "Merged", "Still OPEN"))
    print("-" * 112)
    for iid, title, labels, merged_str, open_str in partial:
        print("%-6d | %-30s | %-16s | %-14s | %s" % (iid, title[:30], ",".join(labels)[:16], merged_str, open_str))
    print()

if ref_linked:
    print("[REVIEW] %d issue(s) REFERENCE-linked to a merged MR (Refs/Part-of/branch) — verify the" % len(ref_linked))
    print("         work is complete, then close if landed. These are NOT proven close relations:")
    print("%-6s | %-40s | %-20s | %s" % ("IID", "Title", "Labels", "Merged MR(s)"))
    print("-" * 112)
    for iid, title, labels, mrs in ref_linked:
        print("%-6d | %-40s | %-20s | %s" % (iid, title[:40], ",".join(labels)[:20], mrs))
    print()

if done_label:
    print("[ACTION] %d issue(s) with Done label but still OPEN — close them:" % len(done_label))
    print("%-6s | %-45s | %s" % ("IID", "Title", "Labels"))
    print("-" * 85)
    for iid, title, labels in done_label:
        print("%-6d | %-45s | %s" % (iid, title[:45], ",".join(labels)[:25]))
    print()

definitive = len(closed_linked) + len(done_label)
if definitive > 0:
    print("[SUMMARY] %d issue(s) should be closed now:" % definitive)
    for iid, _, _, _ in closed_linked:
        print("  oelite-gitlab.sh issue-status %s %d emma closed" % (project, iid))
    for iid, _, _ in done_label:
        print("  oelite-gitlab.sh issue-status %s %d emma closed" % (project, iid))
else:
    print("[SUMMARY] No issue is proven closed-by-merged-MR and no open issue carries the Done label.")
if partial:
    print("          %d partially-delivered issue(s) above still have OPEN linked MRs; do NOT close them yet." % len(partial))
if ref_linked:
    print("          %d reference-linked issue(s) above need manual verification before closure." % len(ref_linked))
print()
print("[SCOPE] Checked every open issue against every merged AND open MR in this project: no per_page window,")
print("        no keyword-only Closes filter. closes = GitLab closes_issues (extends the text scan);")
print("        refs = explicit reference phrasing (Refs/Part-of/issue URLs/branch IIDs).")
' "$open_json" "$merged_json" "$closes_file" "$open_mrs_json" "$project_path" "$issues_pages" "$mrs_pages" "$openmrs_pages" "$candidate_count" "$checked_count"; then
    rm -rf "$work_dir"
    echo "[ERROR] Audit report generation failed." >&2
    return 1
  fi

  rm -rf "$work_dir"
}

cmd_sync() {
  local wt_id="$1"

  local parsed
  parsed=$(parse_worktree_id "$wt_id")
  local agent="${parsed% *}"
  local issue="${parsed#* }"

  validate_agent "$agent" || return 1
  check_worktree_exists "$agent" "$issue" || return 1

  local wt_path
  wt_path=$(worktree_path "$agent" "$issue")

  echo "Fetching latest develop..."
  git -C "$wt_path" fetch origin develop --quiet

  echo "Rebasing on origin/develop..."
  if git -C "$wt_path" rebase origin/develop 2>&1; then
    echo "[OK] Rebased on latest develop"
    local branch
    branch=$(git -C "$wt_path" branch --show-current)
    local ahead
    ahead=$(git -C "$wt_path" rev-list --left-right --count "origin/develop...HEAD" | awk '{print $1}')
    echo "  Branch: $branch ($ahead commit(s) ahead of develop)"
  else
    echo "[ERROR] Rebase failed — conflicts detected" >&2
    echo "Conflicting files:" >&2
    git -C "$wt_path" diff --name-only --diff-filter=U 2>/dev/null >&2
    echo "" >&2
    echo "Resolve conflicts and run: git -C $wt_path rebase --continue" >&2
    return 1
  fi
}

cmd_status() {
  local root
  root=$(repo_root)

  echo "=== OElite GitLab Status ==="
  echo "Repo: $root"
  echo ""

  printf "%-12s │ %-12s │ %-30s │ %-8s │ %-8s │ %-12s │ %s\n" "AGENT" "OWNER" "BRANCH" "AHEAD" "BEHIND" "LAST COMMIT" "STATUS"
  print_separator 110

  local now
  now=$(date +%s)
  local found=false

  git worktree list --porcelain | while read -r line; do
    case "$line" in
      worktree\ *)
        wt_path="${line#worktree }"
        ;;
      branch\ *)
        branch="${line#branch refs/heads/}"
        ;;
      HEAD\ *)
        ;;
      "")
        if [[ "$wt_path" == "$root/.worktrees/"* ]]; then
          agent_name="${wt_path#$root/.worktrees/}"
          found=true

          # Resolve owner DNA: worktree-scoped git identity wins, metadata file
          # is the fallback (a tracked stale file must not misreport the owner).
          local owner
          owner=$(worktree_owner_from_identity "$wt_path" "$agent_name")

          ahead="" behind="" last_date="" last_ts="" status_label=""

          if git -C "$wt_path" show-ref --verify --quiet "refs/remotes/origin/develop" 2>/dev/null; then
            read -r ahead behind <<< "$(git -C "$wt_path" rev-list --left-right --count 'origin/develop...HEAD' 2>/dev/null)"
          else
            ahead="?"
            behind="?"
          fi

          last_date=$(git -C "$wt_path" log -1 --format="%ci" 2>/dev/null | cut -d' ' -f1)
          last_ts=$(git -C "$wt_path" log -1 --format="%ct" 2>/dev/null)

          if [[ -z "$last_date" ]]; then
            last_date="—"
          fi

          status_label=""
          if [[ -n "$last_ts" ]] 2>/dev/null; then
            age=$(( now - last_ts ))
            if [[ $age -gt 86400 ]]; then
              status_label="STALE (>${age/86400}d)"
            else
              status_label="active"
            fi
          else
            status_label="—"
          fi

          printf "%-12s │ %-12s │ %-30s │ %-8s │ %-8s │ %-12s │ %s\n" \
            "$agent_name" "$owner" "$branch" "$ahead" "$behind" "$last_date" "$status_label"
        fi
        wt_path=""
        branch=""
        ;;
    esac
  done

  if ! git worktree list --porcelain | grep -q "$root/.worktrees/"; then
    echo "No active agent worktrees found."
  fi
}

# Derive the EXPECTED owner of a worktree from the sanctioned sources only:
# `.git-worktree-owner` (written by worktree-create / worktree-owner, honours
# --owner), then the directory name `.worktrees/<agent>[-<iid>]`. Never from the
# git identity — that is the field whose drift we are auditing (#241).
expected_owner_for_worktree() {
  local wt_path="$1" base owner suffix cand
  base="${wt_path:t}"
  if [[ -f "$wt_path/.git-worktree-owner" && ! -L "$wt_path/.git-worktree-owner" ]]; then
    owner="$(<"$wt_path/.git-worktree-owner")"
    owner="${owner//[[:space:]]/}"
    if [[ -n "${AGENT_IDS[$owner]:-}" ]]; then print -r -- "$owner"; return 0; fi
  fi
  if [[ "$base" == *-* ]]; then
    cand="${base%-*}"
    suffix="${base##*-}"
    if [[ -n "${AGENT_IDS[$cand]:-}" && "$suffix" == <-> ]]; then print -r -- "$cand"; return 0; fi
  fi
  if [[ -n "${AGENT_IDS[$base]:-}" ]]; then print -r -- "$base"; return 0; fi
  return 1
}

# #241: audit every worktree's configured git identity against its expected
# owner. Read-only and offline. Exits non-zero when any managed worktree's
# identity does not match its owner DNA, so it can gate a checkout/CI step.
cmd_worktree_owner_audit() {
  local root wt_path expected actual expected_email stt mismatches=0 count=0 rule=""
  local i
  for ((i = 0; i < 124; i++)); do rule+="-"; done
  root=$(main_repo_root 2>/dev/null || repo_root) || return 1
  print "Worktree identity audit for ${root:t}:"
  printf '  %-44s | %-24s | %-24s | %s\n' "WORKTREE" "ACTUAL user.email" "EXPECTED" "STATUS"
  printf '  %s\n' "$rule"
  while IFS= read -r wt_path; do
    [[ -n "$wt_path" ]] || continue
    count=$((count + 1))
    if [[ "$wt_path" == "$root" ]]; then
      printf '  %-44s | %-24s | %-24s | %s\n' "(main checkout)" "-" "-" "SKIP"
      continue
    fi
    actual=$(git -C "$wt_path" config --worktree --get user.email 2>/dev/null || git -C "$wt_path" config --get user.email 2>/dev/null || true)
    if expected=$(expected_owner_for_worktree "$wt_path"); then
      expected_email="${expected}@phanes.ltd"
      if [[ "$actual" == "$expected_email" ]]; then
        stt="OK"
      else
        stt="MISMATCH"
        mismatches=$((mismatches + 1))
      fi
    else
      expected_email="-"
      stt="UNKNOWN (no owner metadata)"
      mismatches=$((mismatches + 1))
    fi
    printf '  %-44s | %-24s | %-24s | %s\n' "${wt_path:t}" "${actual:-<unset>}" "${expected_email}" "$stt"
  done < <(git -C "$root" worktree list --porcelain 2>/dev/null | sed -n 's/^worktree //p')
  print ""
  if (( mismatches > 0 )); then
    print "  RESULT: $mismatches of $count worktree(s) FAILED identity verification." >&2
    return 1
  fi
  print "  RESULT: all $count worktree(s) match their owner DNA."
  return 0
}

cmd_worktree_owner() {
  local wt_id="${1:-}"
  if [[ "$wt_id" == "--audit" || "$wt_id" == "audit" ]]; then
    cmd_worktree_owner_audit
    return $?
  fi
  local new_owner="${2:-}"

  local parsed
  parsed=$(parse_worktree_id "$wt_id")
  local agent="${parsed% *}"
  local issue="${parsed#* }"

  validate_agent "$agent" || return 1
  check_worktree_exists "$agent" "$issue" || return 1

  local wt_path
  wt_path=$(worktree_path "$agent" "$issue")
  local owner_file="$wt_path/.git-worktree-owner"
  local current_owner
  current_owner=$(worktree_owner_from_identity "$wt_path" "$agent")

  if [[ -z "$new_owner" ]]; then
    # Display current owner
    local owner_name
    owner_name=$(get_agent_name "$current_owner")
    local owner_email
    owner_email=$(get_agent_email "$current_owner")
    echo "Worktree Owner DNA for $wt_id:"
    echo "  Path:   $wt_path"
    echo "  Owner:  $owner_name <$owner_email>"
    echo "  Config: user.name=$owner_name, user.email=$owner_email"
  else
    # Set new owner
    validate_agent "$new_owner" || return 1
    local new_owner_name
    new_owner_name=$(get_agent_name "$new_owner")
    local new_owner_email
    new_owner_email=$(get_agent_email "$new_owner")

    # A tracked `.git-worktree-owner` is repository content: writing it would
    # dirty the checkout and block worktree cleanup. The worktree-scoped git
    # identity below is authoritative, so skip the file and warn.
    if git -C "$wt_path" ls-files --error-unmatch -- .git-worktree-owner >/dev/null 2>&1; then
      echo "[WARN] .git-worktree-owner is tracked in this repo; not rewriting it." >&2
      echo "       Owner identity is recorded in git config: user.email=$new_owner_email" >&2
    else
      echo "$new_owner" > "$owner_file"
    fi
    git -C "$wt_path" config --worktree user.name "$new_owner_name"
    git -C "$wt_path" config --worktree user.email "$new_owner_email"

    echo "[OK] Owner DNA updated for $wt_id:"
    echo "  Path:   $wt_path"
    echo "  New owner: $new_owner_name <$new_owner_email>"
  fi
}

cmd_pipeline_list() {
  local project_path="${1:-}"
  local agent="${2:-emma}"
  local ref="${3:-}"

  [[ -z "$project_path" ]] && { echo "[ERROR] Project path required" >&2; return 1; }
  validate_agent "$agent" || return 1

  local encoded_path endpoint pat
  encoded_path=$(url_encode_path "$project_path")
  endpoint="/projects/$encoded_path/pipelines?per_page=50"
  if [[ -n "$ref" ]]; then
    endpoint+=$(printf '&ref=%s' "$(url_encode_query "$ref")")
  fi

  pat=$(get_pat "$agent")
  api_get "$endpoint" "$pat"

  if [[ "$_API_STATUS" != "200" ]]; then
    echo "[ERROR] Failed to list pipelines for $project_path (HTTP $_API_STATUS)" >&2
    api_error_hint "$_API_STATUS" "$project_path"
    return 1
  fi

  printf '%s\n' "$_API_RESPONSE" | python3 -c '
import json, sys

pipelines = json.load(sys.stdin)
if not isinstance(pipelines, list):
    raise SystemExit("unexpected pipelines response")
if not pipelines:
    print("No pipelines found.")
    raise SystemExit(0)

print("ID     | STATUS     | SHA                                      | SOURCE")
print("-" * 100)
for p in pipelines:
    print("{:<6} | {:<10} | {:<40} | {}".format(
        p.get("id", ""), p.get("status", ""), p.get("sha", ""), p.get("source", "")))
'
}

cmd_job_token_allowlist_add() {
  local project_path="${1:-}"
  local agent="${2:-}"
  local target_project="${3:-}"

  [[ -z "$project_path" ]] && { echo "[ERROR] Project path required" >&2; return 1; }
  [[ -z "$target_project" ]] && { echo "[ERROR] Target project path required" >&2; return 1; }
  validate_agent "$agent" || return 1

  local pat
  pat=$(get_pat "$agent")

  local project_id target_id
  project_id=$(resolve_project_id "$project_path" "$agent") || return 1
  [[ -n "$project_id" ]] || { echo "[ERROR] Could not resolve project ID for $project_path" >&2; return 1; }

  target_id=$(resolve_project_id "$target_project" "$agent") || return 1
  [[ -n "$target_id" ]] || { echo "[ERROR] Could not resolve project ID for $target_project" >&2; return 1; }

  local body
  body=$(printf '{"target_project_id":%s}' "$target_id")

  # GitLab's supported add operation is POST /job_token_scope/allowlist.
  # Some installations reject numeric IDs while accepting URL-encoded paths;
  # retry the same supported operation with the source path only on 404/410.
  api_post "/projects/$project_id/job_token_scope/allowlist" "$pat" "$body"
  if [[ "$_API_STATUS" == "404" || "$_API_STATUS" == "410" ]]; then
    local encoded_source
    encoded_source=$(url_encode_path "$project_path")
    api_post "/projects/$encoded_source/job_token_scope/allowlist" "$pat" "$body"
  fi

  if [[ "$_API_STATUS" != "201" && "$_API_STATUS" != "200" ]]; then
    echo "[ERROR] Failed to allow $target_project in $project_path inbound CI_JOB_TOKEN allowlist (HTTP $_API_STATUS)" >&2
    api_error_hint "$_API_STATUS" "$project_path"
    return 1
  fi

  local confirmed_target
  confirmed_target=$(json_scalar "target_project_id" "" <<< "$_API_RESPONSE")
  if [[ "$confirmed_target" != "$target_id" ]]; then
    echo "[ERROR] Allowlist response did not confirm target project $target_project" >&2
    return 1
  fi

  echo "[OK] Added $target_project to $project_path inbound CI_JOB_TOKEN allowlist"
}

# Build the JSON body used to create a protected branch with least-privilege
# settings: no direct pushes (No access), Maintainer (40) merge/unprotect,
# force push disabled, and code-owner approval per requested state.
protected_branch_create_body() {
  local branch="$1"
  local code_owner_value="$2"

  python3 -c '
import json, sys
branch, code_owner = sys.argv[1], sys.argv[2] == "true"
body = {
    "name": branch,
    "allow_force_push": False,
    "code_owner_approval_required": code_owner,
    "allowed_to_push": [{"access_level": 0}],
    "allowed_to_merge": [{"access_level": 40}],
    "allowed_to_unprotect": [{"access_level": 40}],
}
print(json.dumps(body))
' "$branch" "$code_owner_value"
}

# Read the authoritative code_owner_approval_required value for one protected
# branch via GET /projects/:id/protected_branches/:name. Prints true/false on
# 200, prints nothing otherwise. Read-only.
protected_branch_read_code_owner() {
  local project_path="$1"
  local branch_enc="$2"
  local pat="$3"

  api_get "/projects/$(url_encode_path "$project_path")/protected_branches/$branch_enc" "$pat"
  if [[ "$_API_STATUS" != "200" ]]; then
    echo "[ERROR] Authoritative read of protected branch failed (HTTP $_API_STATUS)" >&2
    api_error_hint "$_API_STATUS" "$project_path"
    return 1
  fi
  json_scalar "code_owner_approval_required" "" <<< "$_API_RESPONSE"
}

cmd_protected_branch_code_owner() {
  local project_path="${1:-}"
  local agent="${2:-}"
  local branch="${3:-}"
  local state="${4:-}"

  [[ -z "$project_path" ]] && { echo "[ERROR] Project path required" >&2; return 1; }
  [[ -z "$branch" ]] && { echo "[ERROR] Branch name required" >&2; return 1; }
  local value
  case "$state" in
    on)  value=true ;;
    off) value=false ;;
    *)   echo "[ERROR] State must be 'on' or 'off'" >&2; return 1 ;;
  esac
  validate_agent "$agent" || return 1

  local pat
  pat=$(get_pat "$agent")

  local encoded_path
  encoded_path=$(url_encode_path "$project_path")
  local branch_enc
  branch_enc=$(python3 -c 'import urllib.parse, sys; print(urllib.parse.quote(sys.argv[1], safe=""))' "$branch")

  # Read the complete protected-branch list first so a missing exact branch is
  # distinguishable from an inaccessible project. This also ensures existing
  # entries are identified before PATCH, preserving their access settings.
  api_get "/projects/$encoded_path/protected_branches" "$pat"
  if [[ "$_API_STATUS" != "200" ]]; then
    echo "[ERROR] Failed to list protected branches on $project_path (HTTP $_API_STATUS)" >&2
    api_error_hint "$_API_STATUS" "$project_path"
    return 1
  fi

  local existing
  existing=$(printf '%s\n' "$_API_RESPONSE" | python3 -c '
import json, sys
raw = json.load(sys.stdin)
branches = raw if isinstance(raw, list) else []
name = sys.argv[1]
match = next((branch for branch in branches if branch.get("name") == name), None)
print(json.dumps(match) if match is not None else "")
' "$branch")

  if [[ -n "$existing" ]]; then
    local existing_code_owner
    existing_code_owner=$(json_scalar "code_owner_approval_required" "" <<< "$existing")
    if [[ "$existing_code_owner" == "$value" ]]; then
      echo "[OK] code_owner_approval_required=$state already set on $project_path protected branch $branch (no change)"
      return 0
    fi
    # GitLab documents the boolean toggles for this endpoint as query
    # parameters; JSON-body PATCHes of code_owner_approval_required have been
    # observed to return 200 without applying the change, so send the value in
    # the documented query form. Access levels are not sent, preserving them.
    api_patch "/projects/$encoded_path/protected_branches/$branch_enc?code_owner_approval_required=$value" "$pat" ""
    if [[ "$_API_STATUS" != "200" ]]; then
      echo "[ERROR] Failed to set code_owner_approval_required=$state on $project_path branch $branch (HTTP $_API_STATUS)" >&2
      api_error_hint "$_API_STATUS" "$project_path"
      return 1
    fi
  else
    # The exact branch is not protected. Create it with least-privilege
    # defaults instead of failing; confirm below from the response.
    local body
    body=$(protected_branch_create_body "$branch" "$value")
    api_post "/projects/$encoded_path/protected_branches" "$pat" "$body"
    if [[ "$_API_STATUS" != "201" && "$_API_STATUS" != "200" ]]; then
      echo "[ERROR] Failed to create protected branch $branch on $project_path with code_owner_approval_required=$state (HTTP $_API_STATUS)" >&2
      api_error_hint "$_API_STATUS" "$project_path"
      return 1
    fi
  fi

  # The PATCH/POST response can omit or contradict the applied state (observed:
  # HTTP 200 with code_owner_approval_required=false after a true request), so
  # confirm with an authoritative GET read-back before reporting success.
  local confirmed
  confirmed=$(protected_branch_read_code_owner "$project_path" "$branch_enc" "$pat") || return 1
  if [[ "$confirmed" != "$value" ]]; then
    echo "[ERROR] Protected branch read-back did not confirm code_owner_approval_required=$state" >&2
    return 1
  fi

  echo "[OK] code_owner_approval_required=$state set on $project_path protected branch $branch"
}

# ── #237: project-create — create a GitLab project under a group ───────────
# Syntax:
#   project-create <group-path> <agent> <project-slug> \
#     [--name <display>] [--description <text>] [--visibility private] \
#     [--allow-outside-oelite]
#
# Creates a project under <group-path> via POST /projects. The namespace id is
# resolved first with GET /groups/:id (URL-encoded group path); the target is
# then probed with GET /projects/:id so an existing project is refused with an
# explicit "already exists" diagnostic and NO POST is sent. Non-2xx responses
# (permission denied, transport failure, malformed evidence) fail closed and
# never claim success. Output is value-free: the PAT is sent only as a
# PRIVATE-TOKEN header by api_call and is never echoed; raw response bodies are
# never printed. After creation, the existing `protected-branches` verb is the
# sanctioned way to protect develop/uat/main — no new settings surface here.
#
# A group path outside the `oelite/` hierarchy is refused unless the caller
# acknowledges the namespace explicitly with --allow-outside-oelite.
project_create_group_id() {
  local group_path="$1" pat="$2" rc=0 ns_id
  local encoded
  encoded=$(url_encode_path "$group_path")
  api_get "/groups/$encoded" "$pat" || rc=$?
  if (( rc != 0 )) || [[ "$_API_STATUS" != "200" ]]; then
    echo "[ERROR] project-create: cannot resolve group '$group_path' (HTTP ${_API_STATUS:-unknown}); refusing (fail closed)." >&2
    api_error_hint "${_API_STATUS:-}" "$group_path"
    return 1
  fi
  ns_id=$(printf '%s' "$_API_RESPONSE" | json_get "id" "")
  if ! is_uint "$ns_id"; then
    echo "[ERROR] project-create: group '$group_path' resolved without a usable id (malformed evidence); refusing (fail closed)." >&2
    return 1
  fi
  print -r -- "$ns_id"
}

# Returns 0 = project exists, 1 = absent (safe to create), 2 = fail closed.
project_create_probe() {
  local full_path="$1" pat="$2" rc=0
  local encoded
  encoded=$(url_encode_path "$full_path")
  api_get "/projects/$encoded" "$pat" || rc=$?
  if (( rc != 0 )); then
    echo "[ERROR] project-create: existence probe for '$full_path' failed (transport error); refusing (fail closed)." >&2
    return 2
  fi
  case "$_API_STATUS" in
    200) return 0 ;;
    404) return 1 ;;
    *)
      echo "[ERROR] project-create: existence probe for '$full_path' failed (HTTP ${_API_STATUS:-unknown}); refusing (fail closed)." >&2
      api_error_hint "$_API_STATUS" "$full_path"
      return 2 ;;
  esac
}

# Prints "yes" when a GitLab create-error body reports the path was already
# taken; "no" otherwise. Never echoes the body.
project_create_response_is_exists() {
  printf '%s' "$1" | python3 -c '
import json, sys
raw = sys.stdin.read()
if "already been taken" in raw.lower():
    print("yes"); sys.exit(0)
try:
    data = json.loads(raw)
except Exception:
    print("no"); sys.exit(0)

def texts(value):
    if isinstance(value, str):
        yield value
    elif isinstance(value, list):
        for item in value:
            for text in texts(item):
                yield text
    elif isinstance(value, dict):
        for item in value.values():
            for text in texts(item):
                yield text

msg = data.get("message") if isinstance(data, dict) else None
for text in texts(msg):
    low = text.lower()
    if "already" in low and "taken" in low:
        print("yes"); sys.exit(0)
print("no")
'
}

cmd_project_create() {
  if (( $# < 3 )); then
    echo "[ERROR] Usage: project-create <group-path> <agent> <project-slug> [--name <display>] [--description <text>] [--visibility private]" >&2
    return 1
  fi
  local group_path="$1" agent="$2" slug="$3"
  shift 3

  local display_name="" description="" visibility="private" allow_outside=0
  while (( $# > 0 )); do
    case "$1" in
      --name)
        if (( $# < 2 )) || [[ "$2" == --* ]]; then
          echo "[ERROR] project-create: --name requires a value." >&2; return 1
        fi
        display_name="$2"; shift 2 ;;
      --description)
        if (( $# < 2 )); then
          echo "[ERROR] project-create: --description requires a value." >&2; return 1
        fi
        description="$2"; shift 2 ;;
      --visibility)
        if (( $# < 2 )) || [[ "$2" == --* ]]; then
          echo "[ERROR] project-create: --visibility requires a value." >&2; return 1
        fi
        visibility="$2"; shift 2 ;;
      --allow-outside-oelite)
        allow_outside=1; shift ;;
      *)
        echo "[ERROR] Unknown project-create option: $1. See help." >&2; return 1 ;;
    esac
  done

  validate_agent "$agent" || return 1

  [[ -z "$display_name" ]] && display_name="$slug"

  case "$visibility" in
    private|internal|public) ;;
    *) echo "[ERROR] project-create: --visibility must be one of private, internal, public." >&2; return 1 ;;
  esac

  # Group path: namespaced, no traversal, safe characters only.
  if [[ -z "$group_path" || "$group_path" == /* || "$group_path" == */ ||
        "$group_path" == *//* || "$group_path" == *..* ||
        "$group_path" == *[^A-Za-z0-9_./-]* ]]; then
    echo "[ERROR] project-create: invalid group path '$group_path' (expected e.g. oelite/helios)." >&2
    return 1
  fi

  # Project slug: a single safe path segment.
  if [[ -z "$slug" || "$slug" == */* || "$slug" == *[^A-Za-z0-9._-]* ]]; then
    echo "[ERROR] project-create: invalid project slug '$slug' (one segment: letters, digits, '.', '_', '-')." >&2
    return 1
  fi
  case "$slug" in
    -*) echo "[ERROR] project-create: project slug must not start with '-'." >&2; return 1 ;;
    .|..) echo "[ERROR] project-create: invalid project slug '$slug'." >&2; return 1 ;;
    .*) echo "[ERROR] project-create: project slug must not start with '.'." >&2; return 1 ;;
  esac

  # Hierarchy guard: only oelite/* by default.
  local oelite_ok=0
  case "$group_path" in
    oelite|oelite/*) oelite_ok=1 ;;
  esac
  if (( oelite_ok == 0 && allow_outside == 0 )); then
    echo "[ERROR] project-create: '$group_path' is outside the oelite/ group hierarchy; no project created." >&2
    echo "        Re-run with --allow-outside-oelite to create outside oelite/ (explicit namespace acknowledgement)." >&2
    return 1
  fi

  local pat
  pat=$(get_pat "$agent")
  if [[ -z "$pat" ]]; then
    echo "[ERROR] project-create: no PAT available for '$agent'; run setup. No request sent." >&2
    return 1
  fi

  local full_path="${group_path}/${slug}"

  # 1. Resolve the namespace (group) id before any write.
  local ns_id
  if ! ns_id=$(project_create_group_id "$group_path" "$pat"); then
    return 1
  fi

  # 2. Refuse before any write when the project already exists.
  local probe=0
  project_create_probe "$full_path" "$pat" || probe=$?
  if (( probe == 0 )); then
    echo "[ERROR] project-create: project '$full_path' already exists; refusing to create and making no changes." >&2
    return 1
  fi
  if (( probe == 2 )); then
    return 1
  fi

  # 3. Create the project.
  local data
  data=$(python3 -c '
import json, sys
name, path, ns, vis, desc = sys.argv[1:6]
payload = {"name": name, "path": path, "namespace_id": int(ns), "visibility": vis}
if desc:
    payload["description"] = desc
print(json.dumps(payload))
' "$display_name" "$slug" "$ns_id" "$visibility" "$description") || {
    echo "[ERROR] project-create: failed to build the create payload; no request sent." >&2
    return 1
  }

  local create_rc=0
  api_post "/projects" "$pat" "$data" || create_rc=$?

  if (( create_rc == 0 )); then
    case "$_API_STATUS" in
      200|201)
        local proj_path proj_url
        proj_path=$(printf '%s' "$_API_RESPONSE" | json_get "path_with_namespace" "")
        proj_url=$(printf '%s' "$_API_RESPONSE" | json_get "web_url" "")
        [[ -z "$proj_path" ]] && proj_path="$full_path"
        echo "[OK] Project created by $agent"
        echo "  Path:       $proj_path"
        echo "  URL:        ${proj_url:-(web URL not returned)}"
        echo "  Visibility: $visibility"
        echo "  Next:       oelite-gitlab.sh protected-branches $proj_path $agent"
        return 0 ;;
    esac
  fi

  # Classify failure without ever echoing the raw body or the credential.
  local exists_flag="no"
  exists_flag=$(project_create_response_is_exists "${_API_RESPONSE:-}") || exists_flag="no"
  [[ -n "$exists_flag" ]] || exists_flag="no"
  if [[ "$exists_flag" == "yes" ]]; then
    echo "[ERROR] project-create: project '$full_path' already exists (GitLab rejected the create); refusing and claiming no success." >&2
    return 1
  fi

  echo "[ERROR] project-create: failed to create '$full_path' (HTTP ${_API_STATUS:-unknown}); no success claimed." >&2
  api_error_hint "$_API_STATUS" "$group_path"
  case "$_API_STATUS" in
    401|403)
      echo "[ERROR] project-create: the '$agent' PAT lacks permission to create projects in '$group_path' (fail closed; no project created)." >&2 ;;
  esac
  return 1
}

# ── #315: branch-create — create a repository branch without raw API ───────
# Syntax:
#   branch-create <project-path> <agent> <branch> --from <ref>
#
# Bootstraps the protected develop/uat/main branches of a project that inherited
# group/instance protected-branch rules at creation (helios/nexus#169): a direct
# push is refused ("use a merge request") and an MR cannot target a branch that
# does not exist yet, so the branch must be created through the API before the
# existing `protected-branches` verb can protect it.
#
# The branch is probed first with GET /projects/:id/repository/branches/:branch:
# a 200 means it already exists, so the command refuses with an explicit
# "already exists" diagnostic and sends NO POST. A 404 is the only status that
# permits the create. The create is POST /projects/:id/repository/branches with
# a JSON body {branch, ref}. A POST 400/409 whose body reports "already exists"
# is also classified as already-exists (no success claimed). Permission denial,
# transport failure and every other non-2xx fail closed and never claim success.
# Output is value-free: the PAT travels only in the PRIVATE-TOKEN header set by
# api_call and is never echoed; raw response bodies are never printed.

# Local safety allowlist for a branch/ref name. The server still enforces the
# full git-refname grammar; this only refuses path traversal (`..`), option
# injection (leading `-`), shell metacharacters, `@{` and malformed shapes
# before any request is sent.
branch_create_valid_refname() {
  local name="${1:-}"
  [[ -n "$name" ]] || return 1
  [[ "$name" == -* ]] && return 1
  [[ "$name" == /* || "$name" == */ ]] && return 1
  [[ "$name" == *//* || "$name" == *..* ]] && return 1
  [[ "$name" == *"@{"* ]] && return 1
  [[ "$name" == *. || "$name" == *.lock ]] && return 1
  [[ "$name" == *[^A-Za-z0-9_./-]* ]] && return 1
  return 0
}

# Returns 0 = branch exists, 1 = absent (safe to create), 2 = fail closed.
branch_create_probe() {
  local project_path="$1" pat="$2" branch="$3" rc=0
  local encoded_path encoded_branch
  encoded_path=$(url_encode_path "$project_path")
  encoded_branch=$(python3 -c 'import sys, urllib.parse; print(urllib.parse.quote(sys.argv[1], safe=""))' "$branch") || {
    echo "[ERROR] branch-create: could not encode branch '$branch'; refusing (fail closed)." >&2
    return 2
  }
  api_get "/projects/$encoded_path/repository/branches/$encoded_branch" "$pat" || rc=$?
  if (( rc != 0 )); then
    echo "[ERROR] branch-create: existence probe for branch '$branch' failed (transport error); refusing (fail closed)." >&2
    return 2
  fi
  case "$_API_STATUS" in
    200) return 0 ;;
    404) return 1 ;;
    *)
      echo "[ERROR] branch-create: existence probe for branch '$branch' failed (HTTP ${_API_STATUS:-unknown}); refusing (fail closed)." >&2
      api_error_hint "$_API_STATUS" "$project_path"
      return 2 ;;
  esac
}

# Prints "yes" when a POST create-error body reports the branch already exists.
branch_create_response_is_exists() {
  printf '%s' "$1" | python3 -c '
import json, sys
raw = sys.stdin.read()
low = raw.lower()
if "already exists" in low or "already been taken" in low:
    print("yes"); sys.exit(0)
try:
    data = json.loads(raw)
except Exception:
    print("no"); sys.exit(0)

def texts(value):
    if isinstance(value, str):
        yield value
    elif isinstance(value, list):
        for item in value:
            for text in texts(item):
                yield text
    elif isinstance(value, dict):
        for item in value.values():
            for text in texts(item):
                yield text

msg = data.get("message") if isinstance(data, dict) else None
for text in texts(msg):
    low = text.lower()
    if "already exists" in low or "already been taken" in low:
        print("yes"); sys.exit(0)
print("no")
'
}

# Prints "<name>\t<short-sha>" from a 200/201 create response.
branch_create_parse_result() {
  python3 -c '
import json, sys
try:
    data = json.loads(sys.stdin.read() or "null")
except (ValueError, TypeError):
    sys.exit(2)
if not isinstance(data, dict):
    sys.exit(2)
name = data.get("name")
commit = data.get("commit")
short = ""
if isinstance(commit, dict):
    short = commit.get("short_id") or ""
    if not short:
        full = commit.get("id")
        short = full[:8] if isinstance(full, str) else ""
if not isinstance(name, str) or not name:
    sys.exit(2)
print(name + "\t" + short)
'
}

cmd_branch_create() {
  if (( $# < 3 )); then
    echo "[ERROR] Usage: branch-create <project-path> <agent> <branch> --from <ref>" >&2
    return 1
  fi
  local project_path="$1" agent="$2" branch="$3"
  shift 3

  local from_ref=""
  while (( $# > 0 )); do
    case "$1" in
      --from)
        if (( $# < 2 )) || [[ "$2" == --* ]]; then
          echo "[ERROR] branch-create: --from requires a value." >&2; return 1
        fi
        from_ref="$2"; shift 2 ;;
      *)
        echo "[ERROR] Unknown branch-create option: $1. See help." >&2; return 1 ;;
    esac
  done

  validate_agent "$agent" || return 1

  if [[ -z "$from_ref" ]]; then
    echo "[ERROR] branch-create: --from <ref> is required (e.g. --from develop)." >&2
    return 1
  fi

  # Project path: namespaced, no traversal, safe characters only.
  if [[ -z "$project_path" || "$project_path" == /* || "$project_path" == */ ||
        "$project_path" == *//* || "$project_path" == *..* ||
        "$project_path" == *[^A-Za-z0-9_./-]* ]]; then
    echo "[ERROR] branch-create: invalid project path '$project_path' (expected e.g. oelite/helios/nexus-dashboard)." >&2
    return 1
  fi

  if ! branch_create_valid_refname "$branch"; then
    echo "[ERROR] branch-create: invalid branch name '$branch' (no traversal, no leading '-', safe characters only)." >&2
    return 1
  fi
  if ! branch_create_valid_refname "$from_ref"; then
    echo "[ERROR] branch-create: invalid --from ref '$from_ref' (no traversal, no leading '-', safe characters only)." >&2
    return 1
  fi

  local pat
  pat=$(get_pat "$agent")
  if [[ -z "$pat" ]]; then
    echo "[ERROR] branch-create: no PAT available for '$agent'; run setup. No request sent." >&2
    return 1
  fi

  # 1. Refuse before any write when the branch already exists.
  local probe=0
  branch_create_probe "$project_path" "$pat" "$branch" || probe=$?
  if (( probe == 0 )); then
    echo "[ERROR] branch-create: branch '$branch' already exists on '$project_path'; refusing to create and making no changes." >&2
    return 1
  fi
  if (( probe == 2 )); then
    return 1
  fi

  # 2. Create the branch from <ref>.
  local encoded_path data
  encoded_path=$(url_encode_path "$project_path")
  data=$(python3 -c '
import json, sys
branch, ref = sys.argv[1:3]
print(json.dumps({"branch": branch, "ref": ref}))
' "$branch" "$from_ref") || {
    echo "[ERROR] branch-create: failed to build the create payload; no request sent." >&2
    return 1
  }

  local create_rc=0
  api_post "/projects/$encoded_path/repository/branches" "$pat" "$data" || create_rc=$?

  if (( create_rc == 0 )); then
    case "$_API_STATUS" in
      200|201)
        local parsed="" result_name="" short_sha=""
        parsed=$(printf '%s' "$_API_RESPONSE" | branch_create_parse_result) || parsed=""
        if [[ -n "$parsed" ]]; then
          result_name="${parsed%%$'\t'*}"
          short_sha="${parsed#*$'\t'}"
        fi
        [[ -z "$result_name" ]] && result_name="$branch"
        echo "[OK] Branch created: $result_name"
        echo "  Project: $project_path"
        echo "  From:    $from_ref"
        echo "  Commit:  ${short_sha:-(not returned)}"
        return 0 ;;
    esac
  fi

  # 3. Classify failure without ever echoing the raw body or the credential.
  local exists_flag="no"
  exists_flag=$(branch_create_response_is_exists "${_API_RESPONSE:-}") || exists_flag="no"
  [[ -n "$exists_flag" ]] || exists_flag="no"
  if [[ "$exists_flag" == "yes" ]]; then
    echo "[ERROR] branch-create: branch '$branch' already exists on '$project_path' (GitLab rejected the create); refusing and claiming no success." >&2
    return 1
  fi

  if (( create_rc != 0 )); then
    echo "[ERROR] branch-create: failed to create branch '$branch' on '$project_path' (transport failure); no success claimed." >&2
    return 1
  fi

  echo "[ERROR] branch-create: failed to create branch '$branch' on '$project_path' (HTTP ${_API_STATUS:-unknown}); no success claimed." >&2
  api_error_hint "$_API_STATUS" "$project_path"
  case "$_API_STATUS" in
    401|403)
      echo "[ERROR] branch-create: the '$agent' PAT lacks permission to create branches on '$project_path' (fail closed; no branch created)." >&2 ;;
    404)
      echo "[ERROR] branch-create: project '$project_path' or ref '$from_ref' was not found (HTTP 404); no branch created." >&2 ;;
  esac
  return 1
}

cmd_protected_branches() {
  local project_path="${1:-}"
  local agent="${2:-}"

  [[ -z "$project_path" ]] && { echo "[ERROR] Project path required" >&2; return 1; }
  validate_agent "$agent" || return 1

  local pat
  pat=$(get_pat "$agent")

  local encoded_path
  encoded_path=$(url_encode_path "$project_path")
  api_get "/projects/$encoded_path/protected_branches" "$pat"

  if [[ "$_API_STATUS" != "200" ]]; then
    echo "[ERROR] Failed to list protected branches on $project_path (HTTP $_API_STATUS)" >&2
    api_error_hint "$_API_STATUS" "$project_path"
    return 1
  fi

  printf '%s\n' "$_API_RESPONSE" | python3 -c '
import json, sys
branches = json.load(sys.stdin)
if not isinstance(branches, list):
    raise SystemExit("[ERROR] Unexpected protected branches response")
if not branches:
    print("No protected branches found.")
    raise SystemExit(0)
print("NAME                 | CODE OWNER | FORCE PUSH | PUSH ACCESS | MERGE ACCESS | UNPROTECT ACCESS")
print("-" * 105)
for pb in branches:
    def levels(key):
        return ",".join(str(item.get("access_level_description") or item.get("access_level") or item) for item in (pb.get(key) or [])) or "(none)"
    print("{:<20} | {:<10} | {:<10} | {:<11} | {:<12} | {}".format(
        pb.get("name", ""), str(pb.get("code_owner_approval_required")).lower(),
        str(pb.get("allow_force_push")).lower(), levels("push_access_levels"),
        levels("merge_access_levels"), levels("unprotect_access_levels")))
'
}

cmd_protected_branch_show() {
  local project_path="${1:-}"
  local agent="${2:-}"
  local branch="${3:-}"

  [[ -z "$project_path" ]] && { echo "[ERROR] Project path required" >&2; return 1; }
  [[ -z "$branch" ]] && { echo "[ERROR] Branch name required" >&2; return 1; }
  validate_agent "$agent" || return 1

  local pat
  pat=$(get_pat "$agent")

  local encoded_path
  encoded_path=$(url_encode_path "$project_path")
  local branch_enc
  branch_enc=$(python3 -c 'import urllib.parse, sys; print(urllib.parse.quote(sys.argv[1], safe=""))' "$branch")

  # Read-only diagnosis: reports the exact HTTP status of the single-branch
  # protected-branch endpoint without mutating anything.
  api_get "/projects/$encoded_path/protected_branches/$branch_enc" "$pat"

  if [[ "$_API_STATUS" == "200" ]]; then
    printf '%s\n' "$_API_RESPONSE" | python3 -c '
import json, sys
pb = json.load(sys.stdin)
print("[OK] Protected branch found on " + sys.argv[1] + ":")
print("  name:                         " + str(pb.get("name")))
print("  code_owner_approval_required: " + str(pb.get("code_owner_approval_required")).lower())
print("  allow_force_push:             " + str(pb.get("allow_force_push")).lower())
for label, key in (("push", "push_access_levels"), ("merge", "merge_access_levels"), ("unprotect", "unprotect_access_levels")):
    levels = pb.get(key) or []
    rendered = ", ".join(
        str(level.get("access_level_description") or level.get("access_level") or level)
        for level in levels
    )
    print("  " + label + "_access_levels:         " + (rendered or "(none)"))
' "$project_path"
    return 0
  fi

  if [[ "$_API_STATUS" == "404" ]]; then
    echo "[OK] No protected branch '$branch' found on $project_path (HTTP 404) - branch is not protected or is not visible to this PAT" >&2
    return 2
  fi

  echo "[ERROR] Failed to read protected branch $branch on $project_path (HTTP $_API_STATUS)" >&2
  api_error_hint "$_API_STATUS" "$project_path"
  return 1
}

# ── #306: protected tags (oelite/helios/nexus#243 AC2) ─────────────────────
# Syntax:
#   protected-tags <project-path> [agent]
#
# Lists the project's protected-tag rules (GET /projects/:id/protected_tags)
# as a value-free table: tag name and the create-access-level label. This is
# the read-only evidence surface for the tag-deploy guard — a rule with
# create access "No one (0)" on `uat`/`main`/`master`/`develop` means nobody
# can create such a tag on ANY commit, including historical commits whose
# `.gitlab-ci.yml` still admits tag pipelines. Strictly read-only: it never
# echoes a token or the raw response body, and a malformed/ambiguous response
# fails closed with no partial table. Defaults to emma's PAT.
cmd_protected_tags() {
  local project_path="${1:-}"
  local agent="${2:-emma}"

  [[ -z "$project_path" ]] && { echo "[ERROR] Project path required" >&2; return 1; }
  validate_agent "$agent" || return 1

  local pat
  pat=$(get_pat "$agent")

  local entries_file
  entries_file=$(mktemp) || { echo "[ERROR] protected-tags: cannot create a temporary file." >&2; return 1; }
  if ! protected_tags_collect "$project_path" "$pat" "$entries_file"; then
    rm -f "$entries_file"
    return 1
  fi

  local render_ok=0
  python3 - "$entries_file" "$project_path" <<'PYTAGS' || render_ok=1
import json, sys

path, project = sys.argv[1], sys.argv[2]
try:
    with open(path) as handle:
        entries = json.load(handle)
except ValueError:
    sys.exit(1)
if not isinstance(entries, list):
    sys.exit(1)

LABELS = {0: "No one", 30: "Developer", 40: "Maintainer"}


def render(levels):
    rendered = []
    for level in levels:
        if not isinstance(level, dict):
            sys.exit(1)
        value = level.get("access_level")
        if isinstance(value, bool) or not isinstance(value, int):
            sys.exit(1)
        label = level.get("access_level_description")
        if not isinstance(label, str) or not label:
            label = LABELS.get(value, "Unknown")
        rendered.append("{} ({})".format(label, value))
    return ", ".join(rendered) or "(none)"


rows = []
for entry in entries:
    if not isinstance(entry, dict):
        sys.exit(1)
    name = entry.get("name")
    levels = entry.get("create_access_levels")
    if not isinstance(name, str) or not name or not isinstance(levels, list):
        sys.exit(1)
    rows.append((name, render(levels)))

lines = ["Project:              {}".format(project),
         "Protected tags:       {}".format(len(rows))]
if not rows:
    lines.append("No protected tags found.")
else:
    lines.append("{:<40} | CREATE ACCESS LEVEL".format("NAME"))
    lines.append("-" * 70)
    for name, access in sorted(rows):
        lines.append("{:<40} | {}".format(name[:38], access))
for line in lines:
    print(line)
PYTAGS
  rm -f "$entries_file"
  if (( render_ok != 0 )); then
    echo "[ERROR] protected-tags: malformed or ambiguous protected-tag evidence for $project_path; no table printed." >&2
    return 1
  fi
  return 0
}

# Syntax:
#   protected-tags-set <project-path> [agent] --tag <name> --create-access-level <0|30|40>
#
# Creates a protected-tag rule (POST /projects/:id/protected_tags). Emma-only
# (see protected_tags_set_parse_args). Fail-closed contract:
#   * an existing rule with exactly the requested level is a verified no-op;
#   * an existing rule with a different level is REFUSED (POST cannot update a
#     rule, and removing it is a separate, explicitly authorized action) —
#     protection is never silently rewritten or weakened;
#   * only HTTP 2xx counts as write-attempted, and acceptance is never
#     verification: success is reported only after an independent read-back.
# Output is value-free — no token, no raw response body.
cmd_protected_tags_set() {
  emulate -L zsh
  unsetopt xtrace
  local project_path="${1:-}"
  local agent="emma" tag_name="" create_level="" seen_tag=0 seen_level=0
  protected_tags_set_parse_args "$@" || return 1

  local pat
  if ! pat=$(get_pat "$agent" 2>/dev/null) || [[ -z "$pat" ]]; then
    echo "[ERROR] protected-tags-set: no GitLab credential available; verify with setup." >&2
    return 1
  fi

  local level_label
  level_label=$(protected_tags_level_label "$create_level")

  # Preflight read: authoritative current state.
  local existing_levels
  if ! existing_levels=$(protected_tags_levels_for "$project_path" "$pat" "$tag_name"); then
    echo "[ERROR] protected-tags-set preflight: unable to read current protected tags for $project_path (fail closed). No write attempted." >&2
    return 1
  fi

  if [[ -n "$existing_levels" ]]; then
    if [[ "$existing_levels" == "$create_level" ]]; then
      echo "[OK] protected-tags-set: tag '$tag_name' is already protected with create access $level_label ($create_level) on $project_path (no write needed)."
      return 0
    fi
    echo "[ERROR] protected-tags-set: tag '$tag_name' is already protected on $project_path with create access level(s) $existing_levels; requested $level_label ($create_level). POST /projects/:id/protected_tags cannot change an existing rule, and removing the current protection is a separate, explicitly authorized action. No write attempted." >&2
    return 1
  fi

  local encoded_path payload
  encoded_path=$(url_encode_path "$project_path")
  # tag_name is allowlisted by the parser (letters, digits, '.', '_', '/', '-'),
  # so it cannot terminate or escape this JSON string.
  payload="{\"name\":\"$tag_name\",\"create_access_level\":$create_level}"

  _API_STATUS=""; _API_RESPONSE=""; _API_HEADERS=""
  if ! api_post "/projects/$encoded_path/protected_tags" "$pat" "$payload" >/dev/null 2>&1 || [[ "$_API_STATUS" != 201 && "$_API_STATUS" != 200 ]]; then
    echo "[ERROR] protected-tags-set write: HTTP ${_API_STATUS:-none} protecting tag '$tag_name' on $project_path; the write was attempted but NOT verified. Inspect authoritative GitLab state before retrying." >&2
    api_error_hint "$_API_STATUS" "$project_path"
    return 1
  fi

  # Read-back: a write response is never verification; re-read and assert.
  local verified_levels
  if ! verified_levels=$(protected_tags_levels_for "$project_path" "$pat" "$tag_name"); then
    echo "[ERROR] protected-tags-set read-back: unable to read protected tags for $project_path; the write was attempted but NOT verified." >&2
    return 1
  fi
  if [[ "$verified_levels" != "$create_level" ]]; then
    echo "[ERROR] protected-tags-set read-back mismatch: requested create access $create_level, observed '${verified_levels:-absent}' for tag '$tag_name' on $project_path. The write was NOT verified." >&2
    return 1
  fi

  print "[READBACK] project=$project_path"
  print "[READBACK] tag=$tag_name create_access_level=$create_level ($level_label) (verified)"
  echo "[OK] protected-tags-set: tag '$tag_name' protected with create access $level_label ($create_level) on $project_path."
}

# Syntax:
#   project-variable-set <project-path> [agent] --key <NAME>
#     (--value <V> | --value-stdin | --value-env <VARNAME>)
#     [--protected true|false] [--masked true|false] [--environment-scope <env>]
#
# Creates or updates a project CI/CD variable (POST /projects/:id/variables,
# falling back to PUT /projects/:id/variables/:key when GitLab answers HTTP 400
# "has already been taken" — upsert semantics; the taken path is reported).
# Emma-only (see project_variable_set_parse_args). Fail-closed contract:
#   * the value is validated against GitLab masking constraints BEFORE the API
#     call when --masked true;
#   * a secret value never rides argv: --masked true together with --value is
#     refused before any request (#160);
#   * only HTTP 2xx counts as write-attempted, transport failure fails closed,
#     and acceptance is never verification: success is reported only after an
#     independent read-back of GET /projects/:id/variables/:key;
#   * output is value-free — no value, no raw response body, no token.
# The durable identity audit (#254) records the attempt before the first API
# call and the outcome after it.
cmd_project_variable_set() {
  local agent="emma" var_key="" var_value="" value_source="none" value_env_name=""
  local protected="true" masked="false" env_scope=""
  local seen_key=0 seen_value_source=0 seen_protected=0 seen_masked=0 seen_scope=0
  project_variable_set_parse_args "$@" || return 1
  # #254: the attempt record is written BEFORE the first API call and the
  # outcome after it. The audit target carries the project path and variable
  # key only — never the value, never the environment scope.
  identity_audit_run "project-variable-set" "$agent" "${1:-} $var_key" cmd_project_variable_set_impl "$@"
}

cmd_project_variable_set_impl() {
  emulate -L zsh
  unsetopt xtrace
  local agent="emma" var_key="" var_value="" value_source="none" value_env_name=""
  local protected="true" masked="false" env_scope=""
  local seen_key=0 seen_value_source=0 seen_protected=0 seen_masked=0 seen_scope=0
  local project_path="${1:-}"
  project_variable_set_parse_args "$@" || return 1

  # Value transport: read offline, before any credential or API call.
  local value=""
  case "$value_source" in
    argv)
      # #160: argv transport is acceptable only for non-secret material; a
      # masked (secret) value never rides argv (refused below).
      echo "[WARN] project-variable-set: --value places the value in argv, which is visible in shell history and process listings (#160). Prefer --value-stdin or --value-env <VARNAME> for secret material." >&2
      value="$var_value" ;;
    stdin) value=$(cat) ;;
    env)
      value="${(P)value_env_name:-}"
      if [[ -z "$value" ]]; then
        echo "[ERROR] project-variable-set: environment variable $value_env_name is empty or unset. No request was sent." >&2
        return 1
      fi ;;
  esac
  if [[ -z "$value" ]]; then
    echo "[ERROR] project-variable-set: the value source produced an empty value. No request was sent." >&2
    return 1
  fi

  # Masking constraints are validated BEFORE any request (detectable offline).
  if [[ "$masked" == true ]]; then
    if [[ "$value_source" == argv ]]; then
      echo "[ERROR] project-variable-set: --masked true rejects --value: secret values must not be passed via argv (#160); use --value-stdin or --value-env <VARNAME>. No request was sent." >&2
      return 1
    fi
    ci_var_masking_check "$value" || return 1
  fi

  local pat
  if ! pat=$(get_pat "$agent" 2>/dev/null) || [[ -z "$pat" ]]; then
    echo "[ERROR] project-variable-set: no GitLab credential available; verify with setup." >&2
    return 1
  fi

  local encoded_path encoded_key scope_filter=""
  encoded_path=$(url_encode_path "$project_path")
  encoded_key=$(url_encode_path_segment "$var_key")
  if [[ -n "$env_scope" ]]; then
    # Percent-encoded brackets keep curl's URL globbing out of the query
    # string (same pattern as ci-variable-delete).
    scope_filter="filter%5Benvironment_scope%5D=$(url_encode_query "$env_scope")"
  fi
  local var_endpoint="/projects/$encoded_path/variables/$encoded_key"
  [[ -n "$scope_filter" ]] && var_endpoint+="?$scope_filter"

  local payload
  if ! payload=$(printf '%s' "$value" | ci_var_build_payload "$var_key" "$protected" "$masked" "$env_scope"); then
    echo "[ERROR] project-variable-set: unable to build the request payload. No request was sent." >&2
    return 1
  fi

  # Upsert: POST first; on GitLab's duplicate-key marker switch to PUT and
  # name the path taken. Only 2xx counts as write-attempted.
  local action path_taken
  _API_STATUS=""; _API_RESPONSE=""; _API_HEADERS=""
  if ! api_post "/projects/$encoded_path/variables" "$pat" "$payload" >/dev/null 2>&1; then
    echo "[ERROR] project-variable-set: transport failure creating variable $var_key on $project_path (HTTP ${_API_STATUS:-none}); the request may have reached GitLab, so the outcome is unverified. Inspect authoritative state before retrying." >&2
    return 1
  fi
  action="created"; path_taken="POST"
  if [[ "$_API_STATUS" != 200 && "$_API_STATUS" != 201 ]]; then
    if [[ "$_API_STATUS" == 400 ]] && printf '%s' "$_API_RESPONSE" | grep -qi "has already been taken"; then
      # Duplicate (key, environment_scope): switch to the update path.
      _API_STATUS=""; _API_RESPONSE=""; _API_HEADERS=""
      if ! api_put "$var_endpoint" "$pat" "$payload" >/dev/null 2>&1; then
        echo "[ERROR] project-variable-set: transport failure updating variable $var_key on $project_path (HTTP ${_API_STATUS:-none}); the request may have reached GitLab, so the outcome is unverified. Inspect authoritative state before retrying." >&2
        return 1
      fi
      if [[ "$_API_STATUS" == 400 ]] && printf '%s' "$_API_RESPONSE" | grep -qi "multiple variables"; then
        echo "[ERROR] project-variable-set: multiple variables share key '$var_key' on $project_path; GitLab requires filter[environment_scope]. Re-run with --environment-scope to select one. No update performed." >&2
        return 1
      fi
      if [[ "$_API_STATUS" != 200 && "$_API_STATUS" != 201 ]]; then
        echo "[ERROR] project-variable-set write: HTTP ${_API_STATUS:-none} updating variable $var_key on $project_path; the write was attempted but NOT verified. Inspect authoritative GitLab state before retrying." >&2
        api_error_hint "$_API_STATUS" "$project_path"
        return 1
      fi
      action="updated"; path_taken="PUT"
    else
      echo "[ERROR] project-variable-set write: HTTP ${_API_STATUS:-none} creating variable $var_key on $project_path; the write was attempted but NOT verified. Inspect authoritative GitLab state before retrying." >&2
      api_error_hint "$_API_STATUS" "$project_path"
      return 1
    fi
  fi

  # Read-back: a write response is never verification; re-read and assert.
  # Value-free: only the flags and the value LENGTH are ever printed.
  _API_STATUS=""; _API_RESPONSE=""; _API_HEADERS=""
  if ! api_get "$var_endpoint" "$pat" >/dev/null 2>&1 || [[ "$_API_STATUS" != 200 ]]; then
    if [[ "$_API_STATUS" == 400 ]] && printf '%s' "$_API_RESPONSE" | grep -qi "multiple variables"; then
      echo "[ERROR] project-variable-set read-back: multiple variables share key '$var_key' on $project_path; GitLab requires filter[environment_scope]. The write was attempted but NOT verified." >&2
      return 1
    fi
    echo "[ERROR] project-variable-set read-back: HTTP ${_API_STATUS:-none} reading variable $var_key on $project_path; the write was attempted but NOT verified." >&2
    api_error_hint "$_API_STATUS" "$project_path"
    return 1
  fi

  local observed
  if ! observed=$(printf '%s' "$_API_RESPONSE" | python3 -c '
import json, sys
try:
    d = json.load(sys.stdin)
except ValueError:
    sys.exit(2)
if not isinstance(d, dict):
    sys.exit(2)
fields = ("key", "protected", "masked", "environment_scope", "value")
if any(f not in d for f in fields):
    sys.exit(3)
value = d.get("value")
vlen = len(value) if isinstance(value, str) else -1
print(str(d.get("key")))
print("true" if d.get("protected") is True else "false")
print("true" if d.get("masked") is True else "false")
print(str(d.get("environment_scope")))
print(str(vlen))
') || [[ -z "$observed" ]]; then
    echo "[ERROR] project-variable-set read-back: malformed or ambiguous variable evidence for '$var_key' on $project_path; the write was attempted but NOT verified." >&2
    return 1
  fi

  local obs_key obs_protected obs_masked obs_scope obs_vlen
  obs_key=$(sed -n '1p' <<< "$observed")
  obs_protected=$(sed -n '2p' <<< "$observed")
  obs_masked=$(sed -n '3p' <<< "$observed")
  obs_scope=$(sed -n '4p' <<< "$observed")
  obs_vlen=$(sed -n '5p' <<< "$observed")

  if [[ "$obs_key" != "$var_key" || "$obs_protected" != "$protected" ||
        "$obs_masked" != "$masked" || "$obs_scope" != "${env_scope:-*}" ]] || [[ "$obs_vlen" == "-1" ]]; then
    echo "[ERROR] project-variable-set read-back mismatch: requested key=$var_key protected=$protected masked=$masked environment_scope=${env_scope:-*}, observed key=$obs_key protected=$obs_protected masked=$obs_masked environment_scope=$obs_scope value=$([ "$obs_vlen" == "-1" ] && echo absent || echo present). The write was NOT verified." >&2
    return 1
  fi

  print "[READBACK] project=$project_path"
  print "[READBACK] key=$obs_key protected=$obs_protected masked=$obs_masked environment_scope=$obs_scope value: present (len $obs_vlen) (verified)"
  echo "[OK] project-variable-set: variable $var_key $action on $project_path (protected=$protected masked=$masked environment_scope=${env_scope:-*}) (path: $path_taken, action: $action)."

  return 0
}

# Collect every protected-tag entry into ONE JSON array written to <out_file>.
# Follows GitLab's X-Next-Page up to a bounded 10 pages (1000 entries) and
# fails closed rather than print a truncated list: a full page with no forward
# pagination metadata is ambiguous evidence, not a last page.
protected_tags_collect() {
  local project_path="$1" pat="$2" out_file="$3"
  local encoded_path page=1 pages=0 raw_file
  # Hoisted above the loop: with typeset_silent unset, a `local` declared inside
  # the loop re-prints already-set params on each iteration, and that text leaks
  # into the captured listing/read-back channels (false "already protected").
  local next_page page_count page_rc=0
  local _API_STATUS="" _API_RESPONSE="" _API_HEADERS=""
  encoded_path=$(url_encode_path "$project_path")
  raw_file=$(mktemp) || return 1
  : > "$raw_file"

  while :; do
    pages=$(( pages + 1 ))
    if (( pages > 10 )); then
      echo "[ERROR] protected-tags: pagination exceeded 10 pages (1000 entries) on $project_path; refusing a partial table." >&2
      rm -f "$raw_file"
      return 1
    fi
    _API_STATUS=""; _API_RESPONSE=""; _API_HEADERS=""
    if ! api_get "/projects/$encoded_path/protected_tags?per_page=100&page=$page" "$pat" >/dev/null 2>&1 || [[ "$_API_STATUS" != 200 ]]; then
      echo "[ERROR] protected-tags: unable to read protected tags for $project_path (HTTP ${_API_STATUS:-none})." >&2
      api_error_hint "$_API_STATUS" "$project_path"
      rm -f "$raw_file"
      return 1
    fi
    printf '%s\n' "$_API_RESPONSE" >> "$raw_file"

    next_page=$(api_header "x-next-page")
    if [[ -n "$next_page" ]]; then
      if ! is_uint "$next_page"; then
        echo "[ERROR] protected-tags: malformed X-Next-Page header on $project_path; refusing to trust incomplete pagination." >&2
        rm -f "$raw_file"
        return 1
      fi
      page="$next_page"
      continue
    fi
    page_count=$(printf '%s' "$_API_RESPONSE" | python3 -c 'import json, sys
try:
    data = json.load(sys.stdin)
except ValueError:
    sys.exit(1)
sys.stdout.write(str(len(data)) if isinstance(data, list) else "-1")' 2>/dev/null) || page_rc=1
    if (( page_rc != 0 )) || [[ "$page_count" == "-1" ]]; then
      echo "[ERROR] protected-tags: malformed protected-tag response for $project_path; no table printed." >&2
      rm -f "$raw_file"
      return 1
    fi
    if [[ "$page_count" == "100" ]]; then
      echo "[ERROR] protected-tags: page 1 is full but GitLab returned no X-Next-Page header on $project_path; refusing a possibly truncated table." >&2
      rm -f "$raw_file"
      return 1
    fi
    break
  done

  local merge_ok=0
  python3 - "$raw_file" "$out_file" <<'PYMERGE' || merge_ok=1
import json, sys

entries = []
with open(sys.argv[1]) as handle:
    for line in handle:
        line = line.strip()
        if not line:
            continue
        data = json.loads(line)
        if not isinstance(data, list):
            sys.exit(1)
        entries.extend(data)
with open(sys.argv[2], "w") as handle:
    json.dump(entries, handle)
PYMERGE
  rm -f "$raw_file"
  (( merge_ok == 0 )) || return 1
  return 0
}

# Print the sorted comma-separated create access levels of <tag> from a
# collected entries file; prints nothing when the tag is not protected.
# Exits nonzero on malformed evidence (fail closed).
protected_tags_entry_levels() {
  python3 - "$1" "$2" <<'PYENTRY'
import json, sys

path, tag = sys.argv[1], sys.argv[2]
try:
    with open(path) as handle:
        entries = json.load(handle)
except ValueError:
    sys.exit(1)
if not isinstance(entries, list):
    sys.exit(1)

found = None
for entry in entries:
    if not isinstance(entry, dict):
        sys.exit(1)
    name = entry.get("name")
    levels = entry.get("create_access_levels")
    if not isinstance(name, str) or not name or not isinstance(levels, list):
        sys.exit(1)
    parsed = []
    for level in levels:
        if not isinstance(level, dict):
            sys.exit(1)
        value = level.get("access_level")
        if isinstance(value, bool) or not isinstance(value, int):
            sys.exit(1)
        parsed.append(value)
    if name == tag:
        found = parsed

if found is not None:
    print(",".join(str(value) for value in sorted(found)))
PYENTRY
}

# <project> <pat> <tag> -> create access levels of <tag> ("" when absent).
protected_tags_levels_for() {
  local project_path="$1" pat="$2" tag="$3"
  local entries_file rc=0
  entries_file=$(mktemp) || return 1
  if ! protected_tags_collect "$project_path" "$pat" "$entries_file"; then
    rm -f "$entries_file"
    return 1
  fi
  protected_tags_entry_levels "$entries_file" "$tag" || rc=$?
  rm -f "$entries_file"
  return "$rc"
}

# 0 => "No one", 30 => "Developer", 40 => "Maintainer" (GitLab's documented
# create-access levels for protected tags).
protected_tags_level_label() {
  case "$1" in
    0)  print -r -- "No one" ;;
    30) print -r -- "Developer" ;;
    40) print -r -- "Maintainer" ;;
    *)  print -r -- "Unknown" ;;
  esac
}

cmd_pipeline_must_succeed() {
  local project_path="${1:-}"
  local agent="${2:-}"
  local state="${3:-}"

  local value
  case "$state" in
    on)  value=true ;;
    off) value=false ;;
    *)   echo "[ERROR] State must be 'on' or 'off'" >&2; return 1 ;;
  esac
  validate_agent "$agent" || return 1

  local pat
  pat=$(get_pat "$agent")

  local encoded_path
  encoded_path=$(url_encode_path "$project_path")

  api_put "/projects/$encoded_path" "$pat" "{\"only_allow_merge_if_pipeline_succeeds\":$value}"

  if [[ "$_API_STATUS" != "200" ]]; then
    echo "[ERROR] Failed to set only_allow_merge_if_pipeline_succeeds=$state on $project_path (HTTP $_API_STATUS)" >&2
    api_error_hint "$_API_STATUS" "$project_path"
    return 1
  fi

  local confirmed
  confirmed=$(json_scalar "only_allow_merge_if_pipeline_succeeds" "" <<< "$_API_RESPONSE")
  if [[ "$confirmed" != "$value" ]]; then
    echo "[ERROR] Project response did not confirm only_allow_merge_if_pipeline_succeeds=$state" >&2
    return 1
  fi

  echo "[OK] only_allow_merge_if_pipeline_succeeds=$state set on $project_path"
}

cmd_project_permissions() {
  local project_path="${1:-}"
  local agent="${2:-emma}"

  [[ -z "$project_path" ]] && { echo "[ERROR] Project path required" >&2; return 1; }
  validate_agent "$agent" || return 1

  local pat
  pat=$(get_pat "$agent")

  local encoded_path
  encoded_path=$(url_encode_path "$project_path")

  api_get "/projects/$encoded_path" "$pat"

  if [[ "$_API_STATUS" != "200" ]]; then
    echo "[ERROR] Failed to inspect project $project_path (HTTP $_API_STATUS)" >&2
    api_error_hint "$_API_STATUS" "$project_path"
    return 1
  fi

  printf '%s\n' "$_API_RESPONSE" | python3 -c '
import json, sys

project = json.load(sys.stdin)
permissions = project.get("permissions") or {}
levels = []
for key in ("project_access", "group_access"):
    entry = permissions.get(key)
    if isinstance(entry, dict) and isinstance(entry.get("access_level"), int):
        levels.append(entry["access_level"])
access = max(levels) if levels else None
print("Project:              {}".format(project.get("path_with_namespace", "")))
print("Caller access level:  {}".format(access if access is not None else "none"))
print("Visibility:           {}".format(project.get("visibility", "")))
'
}

cmd_project_approvals() {
  local project_path="${1:-}"
  local agent="${2:-emma}"

  [[ -z "$project_path" ]] && { echo "[ERROR] Project path required" >&2; return 1; }
  validate_agent "$agent" || return 1

  local pat
  pat=$(get_pat "$agent")

  local encoded_path
  encoded_path=$(url_encode_path "$project_path")

  api_get "/projects/$encoded_path/approvals" "$pat"

  if [[ "$_API_STATUS" != "200" ]]; then
    echo "[ERROR] Failed to read approval settings for $project_path (HTTP $_API_STATUS)" >&2
    api_error_hint "$_API_STATUS" "$project_path"
    echo "$_API_RESPONSE" >&2
    return 1
  fi

  printf '%s\n' "$_API_RESPONSE" | python3 -c '
import json, sys

settings = json.load(sys.stdin)
print("Project:                    {}".format(sys.argv[1]))
print("Approvals required:         {}".format(settings.get("approvals_required", 0)))
print("Approvals reset on push:    {}".format(settings.get("reset_approvals_on_push", "")))
print("Disable overwriting:        {}".format(settings.get("disable_overriding_approvers_per_merge_request", "")))
approvers = settings.get("approvers") or []
approver_groups = settings.get("approver_groups") or []
if approvers:
    print("Specific approvers:")
    for a in approvers:
        print("  - {}".format(a.get("user", {}).get("username", a.get("id", "?"))))
else:
    print("Specific approvers:         none (any eligible member may approve)")
if approver_groups:
    print("Approver groups:")
    for g in approver_groups:
        print("  - {}".format(g.get("group", {}).get("full_path", g.get("id", "?"))))
' "$project_path"
}

# ── #229: read-only diagnostic for the EE approval-setting surface ──
# Syntax:
#   project-approval-setting <project> [agent]
#
# Reads GET /projects/:id/merge_request_approval_setting (the EE surface that
# project-approvals-set writes to) and prints a value-free table of the setting
# objects (value / locked / inherited_from presence — never usernames, never
# the raw response, never a token). Read-only: it never writes. A 403 here is
# an entitlement/role boundary of the EE surface on this instance — a
# fail-closed diagnostic, never evidence that a setting is unset or that the
# endpoint is absent. Malformed evidence fails closed with no partial table.
cmd_project_approval_setting() {
  emulate -L zsh
  unsetopt xtrace
  local project_path="${1:-}"
  local agent="${2:-emma}"
  [[ -z "$project_path" ]] && { echo "[ERROR] project-approval-setting requires a namespaced project path." >&2; return 1; }
  validate_agent "$agent" || return 1

  local pat
  pat=$(get_pat "$agent")

  local encoded_path
  encoded_path=$(url_encode_path "$project_path")

  local _API_STATUS="" _API_RESPONSE="" _API_HEADERS=""
  if ! api_get "/projects/$encoded_path/merge_request_approval_setting" "$pat" >/dev/null 2>&1 || [[ "$_API_STATUS" != 200 ]]; then
    echo "[ERROR] project-approval-setting: unable to read the EE approval-setting surface for $project_path (HTTP ${_API_STATUS:-none})." >&2
    case "$_API_STATUS" in
      403) echo "[HINT] 403 on this endpoint is a Maintainer-role/entitlement boundary of the EE approval-setting surface for this credential (fail-closed; not evidence about setting values)." >&2 ;;
      404) echo "[HINT] 404 suggests the EE approval-setting surface is not exposed for this project on this GitLab version." >&2 ;;
    esac
    return 1
  fi

  printf '%s\n' "$_API_RESPONSE" | python3 -c '
import json, sys


def unique_object(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            raise ValueError()
        result[key] = value
    return result


try:
    body = json.loads(sys.stdin.read(), object_pairs_hook=unique_object)
except ValueError:
    sys.exit(1)

if not isinstance(body, dict) or not body:
    sys.exit(1)

# Validate EVERY entry before printing anything: a malformed row must fail
# closed with no partial table on stdout.
rows = []
for key in body:
    setting = body[key]
    if not isinstance(setting, dict):
        sys.exit(1)
    value = setting.get("value")
    locked = setting.get("locked")
    inherited = setting.get("inherited_from")
    if not isinstance(value, bool):
        sys.exit(1)
    if not isinstance(locked, bool):
        sys.exit(1)
    if inherited is not None and not isinstance(inherited, (str, int)):
        sys.exit(1)
    rows.append((key, "true" if value else "false", "true" if locked else "false"))

print("Project:                     {}".format(sys.argv[1]))
print("EE approval-setting surface: GET /projects/:id/merge_request_approval_setting")
print()
print("SETTING                                              VALUE     LOCKED")
for key, value, locked in rows:
    print("{:<52} {:<9} {}".format(key[:52], value, locked))
' "$project_path"
}

# Parse only the approval evidence needed by approvals-set. Never emit raw
# response values or parser errors, including when JSON contains duplicate keys.
approvals_set_parse() {
  python3 -c '
import json, sys


def unique_object(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            raise ValueError()
        result[key] = value
    return result


def invalid_constant(_):
    raise ValueError()


def require(condition):
    if not condition:
        raise ValueError()


body = json.load(sys.stdin, object_pairs_hook=unique_object, parse_constant=invalid_constant)
if sys.argv[1] == "rules":
    require(type(body) is list and len(body) <= 100)
    ids = set()
    gate = None
    for rule in body:
        require(type(rule) is dict)
        rule_id = rule.get("id")
        count = rule.get("approvals_required")
        kind = rule.get("rule_type")
        require(type(rule_id) is int and 0 < rule_id <= 2**63 - 1 and rule_id not in ids)
        require(type(count) is int and 0 <= count <= 100)
        require(kind in ("any_approver", "regular", "report_approver", "code_owner"))
        ids.add(rule_id)
        if kind == "any_approver":
            require(gate is None)
            # Updating a scoped rule or omitting existing approvers could
            # weaken it. Only handle the default, unscoped rule here.
            require(rule.get("applies_to_all_protected_branches") is False)
            require(rule.get("contains_hidden_groups") is False)
            require(all(rule.get(key) == [] for key in ("protected_branches", "users", "groups")))
            gate = (rule_id, count)
    print(len(body), *(gate or (0, 0)))
else:
    require(type(body) is dict)
    for key in ("retain_approvals_on_push", "allow_author_approval", "allow_committer_approval",
                "allow_overrides_to_approver_list_per_merge_request"):
        setting = body.get(key)
        require(type(setting) is dict and type(setting.get("value")) is bool)
        require(type(setting.get("locked")) is bool)
    print(" ".join("{}:{}".format(body[key]["value"], body[key]["locked"]).lower() for key in sys.argv[2:]))
' "$@" 2>/dev/null
}

approvals_set_http_error() {
  local stage="$1"
  case "$_API_STATUS" in
    401) echo "[ERROR] approvals-set $stage: HTTP 401; verify GitLab credentials with setup." >&2 ;;
    403|404) echo "[ERROR] approvals-set $stage: HTTP $_API_STATUS; check project access, GitLab tier and instance policy." >&2 ;;
    [1-5][0-9][0-9]) echo "[ERROR] approvals-set $stage: HTTP $_API_STATUS." >&2 ;;
    *) echo "[ERROR] approvals-set $stage: no usable HTTP response; check connectivity." >&2 ;;
  esac
  return 1
}

# Only accept GitLab offset-pagination links that describe one complete page.
# Link targets are parsed as evidence, never followed. Reject folded values
# rather than validating just the first line of an ambiguous header.
approvals_set_single_page_link() {
  python3 -c '
import re, sys
from urllib.parse import parse_qsl, urlsplit

BAD_ESCAPE = re.compile(r"%(?![0-9a-fA-F]{2})")
SEGMENT = re.compile(r"<([^<>\s\x00-\x1f\x7f]+)>[ \t]*;[ \t]*(?i:rel)[ \t]*=[ \t]*\"(first|last)\"",
                     re.ASCII)


def invalid():
    sys.exit(1)


links = []
previous_link = False
for line in sys.stdin.read().split("\n"):
    if previous_link and line.startswith((" ", "\t")):
        invalid()
    name, separator, value = line.rstrip("\r").partition(":")
    previous_link = bool(separator and name.strip().lower() == "link")
    if previous_link:
        if name.lower() != "link" or links:
            invalid()
        links.append(value.strip(" \t"))
if not links:
    sys.exit(0)
parts = re.split(r",[ \t]*(?=<)", links[0])
seen = set()
for part in parts:
    match = SEGMENT.fullmatch(part.strip())
    if not match:
        invalid()
    target, relations = match.groups()
    if ";" in target or "#" in target or BAD_ESCAPE.search(target):
        invalid()
    url = urlsplit(target)
    if url.scheme not in ("", "http", "https") or (url.scheme and not url.hostname):
        invalid()
    controls = {}
    for key, value in parse_qsl(url.query, keep_blank_values=True, strict_parsing=True, errors="strict"):
        key = key.lower()
        if key in controls or key not in ("page", "per_page", "pagination"):
            invalid()
        controls[key] = value
    if (controls.get("page") != "1" or controls.get("per_page", sys.argv[1]) != sys.argv[1]
            or controls.get("pagination", "offset") != "offset"):
        invalid()
    for relation in relations.lower().split():
        if relation not in ("first", "last") or relation in seen:
            invalid()
        seen.add(relation)
sys.exit(0 if seen == {"first", "last"} else 1)
' "$1" 2>/dev/null
}

approvals_set_get() {
  local stage="$1" endpoint="$2" pat="$3" kind="$4"
  shift 4
  local _API_STATUS="" _API_RESPONSE="" _API_HEADERS=""

  if ! api_get "$endpoint" "$pat" >/dev/null 2>&1 || [[ "$_API_STATUS" != 200 ]]; then
    approvals_set_http_error "$stage"
    return 1
  fi
  if [[ -z "$_API_RESPONSE" ]]; then
    echo "[ERROR] approvals-set $stage: empty or failed response; no usable evidence." >&2
    return 1
  fi

  local parsed
  if ! parsed=$(approvals_set_parse "$kind" "$@" <<< "$_API_RESPONSE"); then
    echo "[ERROR] approvals-set $stage: malformed, scoped, or ambiguous approval evidence; check GitLab response schema and policy." >&2
    return 1
  fi

  if [[ "$kind" == rules ]]; then
    local items="${parsed%% *}"
    parsed="${parsed#* }"
    local total per_page page total_pages link_valid=1
    total=$(api_header x-total)
    per_page=$(api_header x-per-page)
    page=$(api_header x-page)
    total_pages=$(api_header x-total-pages)
    if ! approvals_set_single_page_link "${per_page:-100}" <<< "$_API_HEADERS"; then
      link_valid=0
    fi
    if [[ -n "$(api_header x-next-page)" || -n "$(api_header x-prev-page)" ||
          "$(api_header_count x-next-page)" -gt 1 || "$(api_header_count x-prev-page)" -gt 1 ||
          "$(api_header_count x-total)" -gt 1 || "$(api_header_count x-per-page)" -gt 1 ||
          "$(api_header_count x-total-pages)" -gt 1 || "$(api_header_count x-page)" -gt 1 ||
          ( "$(api_header_count x-page)" == 1 && "$page" != 1 ) ||
          ( "$(api_header_count x-total-pages)" == 1 && "$total_pages" != 1 && ( "$total_pages" != 0 || "$items" != 0 ) ) ||
          "$link_valid" != 1 ||
          ( "$(api_header_count x-total)" == 1 && "$total" != "$items" ) ||
          ( "$(api_header_count x-per-page)" == 1 && ! "$per_page" =~ '^(100|[1-9][0-9]?)$' ) ||
          ( -n "$per_page" && "$items" -gt "$per_page" ) ||
          ( -n "$per_page" && "$items" -eq "$per_page" && -z "$total" && "$total_pages" != 1 ) ||
          ( "$items" -ge 100 && -z "$total" ) ]]; then
      echo "[ERROR] approvals-set $stage: paginated or ambiguous approval rules; no complete evidence." >&2
      return 1
    fi
  fi
  print -r -- "$parsed"
}

cmd_approvals_set() {
  emulate -L zsh
  unsetopt xtrace
  local project_path="${1:-}" agent="${2:-}" required="${3:-}"
  local -a keys=() desired=()
  approvals_set_parse_args "$@" || return 1

  local pat base rules_endpoint rules_list settings_endpoint
  if ! pat=$(get_pat "$agent" 2>/dev/null) || [[ -z "$pat" ]]; then
    echo "[ERROR] approvals-set: no GitLab credential available; verify with setup." >&2
    return 1
  fi
  base="/projects/$(url_encode_path "$project_path")"
  rules_endpoint="$base/approval_rules"
  rules_list="$rules_endpoint?per_page=100&page=1"
  settings_endpoint="$base/merge_request_approval_setting"

  local gate settings="" rule_id count i change_key="" change_value=""
  local -a observed=()
  gate=$(approvals_set_get 'rules preflight' "$rules_list" "$pat" rules) || return 1
  rule_id="${gate%% *}"
  count="${gate#* }"
  settings=$(approvals_set_get 'settings preflight' "$settings_endpoint" "$pat" settings "${keys[@]}") || return 1
  observed=(${=settings})

  if (( required < count )); then
    echo "[ERROR] approvals-set refuses to reduce an existing approval count; no write attempted." >&2
    return 1
  fi
  local changes=0
  [[ "$required" == "$count" ]] || changes=1
  for (( i=1; i<=${#keys}; i++ )); do
    [[ "${observed[i]%%:*}" == "${desired[i]}" ]] && continue
    if [[ "${desired[i]}" != false || "${observed[i]#*:}" != false ]]; then
      echo "[ERROR] approvals-set refuses to weaken or change locked setting ${keys[i]}; no write attempted." >&2
      return 1
    fi
    change_key="${keys[i]}"
    change_value="${desired[i]}"
    changes=$(( changes + 1 ))
  done
  if (( changes > 1 )); then
    echo "[ERROR] approvals-set cannot apply multiple changes atomically; no write attempted. Request one change at a time under separate authorization." >&2
    return 1
  fi
  if (( changes == 0 )); then
    echo "[OK] Requested approval values already confirmed; no write needed."
    return 0
  fi

  local write_stage payload method endpoint expected_status
  if [[ -n "$change_key" ]]; then
    write_stage='settings write'
    method=api_put
    endpoint="$settings_endpoint"
    payload="{\"$change_key\":$change_value}"
    expected_status=200
  elif [[ "$rule_id" == 0 ]]; then
    write_stage='rule creation'
    method=api_post
    endpoint="$rules_endpoint"
    payload="{\"name\":\"OElite required approvals\",\"rule_type\":\"any_approver\",\"approvals_required\":$required}"
    expected_status=201
  else
    write_stage='rule update'
    method=api_put
    endpoint="$rules_endpoint/$rule_id"
    payload="{\"approvals_required\":$required}"
    expected_status=200
  fi
  local _API_STATUS="" _API_RESPONSE="" _API_HEADERS=""
  local unconfirmed='[ERROR] A single write was attempted; the requested values were not verified. Inspect authoritative GitLab state before retrying.'
  if ! "$method" "$endpoint" "$pat" "$payload" >/dev/null 2>&1 || [[ "$_API_STATUS" != "$expected_status" ]]; then
    approvals_set_http_error "$write_stage" || true
    echo "$unconfirmed" >&2
    return 1
  fi

  # A write response is never verification. Recheck even requested values
  # that were already correct at preflight, since they can drift meanwhile.
  if ! gate=$(approvals_set_get 'rules read-back' "$rules_list" "$pat" rules); then
    echo "$unconfirmed" >&2
    return 1
  fi
  if [[ "${gate#* }" != "$required" || ( "$rule_id" != 0 && "${gate%% *}" != "$rule_id" ) ]]; then
    echo "[ERROR] approvals-set rule read-back mismatch." >&2
    echo "$unconfirmed" >&2
    return 1
  fi
  if ! settings=$(approvals_set_get 'settings read-back' "$settings_endpoint" "$pat" settings "${keys[@]}"); then
    echo "$unconfirmed" >&2
    return 1
  fi
  observed=(${=settings})
  for (( i=1; i<=${#keys}; i++ )); do
    if [[ "${observed[i]%%:*}" != "${desired[i]}" ]]; then
      echo "[ERROR] approvals-set setting read-back mismatch: ${keys[i]}." >&2
      echo "$unconfirmed" >&2
      return 1
    fi
  done
  echo "[OK] Requested approval values confirmed by independent read-back."
}

# ── #190 AC3: sanctioned writer for the per-repo approvals floor ──
# Syntax:
#   project-approvals-set <project> [agent] --required <n> \
#     [--reset-on-push true|false] [--expect-current-required <n>] \
#     [--i-understand-ungoverned]
#
# Details:
#   - Emma-only: any caller other than emma is refused with zero requests.
#   - --required is mandatory; must be a canonical decimal 0..100.
#   - --reset-on-push preserves the reset state (default preserves current).
#   - --expect-current-required performs a read-then-write compare-and-set:
#     if the live value differs from the expected, refuse naming the observed
#     current value; no write attempted.
#   - --i-understand-ungoverned: allow --required 0 without the usual guard.
#   - After write, read back and verify; exit nonzero on mismatch.
#   - Never echoes tokens; PAT header-only; URL-encodes the project path.
#   - The settings write targets PUT /projects/:id/merge_request_approval_setting
#     (EE approval-setting surface; #229). That surface declares BOOLEAN
#     settings only and enforces at_least_one_of, so the body is exactly one
#     declared key: retain_approvals_on_push (the INVERSE of reset-on-push —
#     desired reset=true => retain=false). The count approvals_before_merge is
#     NOT declared there and is NEVER written by this command: when it differs
#     from --required the command names the count as unsettable on this surface
#     (settable only via approval rules, gated on #134047 / #134181) and exits
#     nonzero, while optionally applying the boolean half. The project-edit
#     endpoint silently ignores the deprecated approvals fields on this GitLab
#     version, and POST /projects/:id/approvals creates approval RULES on this
#     version and must not be used for settings (#190 incident note 133880).
cmd_project_approvals_set() {
  emulate -L zsh
  unsetopt xtrace
  local project_path="${1:-}"
  local agent="emma" required="" reset="" reset_given=0 expect="" ungoverned=0
  local seen_required=0 seen_reset=0 seen_expect=0
  # Parse entirely before the credential loader runs (zero requests for non-emma).
  project_approvals_set_parse_args "$@" || return 1
  # parse sets the locally-scoped vars: agent, required, reset, reset_given,
  # expect, ungoverned (caller-declared locals via zsh dynamic scoping).

  local pat
  if ! pat=$(get_pat "$agent" 2>/dev/null) || [[ -z "$pat" ]]; then
    echo "[ERROR] project-approvals-set: no GitLab credential available; verify with setup." >&2
    return 1
  fi

  local base="/projects/$(url_encode_path "$project_path")"
  local endpoint="$base/approvals"

  # Preflight read: authoritative current state.
  local _API_STATUS="" _API_RESPONSE="" _API_HEADERS=""
  if ! api_get "$endpoint" "$pat" >/dev/null 2>&1 || [[ "$_API_STATUS" != 200 ]]; then
    echo "[ERROR] project-approvals-set preflight: unable to read current approval settings for $project_path (HTTP ${_API_STATUS:-none}). No write attempted." >&2
    return 1
  fi
  # python3 parser with strict duplicate-key protection:
  # prints "<required> <reset_bool>" to stdout, or exits nonzero on malformed JSON.
  local current
  if ! current=$(project_approvals_set_parse_state <<< "$_API_RESPONSE"); then
    echo "[ERROR] project-approvals-set preflight: malformed or ambiguous approval evidence; no write attempted." >&2
    return 1
  fi
  local current_required="${current%% *}"
  local current_reset="${current#* }"

  # Compare-and-set guard
  if [[ -n "$expect" && "$current_required" != "$expect" ]]; then
    echo "[ERROR] project-approvals-set: compare-and-set mismatch: expected approvals_before_merge=$expect, observed=$current_required on $project_path. No write attempted." >&2
    return 1
  fi

  # Ungoverned floor guard — refuse --required 0 unless --i-understand-ungoverned
  if [[ "$required" == 0 && "$ungoverned" != 1 ]]; then
    echo "[ERROR] project-approvals-set refuses approvals_before_merge=0 (ungoverned) without --i-understand-ungoverned; the per-repo floor must not silently drop below the authoritative consent gate." >&2
    return 1
  fi

  # Warn when lowering the floor below the current value
  if (( required < current_required )); then
    echo "[WARN] project-approvals-set lowers approvals_before_merge from $current_required to $required on $project_path; this weakens the per-repo review floor (#190)." >&2
  fi

  # Determine desired reset-on-push value
  local desired_reset
  if [[ "$reset_given" == 1 ]]; then
    desired_reset="$reset"
  elif [[ "$current_reset" == true || "$current_reset" == false ]]; then
    desired_reset="$current_reset"
  else
    desired_reset=true
    echo "[WARN] project-approvals-set: current reset_approvals_on_push unreadable; defaulting to true (the ratified #190 floor)." >&2
  fi

  # Idempotent no-op: values already match
  if [[ "$current_required" == "$required" && "$current_reset" == "$desired_reset" ]]; then
    echo "[OK] project-approvals-set: requested values already confirmed on $project_path; no write needed."
    return 0
  fi

  # Write: PUT /projects/:id/merge_request_approval_setting (EE approval
  # setting surface; #229). Its declared parameter set is BOOLEAN-ONLY —
  # allow_author_approval, allow_committer_approval,
  # allow_overrides_to_approver_list_per_merge_request,
  # retain_approvals_on_push, selective_code_owner_removals,
  # require_password_to_approve, require_reauthentication_to_approve — with
  # declared_params(include_missing: false) + at_least_one_of
  # (ee/lib/api/merge_request_approval_settings.rb; review !267 note 134706).
  # It does NOT declare approvals_before_merge or reset_approvals_on_push:
  # sending either yields HTTP 400 (validation) or a 200 no-op (filtered), so
  # the count is never written here and reset-on-push is written as the
  # INVERSE of the declared retain_approvals_on_push (desired reset=true <=>
  # retain=false; the wrapper's existing mapping at approvals-set). The
  # project edit endpoint silently ignores the deprecated approvals fields
  # (#228), and POST /projects/:id/approvals creates approval RULES (incident
  # note 133880) — neither is a settings surface. Only HTTP 200 counts as
  # write-attempted; acceptance is never verification.
  local count_unsettable_message="[ERROR] project-approvals-set: approvals_before_merge=$required was NOT applied — PUT /projects/:id/merge_request_approval_setting declares boolean settings only and has no count parameter (review !267 note 134706). The approval count is settable only through the approval-rules surface (POST/PUT /projects/:id/approval_rules), which is gated on the completed human rules audit (#134047 / #134181). No success claim is made for the count."
  local reset_change=0 count_outstanding=0
  [[ "$current_reset" != "$desired_reset" ]] && reset_change=1
  [[ "$current_required" != "$required" ]] && count_outstanding=1

  local verified_required="$current_required" verified_reset="$current_reset"
  if (( reset_change == 0 )) && (( count_outstanding == 1 )); then
    # Nothing writable differs: refuse the count without a pointless write.
    echo "$count_unsettable_message" >&2
    return 1
  fi

  local write_endpoint="$base/merge_request_approval_setting"
  if (( reset_change == 1 )); then
    local retain_value
    if [[ "$desired_reset" == true ]]; then retain_value=false; else retain_value=true; fi
    local payload="{\"retain_approvals_on_push\":$retain_value}"
    if ! api_put "$write_endpoint" "$pat" "$payload" >/dev/null 2>&1 || [[ "$_API_STATUS" != 200 ]]; then
      echo "[ERROR] project-approvals-set write: HTTP ${_API_STATUS:-none}; the write was attempted but NOT verified. Inspect authoritative GitLab state before retrying." >&2
      return 1
    fi

    # Read-back: a write response is never verification; re-read and assert
    # match. GET /projects/:id/approvals reports reset_approvals_on_push, the
    # inverse of the retain_approvals_on_push we wrote, so the comparison is
    # deliberately reset-vs-reset (the resolver inverts for us, !267 note 134706).
    _API_STATUS=""; _API_RESPONSE=""; _API_HEADERS=""
    if ! api_get "$endpoint" "$pat" >/dev/null 2>&1 || [[ "$_API_STATUS" != 200 ]]; then
      echo "[ERROR] project-approvals-set read-back: HTTP ${_API_STATUS:-none}; the write was attempted but NOT verified." >&2
      return 1
    fi
    if ! current=$(project_approvals_set_parse_state <<< "$_API_RESPONSE"); then
      echo "[ERROR] project-approvals-set read-back: malformed or ambiguous approval evidence; the write was NOT verified." >&2
      return 1
    fi
    verified_required="${current%% *}"
    verified_reset="${current#* }"
    if [[ "$verified_reset" != "$desired_reset" ]]; then
      echo "[ERROR] project-approvals-set read-back mismatch: wrote retain_approvals_on_push=$retain_value (intended reset_approvals_on_push=$desired_reset), observed reset_approvals_on_push=$verified_reset. The write was NOT verified." >&2
      return 1
    fi
    print "[READBACK] reset_approvals_on_push=$verified_reset (verified; written as retain_approvals_on_push=$retain_value)"
  fi

  if [[ "$verified_required" != "$required" ]]; then
    echo "$count_unsettable_message" >&2
    echo "[INFO] observed approvals_before_merge=$verified_required (requested $required); reset half state: reset_approvals_on_push=$verified_reset." >&2
    return 1
  fi
  print "[READBACK] project=$project_path"
  print "[READBACK] approvals_before_merge=$verified_required (verified)"
  print "[READBACK] reset_approvals_on_push=$verified_reset (verified)"
  echo "[OK] project-approvals-set: requested values confirmed by independent read-back."
}

# Python parser for the project-approvals-set preflight/read-back state.
# Input: JSON object from GET /projects/:id/approvals response.
# Output: "<approvals_required_value> <reset_approvals_on_push_bool>" on stdout.
# Fails closed (exits nonzero) on malformed JSON, duplicate keys, missing fields,
# unexpected types, or any ambiguity between approvals_required / approvals_before_merge.
project_approvals_set_parse_state() {
  python3 -c '
import json, sys

def unique_object(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            raise ValueError()
        result[key] = value
    return result

raw = sys.stdin.read()
try:
    data = json.loads(raw, object_pairs_hook=unique_object)
except ValueError:
    sys.exit(1)

if not isinstance(data, dict):
    sys.exit(1)

req_keys = [k for k in ("approvals_required", "approvals_before_merge") if k in data]
if not req_keys:
    sys.exit(1)
vals = set()
for k in req_keys:
    v = data[k]
    if isinstance(v, bool) or not isinstance(v, int):
        sys.exit(1)
    vals.add(v)
if len(vals) != 1:
    sys.exit(1)
required = vals.pop()

reset = data.get("reset_approvals_on_push")
if not isinstance(reset, bool):
    sys.exit(1)

print(str(required) + " " + ("true" if reset else "false"))
'
}

# ── #190 incident follow-up: read-only approval-rules listing ──
# Syntax:
#   project-approval-rules <project> [agent]
#
# Lists the project's merge-request approval RULES (GET
# /projects/:id/approval_rules) with a value-free tabular output: rule id,
# name, approvals_required, and the count of eligible approvers derived from
# the documented `eligible_approvers` array (`eligible_approvers_ids` is a
# fallback only; absent means 0). Strictly read-only — it never creates,
# updates, or deletes rules; removal of any stray rule is a separate,
# separately-authorized action (incident #190 note 133880: a misdirected
# settings POST to the rules endpoint may have created a side artifact).
# Never echoes tokens or the raw response body.
cmd_project_approval_rules() {
  emulate -L zsh
  unsetopt xtrace
  local project_path="${1:-}"
  local agent="${2:-emma}"
  [[ -z "$project_path" ]] && { echo "[ERROR] project-approval-rules requires a namespaced project path." >&2; return 1; }
  validate_agent "$agent" || return 1

  local pat
  pat=$(get_pat "$agent")

  local encoded_path
  encoded_path=$(url_encode_path "$project_path")

  local _API_STATUS="" _API_RESPONSE="" _API_HEADERS=""
  if ! api_get "/projects/$encoded_path/approval_rules" "$pat" >/dev/null 2>&1 || [[ "$_API_STATUS" != 200 ]]; then
    echo "[ERROR] project-approval-rules: unable to read approval rules for $project_path (HTTP ${_API_STATUS:-none})." >&2
    return 1
  fi

  printf '%s\n' "$_API_RESPONSE" | python3 -c '
import json, sys


def unique_object(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            raise ValueError()
        result[key] = value
    return result


try:
    rules = json.loads(sys.stdin.read(), object_pairs_hook=unique_object)
except ValueError:
    sys.exit(1)

if not isinstance(rules, list):
    sys.exit(1)

# Validate EVERY rule before printing anything: a malformed row must fail
# closed with no partial table on stdout.
lines = []
lines.append("Project:                    {}".format(sys.argv[1]))
lines.append("Approval rules:             {}".format(len(rules)))
if not rules:
    lines.append("No approval rules defined (any eligible member may approve).")
else:
    lines.append("ID        NAME                                  REQUIRED  ELIGIBLE APPROVERS")
    for rule in rules:
        if not isinstance(rule, dict):
            sys.exit(1)
        rule_id = rule.get("id")
        name = rule.get("name")
        required = rule.get("approvals_required")
        # The documented GET /projects/:id/approval_rules shape carries
        # `eligible_approvers` (an array of user objects). Some responses
        # carry only `eligible_approvers_ids`; that ids field is accepted as
        # a FALLBACK only when the documented array is absent, and absence of
        # both means zero eligible approvers. Disagreeing duplicate evidence
        # is ambiguous and fails closed.
        eligible = rule.get("eligible_approvers")
        eligible_ids = rule.get("eligible_approvers_ids")
        if eligible is not None:
            if not isinstance(eligible, list) or any(
                    not isinstance(entry, dict) for entry in eligible):
                sys.exit(1)
            eligible_count = len(eligible)
            if eligible_ids is not None:
                if not isinstance(eligible_ids, list) or any(
                        isinstance(value, bool) or not isinstance(value, int)
                        for value in eligible_ids):
                    sys.exit(1)
                if len(eligible_ids) != eligible_count:
                    sys.exit(1)
        elif eligible_ids is not None:
            if not isinstance(eligible_ids, list) or any(
                    isinstance(value, bool) or not isinstance(value, int)
                    for value in eligible_ids):
                sys.exit(1)
            eligible_count = len(eligible_ids)
        else:
            eligible_count = 0
        if not isinstance(rule_id, int) or isinstance(rule_id, bool):
            sys.exit(1)
        if not isinstance(name, str) or not name:
            sys.exit(1)
        if not isinstance(required, int) or isinstance(required, bool):
            sys.exit(1)
        if rule_id < 0 or required < 0 or len(name) > 255:
            sys.exit(1)
        lines.append("{:<9} {:<37} {:<9} {}".format(
            rule_id, name[:35], required, eligible_count))

for line in lines:
    print(line)
' "$project_path"
}

cmd_checkpoint() {
  local project_path="${1:-}"
  local iid="${2:-}"
  local agent="${3:-}"
  shift 3 || true

  [[ -z "$project_path" || -z "$iid" || -z "$agent" ]] && {
    echo "[ERROR] checkpoint requires <project-path> <iid> <agent> [options]" >&2
    return 1
  }
  validate_agent "$agent" || return 1

  local stage="${1:-}"
  [[ -z "$stage" || "$stage" == --* ]] && {
    echo "[ERROR] checkpoint requires a non-empty <stage>" >&2
    return 1
  }
  shift

  local original_request="" acceptance_criteria="" completed_work="" remaining_work=""
  local attempts="" blockers_json='[]' next_action="" dispatch_status=""
  local task_type="" session_type="" child_session_ref="" task_key="" role="" task_status=""
  local blocker
  local -a blockers
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --task)              original_request="${2:-}"; shift 2 ;;
      --ac)                acceptance_criteria="${2:-}"; shift 2 ;;
      --completed)         completed_work="${2:-}"; shift 2 ;;
      --remaining)         remaining_work="${2:-}"; shift 2 ;;
      --attempt)           attempts="${2:-}"; shift 2 ;;
      --blocker)           blockers+=("${2:-}"); shift 2 ;;
      --next)              next_action="${2:-}"; shift 2 ;;
      --dispatch)          dispatch_status="${2:-}"; shift 2 ;;
      --task-type)         task_type="${2:-}"; shift 2 ;;
      --session-type)      session_type="${2:-}"; shift 2 ;;
      --child-session)     child_session_ref="${2:-}"; shift 2 ;;
      --task-key)          task_key="${2:-}"; shift 2 ;;
      --role)              role="${2:-}"; shift 2 ;;
      --task-status)       task_status="${2:-}"; shift 2 ;;
      *) echo "[ERROR] Unknown checkpoint option: $1" >&2; return 1 ;;
    esac
  done
  if [[ -z "$task_status" ]]; then
    case "$dispatch_status" in
      pending) task_status="planned" ;;
      dispatched) task_status="dispatched" ;;
      blocked) task_status="blocked" ;;
      complete) task_status="succeeded" ;;
    esac
  fi

  local root branch wt_path scope_file scope_issue scope_task_type
  root=$(repo_root)
  wt_path=$(git rev-parse --show-toplevel)
  branch=$(git -C "$wt_path" branch --show-current)
  scope_file="$wt_path/.oe-scope"
  if [[ ! -f "$scope_file" ]]; then
    echo "[ERROR] checkpoint requires an active worktree with .oe-scope: $scope_file" >&2
    return 1
  fi
  scope_issue=$(sed -n 's/^ISSUE=//p' "$scope_file")
  scope_task_type=$(sed -n 's/^TASK_TYPE=//p' "$scope_file")
  [[ -z "$task_type" ]] && task_type="$scope_task_type"
  [[ -z "$role" ]] && role="$agent"
  [[ -z "$task_key" ]] && task_key=$(python3 -c 'import hashlib,sys; print(hashlib.sha256("\\x1f".join(sys.argv[1:]).encode()).hexdigest()[:24])' "$iid" "$role" "$task_type" "$stage")
  if [[ "$scope_issue" != "$iid" ]]; then
    echo "[ERROR] checkpoint issue conflict: .oe-scope ISSUE=$scope_issue, requested IID=$iid" >&2
    return 1
  fi

  local missing=""
  [[ -z "$original_request" ]] && missing+=" original_request"
  [[ -z "$acceptance_criteria" ]] && missing+=" acceptance_criteria"
  [[ -z "$completed_work" ]] && missing+=" completed_work"
  [[ -z "$remaining_work" ]] && missing+=" remaining_work"
  [[ -z "$attempts" ]] && missing+=" attempts"
  [[ -z "$next_action" ]] && missing+=" next_action"
  [[ -z "$dispatch_status" ]] && missing+=" dispatch_status"
  [[ -z "$task_type" ]] && missing+=" task_type"
  [[ -z "$session_type" ]] && missing+=" session_type"
  if [[ -n "$missing" ]]; then
    echo "[ERROR] checkpoint missing required fields:$missing" >&2
    return 1
  fi

  case "$dispatch_status" in pending|dispatched|blocked|complete) ;;
    *) echo "[ERROR] invalid dispatch_status '$dispatch_status' (use pending, dispatched, blocked, or complete)" >&2; return 1 ;;
  esac
  case "$session_type" in primary|subagent|continued) ;;
    *) echo "[ERROR] invalid session_type '$session_type' (use primary, subagent, or continued)" >&2; return 1 ;;
  esac
  [[ -z "$task_status" ]] && task_status="$dispatch_status"
  case "$task_status" in planned|worktree_ready|dispatched|running|succeeded|failed|blocked|awaiting_continuation|escalated) ;;
    *) echo "[ERROR] invalid task_status '$task_status'" >&2; return 1 ;;
  esac
  [[ "$attempts" == <-> ]] || { echo "[ERROR] attempts must be a non-negative integer" >&2; return 1; }
  (( attempts <= 2 )) || { echo "[ERROR] attempts must not exceed 2" >&2; return 1; }
  [[ ${#blockers} -gt 0 ]] && blockers_json=$(printf '%s\n' "${blockers[@]}" | python3 -c 'import json,sys; print(json.dumps([x.rstrip("\\n") for x in sys.stdin]))')

  local encoded_path pat issue_json notes_json title assignee_username owner_email page page_notes
  encoded_path=$(url_encode_path "$project_path")
  pat=$(get_pat "$agent")
  api_get "/projects/$encoded_path/issues/$iid" "$pat"
  if [[ "$_API_STATUS" != "200" ]]; then
    echo "[ERROR] Failed to fetch issue #$iid for checkpoint (HTTP $_API_STATUS)" >&2
    api_error_hint "$_API_STATUS" "$project_path"
    return 1
  fi
  issue_json="$_API_RESPONSE"
  title=$(printf '%s' "$issue_json" | json_get title "")
  assignee_username=$(printf '%s' "$issue_json" | python3 -c 'import json,sys; d=json.load(sys.stdin); print((d.get("assignee") or {}).get("username", ""))')
  owner_email=$(get_agent_email "$agent")
  if [[ -z "$title" || "$assignee_username" != "${AGENT_USERNAMES[$agent]}" ]]; then
    echo "[ERROR] checkpoint conflict with authoritative issue: title/owner mismatch (issue assignee=$assignee_username, expected=${AGENT_USERNAMES[$agent]})" >&2
    return 1
  fi

  local now key payload marker existing_json existing_key existing_payload
  now=$(date -u +"%Y-%m-%dT%H:%M:%SZ")
  key=$(python3 -c 'import hashlib,sys; print(hashlib.sha256("\\x1f".join(sys.argv[1:]).encode()).hexdigest()[:24])' "$iid" "$task_type" "$stage" "$attempts")
  payload=$(python3 - "$iid" "$title" "$owner_email" "$task_type" "$session_type" "$branch" "$wt_path" "$stage" "$original_request" "$acceptance_criteria" "$completed_work" "$remaining_work" "$attempts" "$blockers_json" "$next_action" "$dispatch_status" "$child_session_ref" "$now" "$key" "$task_key" "$role" "$task_status" <<'PY'
import json, sys
(iid,title,owner,task_type,session_type,branch,worktree,stage,request,ac,completed,remaining,attempts,blockers,next_action,dispatch,child,now,key,task_key,role,task_status) = sys.argv[1:]
record = {
  "checkpoint_version": "1.0.0", "issue_iid": int(iid), "title": title,
  "owner": owner, "task_type": task_type, "session_type": session_type,
  "task_key": task_key, "role": role, "task_status": task_status,
  "branch": branch, "worktree_path": worktree, "stage": stage,
  "original_request": request, "acceptance_criteria": ac,
  "completed_work": completed, "remaining_work": remaining,
  "attempts": int(attempts), "blockers": json.loads(blockers),
  "next_action": next_action, "dispatch_status": dispatch,
  "child_session_ref": child, "created_at": now, "updated_at": now,
  "idempotency_key": key
}
print(json.dumps(record, sort_keys=True, separators=(",", ":")))
PY
)
  marker="<!-- oelite-checkpoint:v1 key=$key -->"

  # The idempotency key makes retries best-effort: notes creation has no atomic
  # compare-and-set, so concurrent writers can both append. Re-read all pages
  # after a successful POST and fail closed if an observed same-key payload differs.
  page=1
  local found_existing="no" existing_conflict="no"
  while :; do
    page_notes=""
    api_get "/projects/$encoded_path/issues/$iid/notes?per_page=100&sort=asc&order_by=created_at&page=$page" "$pat"
    if [[ "$_API_STATUS" != "200" ]]; then
      echo "[ERROR] Failed to read checkpoint notes for issue #$iid page $page (HTTP $_API_STATUS)" >&2
      return 1
    fi
    page_notes=$(printf '%s' "$_API_RESPONSE" | python3 -c '
import json, re, sys
key = sys.argv[1]
try: notes = json.load(sys.stdin)
except Exception: notes = []
page_notes = notes if isinstance(notes, list) else []
found = None
for note in page_notes:
    body = note.get("body", "")
    match = re.search(r"<!-- oelite-checkpoint:v1 key=([^ ]+) -->\s*```json\s*(\{.*?\})\s*```", body, re.S)
    if match and match.group(1) == key:
        found = match.group(2); break
print(json.dumps({"found": found, "count": len(page_notes)}))
' "$key")
    local lookup_found lookup_count
    lookup_found=$(printf '%s' "$page_notes" | python3 -c 'import json,sys; value=json.loads(sys.stdin.read())["found"]; print(value if value is not None else "")')
    lookup_count=$(printf '%s' "$page_notes" | python3 -c 'import json,sys; print(json.loads(sys.stdin.read())["count"])')
    if [[ -n "$lookup_found" ]]; then
      if [[ -n "$existing_json" && "$existing_json" != "$lookup_found" ]]; then
        existing_conflict="yes"
      fi
      found_existing="yes"
      existing_json="$lookup_found"
      # Do not break here: scan every page so a conflicting same-key note on
      # any later page is also observed before we fail closed.
    fi
    if [[ "$lookup_count" -lt 100 ]]; then
      break
    fi
    page=$((page + 1))
  done

  if [[ "$existing_conflict" == "yes" ]]; then
    echo "[ERROR] conflicting checkpoint for idempotency_key=$key; reconcile GitLab issue notes before changing scope" >&2
    return 1
  fi
  if [[ "$found_existing" == "yes" ]]; then
    local equivalent
    equivalent=$(python3 - "$existing_json" "$payload" <<'PY'
import json, sys
try:
    left = json.loads(sys.argv[1])
    right = json.loads(sys.argv[2])
    for record in (left, right):
        record.pop("created_at", None)
        record.pop("updated_at", None)
    print("yes" if left == right else "no")
except (ValueError, TypeError, IndexError):
    print("no")
PY
)
    if [[ "$equivalent" == "yes" ]]; then
      echo "[OK] Checkpoint already recorded (idempotency_key=$key)"
      return 0
    fi
    echo "[ERROR] conflicting checkpoint for idempotency_key=$key; reconcile GitLab issue notes before changing scope" >&2
    return 1
  fi

  local message
  message=$(printf '%s\n```json\n%s\n```' "$marker" "$payload")
  local data
  data=$(python3 -c 'import json,sys; print(json.dumps({"body": sys.argv[1]}))' "$message")
  api_post "/projects/$encoded_path/issues/$iid/notes" "$pat" "$data"
  if [[ "$_API_STATUS" == "201" ]]; then
    # Re-read after writing so a racing invocation cannot silently leave a
    # conflicting same-key checkpoint. Identical duplicate notes are tolerated
    # as equivalent; differing payloads fail closed for explicit reconciliation.
    page=1
    local reconcile_result="none"
    while :; do
      api_get "/projects/$encoded_path/issues/$iid/notes?per_page=100&sort=asc&order_by=created_at&page=$page" "$pat"
      if [[ "$_API_STATUS" != "200" ]]; then
        echo "[ERROR] Failed to reconcile checkpoint notes for issue #$iid page $page (HTTP $_API_STATUS)" >&2
        return 1
      fi
      reconcile_result=$(printf '%s' "$_API_RESPONSE" | python3 -c '
import json, re, sys
key, expected = sys.argv[1:]
try: notes = json.load(sys.stdin)
except Exception: notes = []
notes = notes if isinstance(notes, list) else []
def normalized(raw):
    try:
        record = json.loads(raw)
        record.pop("created_at", None); record.pop("updated_at", None)
        return json.dumps(record, sort_keys=True)
    except Exception:
        return None
expected_value = normalized(expected)
found = False
conflict = False
for note in notes:
    match = re.search(r"<!-- oelite-checkpoint:v1 key=([^ ]+) -->\s*```json\s*(\{.*?\})\s*```", note.get("body", ""), re.S)
    if match and match.group(1) == key:
        found = True
        if normalized(match.group(2)) != expected_value: conflict = True
print(json.dumps({"found": found, "conflict": conflict, "count": len(notes)}))
' "$key" "$payload")
      local reconcile_found reconcile_conflict reconcile_count
      reconcile_found=$(printf '%s' "$reconcile_result" | python3 -c 'import json,sys; print(json.loads(sys.stdin.read())["found"])')
      reconcile_conflict=$(printf '%s' "$reconcile_result" | python3 -c 'import json,sys; print(json.loads(sys.stdin.read())["conflict"])')
      reconcile_count=$(printf '%s' "$reconcile_result" | python3 -c 'import json,sys; print(json.loads(sys.stdin.read())["count"])')
      if [[ "$reconcile_conflict" == "True" ]]; then
        echo "[ERROR] conflicting checkpoint for idempotency_key=$key after concurrent write; reconcile GitLab issue notes before changing scope" >&2
        return 1
      fi
      [[ "$reconcile_found" == "True" ]] && reconcile_result="found"
      [[ "$reconcile_count" -lt 100 ]] && break
      page=$((page + 1))
    done
    echo "[OK] Checkpoint recorded on issue #$iid (idempotency_key=$key)"
  else
    echo "[ERROR] Failed to record checkpoint (HTTP $_API_STATUS)" >&2
    api_error_hint "$_API_STATUS" "$project_path"
    return 1
  fi
}

cmd_oe_scope() {
  local wt_id="$1"
  shift

  local parsed
  parsed=$(parse_worktree_id "$wt_id")
  local agent="${parsed% *}"
  local issue_from_id="${parsed#* }"

  validate_agent "$agent" || return 1

  local wt_path
  wt_path=$(worktree_path "$agent" "$issue_from_id")
  local scope_file="$wt_path/.oe-scope"

  if [[ ! -f "$scope_file" ]]; then
    echo "[ERROR] .oe-scope not found at $scope_file" >&2
    echo "        Worktree may not exist or was created before this feature." >&2
    echo "        Run worktree-remove then worktree-create to regenerate." >&2
    return 1
  fi

  local task_type="" issue="" desc=""
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --task-type) task_type="$2"; shift 2 ;;
      --issue)     issue="$2"; shift 2 ;;
      --desc)      desc="$2"; shift 2 ;;
      *)           echo "[ERROR] Unknown option: $1" >&2; return 1 ;;
    esac
  done

  if [[ -n "$task_type" || -n "$issue" || -n "$desc" ]]; then
    # FIX #48: quote-safe KEY=VALUE line updates.
    # FIX #255: portable + fail-closed. The previous BSD-only
    # `sed -i ''` calls errored on GNU sed while the caller still
    # printed [OK], leaving a stale compaction anchor behind.
    # scope_kv_set rewrites KEY=VALUE in pure shell (no sed) and fails
    # non-zero with a message naming the file and the reason.
    local update_failed=0
    if [[ -n "$task_type" ]]; then
      scope_kv_set "$scope_file" TASK_TYPE "$task_type" || update_failed=1
    fi
    if [[ -n "$issue" ]]; then
      scope_kv_set "$scope_file" ISSUE "$issue" || update_failed=1
    fi
    if [[ -n "$desc" ]]; then
      scope_kv_set "$scope_file" TASK_DESCRIPTION "$desc" || update_failed=1
    fi
    if [[ "$update_failed" -ne 0 ]]; then
      echo "[ERROR] scope update failed for $wt_id; .oe-scope may be stale: $scope_file" >&2
      return 1
    fi
    echo "[OK] Scope updated for $wt_id:"
  else
    echo "=== Scope for $wt_id ==="
  fi

  cat "$scope_file"
}

cmd_help() {
  cat <<'EOF'
oelite-gitlab.sh — GitLab-integrated parallel agentic development tool

USAGE:
  oelite-gitlab.sh <command> [arguments]

COMMANDS:

  setup
    Verify all 12 agent PATs against GitLab.
    Prints a table: agent | username | id | email | status

  issues <project-path> [--label <label>] [--assignee <agent>]
    List open issues for a project.
    Example: oelite-gitlab.sh issues uranus/origin-auth --label backend

  issue-show <project-path> <iid>
    Show issue details with description.
    Example: oelite-gitlab.sh issue-show uranus/origin-auth 42

  issue-create <project-path> <agent> <title> [description]
    Create a new issue as the specified agent.
    Example: oelite-gitlab.sh issue-create oelite/uranus/origin-auth emma "feat: add tenant export" "Closes #7"

  issue-assign <project-path> <iid> <agent>
    Assign an issue to an agent.
    Example: oelite-gitlab.sh issue-assign uranus/origin-auth 42 daniel

  issue-comment <project-path> <iid> <agent> <message>
    Post a comment on an issue as the specified agent.
    Example: oelite-gitlab.sh issue-comment uranus/origin-auth 42 grace "LGTM"

  issue-status <project-path> <iid> <agent> <status>
    Update issue status (opened or closed) as the specified agent.
    Example: oelite-gitlab.sh issue-status uranus/origin-auth 42 emma closed

  issue-update <project-path> <iid> <agent> [description] [--title <title>]
    Amend an issue description and/or title as the specified agent via the
    sanctioned single-issue PUT endpoint. Fields that are omitted (or given
    as an empty --title) are PRESERVED, never cleared; the command names
    which fields it replaced and which it kept, and verifies the persisted
    state by an independent read-back. Fails closed on HTTP errors.
    Example: oelite-gitlab.sh issue-update oelite/jupiter/apex 919 isabella "## Goal ..."
    Example: oelite-gitlab.sh issue-update oelite/jupiter/apex 919 isabella --title "fix: corrected closure criterion"

  worktree-create <agent> <branch> [--base <branch>] [--issue <iid>] [--no-issue] [--owner <team-member>] [--force]
    Create a git worktree for an agent with per-worktree identity.
    Default base branch is 'develop'. For backward compatibility, you may also
    pass base as a 3rd positional argument (e.g. <agent> <branch> <base> --issue N).
    --base <branch>: Branch to base the new worktree on (default: develop).
                     Use this for feature/release/maintenance branch cutoffs.
    --issue <iid>: GitLab issue number. Creates .worktrees/<agent>-<issue>.
                   Required by default (Issue-First workflow). Enables parallel
                   same-agent worktrees for different issues.
    --no-issue: Bypass the --issue requirement. Falls back to legacy
                .worktrees/<agent>/ naming. Use only for work that genuinely
                does not require an issue ticket.
    --owner: Team member who owns commit attribution (owner DNA).
             When omitted, the agent IS the owner.
    --force: Skip the pre-flight check that warns about stale worktrees
             for the same agent (per §1.8). Use only for spike work.
    Example: oelite-gitlab.sh worktree-create daniel feature/US-042-auth --issue 42
    Example: oelite-gitlab.sh worktree-create daniel feature/x --base develop --issue 42
    Example: oelite-gitlab.sh worktree-create sophia feature/auth --issue 15 --owner daniel
    Example: oelite-gitlab.sh worktree-create marcus feature/spike --no-issue

 worktree-sync
  Safe sync: refreshes origin/develop without checking out or switching branches.
  If develop is checked out anywhere, it remains pinned and the command exits 0.
  Otherwise local develop is updated with a fast-forward-only compare-and-swap.
  Divergent local develop is preserved. Run this BEFORE worktree-create.
  Example: oelite-gitlab.sh worktree-sync

 worktree-list
    List all active agent worktrees with branch, last commit, and sync status.

   worktree-remove <worktree-id>
     Remove one clean worktree without deleting its branch. No force option.

   worktree-cleanup <worktree-id>
   worktree-cleanup --all
     Remove clean checkouts whose source-MR lookup reports merged, closed,
     or not_found; prune orphan registrations. Always retain branches.
     An agent-only argument that matches more than one worktree is refused
     (one exact worktree ID per invocation); --all is the only bulk mode.

   worktree-cleanup <worktree-id> --delete-branch --mr <iid> --expect-sha <reviewed-sha>
     From another checkout, remove one clean worktree and its local branch.
     Requires a fresh same-project MR read confirming the exact branch and
     reviewed SHA are merged, the local tip still matching, and complete
     pagination with no open source/target dependency in the project inventory
     visible to the wrapper's PAT. This is not an atomic GitLab dependency
     check. No remote deletion or forced worktree removal is supported.
     A DETACHED-HEAD review checkout has no local branch to delete: the command
     refuses with an explicit [SKIP] line and names `worktree-remove
     <worktree-id>` as the checkout-only remedy (#287).

   worktree-check-stale [--agent <agent>] [--cleanup]
     Dry-run report of stale orphan registrations (missing directories
     or unreachable gitdirs). With --cleanup, prune metadata and keep
     local branches.
     Example: oelite-gitlab.sh worktree-check-stale
     Example: oelite-gitlab.sh worktree-check-stale --cleanup

   worktree-owner <worktree-id> [new-owner]
     View or update worktree owner DNA (commit attribution).
     <worktree-id> is either <agent> or <agent>-<issue>.
     Without new-owner: displays current owner identity.
     With new-owner: updates git config and owner metadata to the new owner.
     Example: oelite-gitlab.sh worktree-owner daniel-42
     Example: oelite-gitlab.sh worktree-owner daniel-42 emma

   oe-scope <worktree-id> [--task-type <type>] [--issue <iid>] [--desc <text>]
     Read or update the per-worktree .oe-scope file (compaction-resilient context anchor).
     <worktree-id> is either <agent> or <agent>-<issue>.
     Without options: prints the current scope file contents.
     With options: updates the specified fields in-place.
     Example: oelite-gitlab.sh oe-scope daniel-42
     Example: oelite-gitlab.sh oe-scope daniel-42 --task-type backend-impl --desc "Implement JWT refresh"

   push-check [worktree-path]
     Fail-closed pre-push verification (#1809). Blocks the push unless the
     worktree's checked-out branch tracks origin/<same-branch> and the remote
     ref exists. Refuses develop/main/master upstreams and detached HEADs.
     Example: oelite-gitlab.sh push-check .worktrees/daniel-42

   mr-create <project-path> <agent> <source> <target> <title> [description]
     Create a merge request using the agent's PAT.
     Push your feature branch first, then run this to create MR.
     Example: oelite-gitlab.sh mr-create uranus/origin-auth daniel feature/auth develop "feat: JWT refresh" "Closes #42"

  mr-list <project-path>
    List open merge requests for a project.
    Example: oelite-gitlab.sh mr-list uranus/origin-auth

  mr-comment <project-path> <mr-iid> <agent> <message>
    Post a comment on a merge request as the specified agent.
    Example: oelite-gitlab.sh mr-comment uranus/origin-auth 15 grace "Use auto-discovery"

  mr-upload <project-path> <agent> <file>...
    Upload evidence artifacts to the named project's uploads API and print the
    returned markdown links for embedding in an MR/issue note. The credential
    is sent only as a request header and is never echoed; response bodies are
    never dumped. The project path must be namespaced (oelite/<family>/<repo>)
    and the endpoint is locked to that project's uploads API. Non-2xx HTTP and
    transport failures fail closed, and the returned markdown is sanitized to a
    single link/image with an http(s) or site-relative URL. Per-file cap:
    $OELITE_MR_UPLOAD_MAX_MB (default 50 MB).
    Example: oelite-gitlab.sh mr-upload uranus/orion ethan /tmp/evidence.png

  mr-note-edit <project-path> <mr-iid> <agent> <note-id> <message>
    Author-only replacement of a merge-request note body (extended operation).
    GitLab enforces that only the note's author may edit it; agent PATs bind
    to the acting identity so any cross-author edit is refused fail-closed.
    Restricted to governance corrections of the poster's own verdict statement.
    Example: oelite-gitlab.sh mr-note-edit uranus/origin-auth 15 emma 999 "Engineering assessment only — no formal verdict recorded."

  mr-approve <project-path> <mr-iid> <agent> [--expect-sha <full 40-hex SHA>]
    Approve a merge request as the specified agent.
    Fail-closed diagnostics (#162): a missing PAT, endpoint 401/403/404, or
    transport failure is classified without printing secrets; a 2xx response
    is only reported as recorded after a read-only approvals readback
    confirms the reviewer. A fresh-approve HTTP 401 whose credential still
    passes a read-only GET /user probe is classified as the #162 anomaly
    class (endpoint_http_401_approve_anomaly) rather than a dead token; a
    probe that fails before an HTTP response is classified as
    token_probe_unverified (fail closed, no approval claimed).
    Guarded approval (#177): with --expect-sha (alias --sha) the full
    reviewed SHA is sent as GitLab's native `sha` approval precondition, so
    GitLab records the approval only while the MR head equals that SHA and
    answers 409 otherwise (approval_sha_conflict: fail closed, no retry or
    unguarded fallback). A guarded call first binds the acting credential to
    the declared reviewer via a read-only GET /user probe and refuses an
    unverifiable probe (identity_probe_*) or a different authenticated user
    (identity_mismatch) before any approval request. Invocations without
    --expect-sha keep the exact unguarded legacy behavior.
    Review evidence (#289): an approval requires proof that the approver
    reviewed this change. The MR author is always refused
    (author_identity_refused). Additionally, before any approve request:
    (1) every approver except the merge authority (emma) must have authored at
    least one non-system MR note whose text cites the current head SHA —
    otherwise the approval refuses naming approval_requires_head_note; the
    §1.9 verdict contract already puts the reviewed SHA on every verdict line,
    so a reviewer who reviewed and posted needs nothing new; and (2) an
    approver whose role email (<identity>@phanes.ltd) matches any branch
    commit's author_email or committer_email is refused naming
    approver_is_branch_committer, even when the author NAME field differs.
    Unavailable or truncated notes/commits evidence refuses fail closed
    (head_note_evidence_unavailable / branch_committer_evidence_unavailable).
    Example: oelite-gitlab.sh mr-approve uranus/origin-auth 15 grace
    Example: oelite-gitlab.sh mr-approve uranus/origin-auth 15 grace --expect-sha <reviewed-sha>

  mr-unapprove <project-path> <mr-iid> <agent>
    Revoke the specified agent's own approval on a merge request.
    Use to remove a stray/approved-by-mistake approval (only the approving
    identity can revoke its own approval).
    Example: oelite-gitlab.sh mr-unapprove uranus/origin-auth 15 grace

  mr-merge <project-path> <mr-iid> [agent] --expect-sha <full 40-hex SHA> [--i-understand-failed-pipeline] [--verdict-gate] [--keep-source-branch] [--preserve-worktree] [--reviewer-exception <reviewer> <hours> <compensating-control>] [--automation-id <id>]
    Merge immediately as the specified agent (default emma). Emma-only (#138):
    any non-emma agent identity is rejected client-side before any request —
    GitLab cannot distinguish maintainer PATs at the merge endpoint (the
    !1297 incident); there is no bypass flag.
    Before any MR request, GET /user under the selected PAT must resolve to
    the declared agent's mapped GitLab username; mismatches or unverifiable
    identities fail closed before the merge preflight or PUT.
    The reviewed full SHA is required; --sha is an equivalent spelling.
    Before the merge PUT the wrapper verifies live, and refuses otherwise:
    a head pipeline that is successful on that exact SHA (stale or other-SHA
    CI evidence refuses), and at least one recorded approval from a user
    other than the MR author whose approved_at is not older than the head
    pipeline's creation. Zero recorded approvals, author-only approvals, and
    missing or unreadable evidence refuse; approvals_required=0 and the
    approved flag are never treated as approval (#165). Reviewer coverage
    (#190) is then enforced: at least TWO DISTINCT non-author approvals bound
    to the exact reviewed head are required, and when the MR diff touches a
    security-relevant path (default globs *secret*, *auth*, *credential*,
    *scanner*, infrastructure/oelite-stack/scripts/*; override with
    OELITE_SECURITY_PATH_PATTERNS) the security reviewer (maya by default;
    override with OELITE_SECURITY_REVIEWERS) must be among the exact-head
    approvals. A refusal names approvals_coverage or approvals_security_reviewer
    and never relies on approvals_required. A definitively
    FAILED head pipeline merges only with the explicit
    --i-understand-failed-pipeline override (#138); that override is
    status-axis-only — the failed pipeline must still be bound to the exact
    reviewed SHA (stale or other-SHA failed evidence refuses even with the
    flag) — and running, pending,
    canceled, or unknown pipeline states refuse even with the flag. Only the
    source SHA on the PUT is server-atomic: approval or CI changes after the
    final readback are outside this guard's window; closing that residual
    race needs a project-level approval gate, which this wrapper does not
    change.
    GitLab checks the SHA on the preservation-only merge PUT. A mismatch
    rejects the merge; there is no retry, unguarded fallback, auto-merge,
    source deletion, or local cleanup. Source branch and local worktrees are
    preserved on every outcome. --keep-source-branch and --preserve-worktree
    remain accepted compatibility flags. --delete-source-branch is rejected
    before any merge request; startup may validate PATs via /user on a cold
    or incomplete cache. See worktree-cleanup for separately verified local
    cleanup.
    Verdict gate (#173, MANDATORY): consent evaluation ALWAYS runs immediately
    before the merge PUT. The wrapper fetches the MR's non-system notes and
    classifies the LATEST verdict statement per reviewing agent (grace,
    maya, olivia, marcus, emma) from a strict vocabulary: HOLD, BLOCKED,
    CHANGES REQUESTED, CONDITIONAL withhold consent; PASS, APPROVED or
    APPROVE, CLEARED, RELEASED clear it. Every recognised form (heading or
    bare token line, "Verdict: <statement>", a bare "Verdict" label with the
    statement on the next line) routes through one strict classifier: a
    clearing token clears ONLY as a bare, unquoted, unconditional statement
    (any qualifier such as "PASS pending checks", colon text, quoted or
    embedded form, or an unfamiliar explicit verdict label withholds or
    refuses as verdict_ambiguous — fail closed). A CONDITIONAL verdict is
    cleared only by an authorization that names the verdict note, reviewer,
    token, reviewed SHA and EVERY stated condition with per-condition
    discharge evidence ("AUTHORIZATION: clears <reviewer> CONDITIONAL note
    <id> at <40-hex> ; discharge <condition> => <evidence>"); otherwise
    verdict_conditional_undischarged refuses. Verdict scope binds ONLY via
    the closing clause on the verdict line itself ("... at <40-hex SHA>" or
    "... at exact head <40-hex SHA>"); SHAs anywhere else in the note are
    incidental and never set scope; a verdict with no scope clause binds
    every head until superseded or cleared (original #173 contract); a
    short/abbreviated or conflicting scope clause refuses as
    verdict_scope_ambiguous. Latest note per reviewer wins (created_at
    order); a note carrying more than one distinct verdict token is
    ambiguous and fails closed (post ONE verdict per note). Authorization
    records bind the SPECIFIC verdict note id, are negation-free, and are
    accepted only from the withholding reviewer (self-lift) or emma.
    Fenced code blocks and inline code spans are documentation, never
    verdict or authorization evidence. An explicit "Superseded:" line or
    "[superseded]" marker makes that verdict non-binding; "Durable: yes" /
    "[durable]" makes it non-withdrawable by a superseded marker. Missing,
    malformed, ambiguous, unknown-reviewer, or truncated (beyond the
    1000-note / 10-page cap) note histories fail closed, naming the
    blocking note ID. Verdict ABSENCE also fails closed (#209): when the
    exact reviewed head carries no recognised clearing verdict from the
    roster (empty notes, author-only status history, only withdrawn or
    other-SHA verdicts), the merge refuses as verdict_absent naming the
    head — approvals_required=0 and a green pipeline never substitute for
    reviewer consent. `--verdict-gate` is accepted as a compatibility no-op;
    omitting it never skips evaluation. The mandatory check adds one notes GET
    per merge plus refusals on unknown evidence until reviewers follow the
    anchored contract above (normative amendment tracked in #174). The notes
    read and merge PUT are not atomic with respect to a verdict recorded in
    the same-SHA window; exact-head SHA binding remains on the PUT and manual
    consent verification remains in force during rollout.
    Merge attribution (#278): after a confirmed merge the wrapper records WHO
    performed it. Default attribution is the invoking session id (the
    identity-audit session chain: OPENCODE_SESSION_ID / CLAUDE_* /
    OELITE_SESSION_ID), recorded as `interactive-session`; an automation
    self-declares with `--automation-id <id>` (a single 1..128-char token),
    recorded as `automation` and taking precedence over the ambient session.
    The `[MERGE-RECORD] merged-by <kind> <id>` line is echoed in the merge
    output block and appended to the MR as a fenced note, so attribution
    requires no investigation; `mr-status` surfaces the same line from the
    merge record. With no session id and no flag the merge proceeds and the
    output records the attribution as not recorded (existing callers never
    break). A failed attribution note write cannot unmerge and is reported
    with the manual-record duty.
    Reviewer exception (#190 AC4, Emma #190 note 132808):
    --reviewer-exception <reviewer> <hours> <compensating-control> is the ONE
    sanctioned, emma-only, time-bounded waiver of a single TRIGGERED reviewer's
    unavailability. It waives unavailability only: it never converts a stale
    approval, a missing verdict or an ambiguous note into consent, never
    overrides a recorded withholding verdict (HOLD/BLOCKED/CHANGES REQUESTED or
    an undischarged CONDITIONAL), never waives the security reviewer on a
    security-triggered path, and never persists past 24h. Refused: a non-emma
    caller (before any request); an empty/absent compensating control; a
    window that is absent, non-integer, non-positive or >24h; a named reviewer
    holding an active withholding verdict at the reviewed SHA; maya on a
    security-triggered path; and a head that moves after the exception is
    recorded (the waiver is bound to the reviewed SHA). The accepted waiver is
    echoed and durably appended to the MR as
    [MERGE-RECORD] EXCEPTION reviewer=<name> until=<UTC> control=<text>.
    waive more than one reviewer per merge; the two-distinct-approval floor and
    the verdict gate remain fully enforced.
    Example: oelite-gitlab.sh mr-merge oelite/example 15 emma --expect-sha <reviewed-sha> --reviewer-exception victor 12 "victor OOTO; query-plan reviewed by grace offline"
    Example: oelite-gitlab.sh mr-merge oelite/example 15 emma --expect-sha <reviewed-sha> --verdict-gate
  mr-update <project-path> <mr-iid> <agent> <title> [description] [target-branch]
    Update MR title, description, or a verifiably non-protected, existing target.
    Empty arguments preserve existing fields. main/master/develop/uat, other
    protected exact/wildcard/inherited targets, qualified refs (refs/heads/...),
    branches that cannot be verified to exist, cross-project MRs, and incomplete,
    conflicting, or unavailable protection evidence are refused. No protected-
    target override is supported.
    Example: oelite-gitlab.sh mr-update uranus/origin-auth 420 isabella "fix: new title" "New description"

  mr-undraft <project-path> <mr-iid> [agent] [--expect-sha <full 40-hex SHA>] [--normalize-title]
    Clear the GitLab Draft flag on a merge request (#197). Unlike mr-update,
    which never touches the draft flag, this clears ONLY the draft flag — no
    commit, no new head, no pipeline re-run — so exact-head dispositions and
    approvals stay valid. The caller must be the MR author or an authorized
    role (emma); merged/closed MRs refuse naming the state. An optional
    --expect-sha guard refuses on head mismatch (fail closed). An already
    un-drafted MR is an idempotent success with a readback and no write.
    Clearing is TITLE-PREFIX driven on this GitLab (#197 reopened, evidence
    132294): the verb strips a recognized "Draft:" prefix (case-insensitive,
    optional surrounding whitespace, rest of the title preserved byte-exact)
    and PUTs ONLY the title — an accepted parameter — never a bare `draft`
    field, which this instance rejects with HTTP 400. draft=true with no
    recognized prefix refuses fail-closed. --normalize-title strips the
    broader prefix set (Draft:/[Draft]/(Draft)/WIP:/[WIP]) in the same
    title-only PUT.
    Example: oelite-gitlab.sh mr-undraft oelite/jupiter/apex 648 emma --expect-sha <reviewed-sha>

  mr-reviewer <project-path> <mr-iid> <agent> <reviewer>...
    Add one or more reviewers to an MR (reviewer agents resolved via registry).
    Example: oelite-gitlab.sh mr-reviewer uranus/origin-auth 420 daniel maya grace

  mr-status <project-path> <mr-iid>
     Report independent merge readiness, pipeline evidence, and approval state.
     Used for merge verification before labeling an issue Done.
     Surfacing includes the merge attribution (#278): the latest
     `[MERGE-RECORD] merged-by <kind> <id>` line from the MR notes (the record
     `mr-merge` appends), or an explicit not-recorded/unknown line — attribution
     is visible without reading session histories.
     Example: oelite-gitlab.sh mr-status uranus/origin-auth 15

  mr-approvals <project-path> <mr-iid>
     Read-only MR approval summary: approved count, approvals required, and
     each approved_by[].user.username.
     Example: oelite-gitlab.sh mr-approvals oelite/uranus/orion 275

   mr-show <project-path> <mr-iid> [--raw]
     Show an MR description and authoritative status fields through the wrapper.
     Use --raw to inspect the complete read-only API response.
      Example: oelite-gitlab.sh mr-show uranus/origin-auth 15 --raw

  mr-commits <project-path> <mr-iid> [--raw]
    List the commits of a merge request (read-only; sha, author, title).
    Pagination is bounded (100/page, 10 pages) and a page bound hit with a
    full final page fails closed — a truncated list must never look clean to
    the closing-keyword scanner (#224). --raw prints the merged JSON array.
      Example: oelite-gitlab.sh mr-commits uranus/orion 371 --raw

  mr-notes <project-path> <mr-iid> [agent] [--all] [--page N]
    List non-system comments on a merge request (read-only). Notes are read in
    chronological order, following pages up to a hard bound of 1000 notes /
    10 pages (#194); the bound is a ceiling and is never raised. When the bound
    is reached with a full final page a loud [NOTES-OVERFLOW] record is emitted
    and the view is marked TRUNCATED — treat notes evidence as unknown (fail
    closed). Use --all for the full bounded history, or --page N (1..10) for a
    single explicit page. Defaults to emma's PAT when [agent] is omitted.
    Example: oelite-gitlab.sh mr-notes oelite/helios/kortex 128 grace --all

  issue-notes <project-path> <iid> [agent] [--all] [--page N]
    List non-system comments on an issue (read-only). Notes are read in
    chronological order, following pages up to a hard bound of 1000 notes /
    10 pages (#194); the bound is a ceiling and is never raised. When the bound
    is reached with a full final page a loud [NOTES-OVERFLOW] record is emitted
    and the view is marked TRUNCATED — treat notes evidence as unknown (fail
    closed). Use --all for the full bounded history, or --page N (1..10) for a
    single explicit page. Defaults to emma's PAT.
    Example: oelite-gitlab.sh issue-notes oelite/helios/kortex 207 olivia --all

  checkpoint <project-path> <iid> <agent> <stage> [options]
    Validate and append a GitLab-backed mission checkpoint to issue notes.
    Required options: --task, --ac, --completed, --remaining, --attempt,
    --next, --dispatch, --task-type, --session-type.
    GitLab issue notes provide best-effort idempotency, not atomic exactly-once
    concurrent creation; observed same-key conflicts fail closed for reconciliation.
    No local issue/checkpoint files are created.
    Example: oelite-gitlab.sh checkpoint oelite/coding-standards 126 emma \\
      implementation --task "..." --ac "..." --completed "..." \\
      --remaining "..." --attempt 1 --next "..." --dispatch dispatched \\
      --task-type infrastructure --session-type primary

   pipeline-list <project-path> <agent> [<ref>]
      List pipeline id, status, SHA, and source, optionally filtered by ref.

  job-token-allowlist-add <project-path> <agent> <target-project>
      Add a target project to the source project's inbound CI_JOB_TOKEN allowlist.

  project-create <group-path> <agent> <project-slug> [--name <display>] [--description <text>] [--visibility private]
      Create a new GitLab project under <group-path> (POST /projects) without
      raw API calls. The namespace is resolved via GET /groups/:id first, then
      GET /projects/:id is probed so an existing project is refused with an
      explicit "already exists" diagnostic and NO write is sent. Permission
      denial, transport failure or malformed evidence fails closed and never
      claims success. Output is value-free (path + web URL only; the PAT and
      raw response are never echoed). Outside the oelite/ hierarchy requires
      --allow-outside-oelite. After creation use protected-branches to protect
      develop/uat/main (no new settings surface here).
      Example: oelite-gitlab.sh project-create oelite/helios ethan nexus-dashboard
      Example: oelite-gitlab.sh project-create oelite/helios ethan nexus-dashboard \\
        --name "Nexus Dashboard" --description "Helios app" --visibility private

  branch-create <project-path> <agent> <branch> --from <ref>
      Create a repository branch from <ref> (POST /projects/:id/repository/branches)
      without raw API calls. Needed when a new project inherits protected
      develop/uat/main rules at creation: a direct push is refused and an MR
      cannot target a branch that does not exist yet.
      The branch is probed with GET /projects/:id/repository/branches/:branch
      first: an existing branch is refused with an explicit "already exists"
      diagnostic and NO write is sent. A POST 400/409 "already exists" is also
      refused. Permission denial, transport failure or any other non-2xx fails
      closed and never claims success. Output is value-free (branch, ref and
      short commit SHA only; the PAT and raw response are never echoed).
      After creation use protected-branches to protect the new branch.
      Example: oelite-gitlab.sh branch-create oelite/helios/nexus-dashboard ethan \\
        develop --from main

  protected-branches <project-path> <agent>
      List protected branches (read-only diagnosis).

  protected-branch-show <project-path> <agent> <branch>
      Read one protected branch configuration (read-only diagnosis).

  protected-branch-code-owner <project-path> <agent> <branch> <on|off>
      Enable or disable protected-branch Code Owner approval, creating a
      missing protected branch with least-privilege defaults.

  protected-tags <project-path> [agent]
      List protected tags (read-only): tag name and create-access level.
      Defaults to emma's PAT; never echoes a token or the raw response.

  protected-tags-set <project-path> [agent] --tag <name> --create-access-level <0|30|40>
      Create a protected-tag rule so only the named access level may create
      tags matching <name>. 0 = No one, 30 = Developer, 40 = Maintainer.
      Emma-only. An existing rule is never rewritten: the same level is a
      verified no-op, a different level fails closed. Success is reported only
      after an independent read-back.
      Example: oelite-gitlab.sh protected-tags-set oelite/helios/nexus emma \\
        --tag uat --create-access-level 0

  pipeline-must-succeed <project-path> <agent> <on|off>
      Enable or disable the project successful-pipeline merge requirement.

  approvals-set <project-path> <agent> <approvals_required> [options]
      Set project-level merge-approval settings for a GitLab EE instance.
      The counted gate is enforced by creating/updating the project's
      any_approver approval rule via POST/PUT /projects/:id/approval_rules
      (approvals_before_merge in the legacy /approvals endpoint is deprecated
      since GitLab 12.3 and is silently ignored by current EE releases).
      Boolean approval settings are sent to PUT
      /projects/:id/merge_request_approval_setting (the modern EE surface).
      Positional: approvals_required (canonical decimal integer 0..100).
      Options (boolean flags; only the ones passed are sent):
        --reset-approvals-on-push on|off
        --disable-overriding-approvers-per-mr on|off
        --merge-request-author-approval on|off
        --merge-requests-disable-committers-approval on|off
      Preflight reads the authoritative state before any write: approval rules
      via GET /projects/:id/approval_rules and settings via
      GET /projects/:id/merge_request_approval_setting. A single write is
      permitted per invocation; requests needing multiple changes are rejected.
      Existing protections cannot be weakened. A write is confirmed only by
      independent read-back. For a settings change, pass the existing count.
      Count-only example: oelite-gitlab.sh approvals-set oelite/example ethan 2

  project-permissions <project-path> <agent>
      Print the calling PAT's project access level.

  project-approvals <project-path> [agent]
      Print the project's GitLab approval settings (approvals_required, specific
      approvers/approver-groups, reset rules). Use to verify whether the project
      enforces named approvers. Defaults to the emma PAT.
      Example: oelite-gitlab.sh project-approvals oelite/helios/kortex emma

  project-approvals-set <project-path> [agent] --required <n> [--reset-on-push true|false] [--expect-current-required <n>] [--i-understand-ungoverned]
      Set the per-repo approval floor (approvals_before_merge) and, optionally,
      reset_approvals_on_push. EMMA-ONLY (#190 AC3): any other caller is refused
      with a zero-request diagnostic. The wrapper consent gate (>=2 distinct
      non-author exact-head approvals + verdict gate) remains the authority; this
      platform setting is only a floor and must never undercut it.
        --required <n>                    mandatory; canonical decimal 0..100
        --reset-on-push true|false        optional; when omitted the current value is preserved
        --expect-current-required <n>     read-then-write compare-and-set guard; refuses naming the observed value on mismatch
        --i-understand-ungoverned         required to set --required 0
      Behavior: reads current state; lowering below the current count prints a
      warning. The reset half is written via PUT
      /projects/:id/merge_request_approval_setting (the EE approval-setting
      surface declares boolean settings ONLY and enforces at_least_one_of), as
      retain_approvals_on_push = INVERSE of the requested reset (reset=true =>
      retain=false). HTTP 200 is the only accepted write status; the command
      then re-reads GET /projects/:id/approvals and verifies reset-vs-reset.
      THE COUNT IS NOT SETTABLE ON THIS SURFACE: approvals_before_merge is not
      a declared parameter, so when it differs from --required the command
      prints a named diagnostic (count settable only via approval rules, gated
      on the human rules audit #134047/#134181), applies the boolean half if
      needed, and exits nonzero without any count success claim. The project
      edit endpoint silently ignores the deprecated approvals fields (#229);
      POST /projects/:id/approvals creates approval rules, not settings.
      Never echoes tokens; the project path is URL-encoded.
      Example: oelite-gitlab.sh project-approvals-set oelite/uranus/orion emma --required 2 --reset-on-push true --expect-current-required 0

  project-approval-setting <project-path> [agent]
      Read-only diagnostic for GET /projects/:id/merge_request_approval_setting —
      the EE surface project-approvals-set writes to. Prints a value-free table
      of setting keys with value/locked (never the raw response, never a token).
      A 403 is a Maintainer-role/entitlement boundary of the EE surface on this
      instance (fail-closed; not evidence about setting values).
      Example: oelite-gitlab.sh project-approval-setting oelite/uranus/orion emma

  project-approval-rules <project-path> [agent]
      Read-only listing of the project's GitLab approval RULES (GET
      /projects/:id/approval_rules). Outputs a value-free tabular format: rule
      id, name, approvals_required, and the count of eligible approvers. NEVER
      creates, updates, or deletes any rule; it is a read-only diagnostic. Use
      to verify that no stray rule artifact was left from the misdirected
      settings-write incident (issue #190, note 133880). Defaults to the emma
      PAT. Example: oelite-gitlab.sh project-approval-rules oelite/uranus/origin-auth emma

  ci-vars <project-path> [<agent>]
      List CI/CD variable KEYS with protected/masked/environment_scope flags for a
      project (for groups, prefix the path with groups/). READ-ONLY: variable
      VALUES are never printed.
      Example: oelite-gitlab.sh ci-vars oelite/helios/kortex
      Example: oelite-gitlab.sh ci-vars groups/oelite/helios

  ci-variable-set <project-path> <agent> <key> (--value-stdin | --value-env <VARNAME>) [--protected] [--masked] [--environment-scope <scope>]
      Create or update a project CI/CD variable (POST if absent, PUT if present).
      The value is NEVER printed or echoed and NEVER passed via argv (--value is
      rejected: argv leaks via shell history and process listings — #160).
      Source it from stdin (--value-stdin) or from an existing env var
      (--value-env <VARNAME>). --masked is validated against GitLab masking
      constraints (min 8 chars, no whitespace, restricted charset) BEFORE the
      API call. Output is limited to key + action + flags + HTTP status.
      Example: printf '%s' "$TOKEN" | oelite-gitlab.sh ci-variable-set oelite/helios/kortex ethan MY_KEY --value-stdin --protected
      Example: oelite-gitlab.sh ci-variable-set oelite/helios/kortex ethan MY_KEY --value-env MY_ENV_VAR

  ci-variable-delete <project-path> <agent> <key> [--environment-scope <scope>]
      Delete a project CI/CD variable. Prints only the KEY and the HTTP status —
      never any value material.
      Example: oelite-gitlab.sh ci-variable-delete oelite/helios/kortex ethan MY_KEY

  project-variable-set <project-path> [agent] --key <NAME>
      (--value <V> | --value-stdin | --value-env <VARNAME>)
      [--protected true|false] [--masked true|false] [--environment-scope <env>]
      Create or update a project CI/CD variable with upsert semantics: POST
      /projects/:id/variables first, and on HTTP 400 "has already been taken"
      PUT /projects/:id/variables/:key instead; the path taken is reported.
      EMMA-ONLY: any other agent is refused before any request (zero network
      calls). Output is value-free — key, protected, masked,
      environment_scope and the action label (created|updated) are printed,
      never the value or the raw response. A 2xx write is followed by an
      independent read-back of GET /projects/:id/variables/:key that prints
      key, protected, masked, environment_scope and value: present (len N)
      (never the value); non-2xx or mismatch fails closed. --protected
      defaults true, --masked defaults false; --masked true rejects --value
      (argv leaks secrets) and a value shorter than 8 chars or outside
      GitLab's masking charset is refused before the request (#160).
      Example: printf '%s' "$COUNTER" | oelite-gitlab.sh project-variable-set oelite/helios/kortex emma --key EPOCH_COUNTER --value-stdin --protected true
      Example: oelite-gitlab.sh project-variable-set oelite/helios/kortex emma --key FEATURE_FLAG --value 1 --masked false --environment-scope production

  runners <project-path> [<agent>]
      List runners visible to a project: id, status, shared flag, tags.
      READ-ONLY diagnosis for runner tag wiring (e.g. the 'kubernetes' tag).
      Example: oelite-gitlab.sh runners oelite/helios/kortex

  ci-lint <project-path> <branch> [<agent>]
      Ask GitLab to parse the branch's .gitlab-ci.yml and report valid/errors,
      stages and the JOB TABLE incl. the deploy jobs it decides to create.
      READ-ONLY (repo file read + project CI lint API).
      Example: oelite-gitlab.sh ci-lint oelite/helios/kortex uat

  project-clusters <project-path> [<agent>]
      Report project cluster integrations (agents) and environments, plus the
      ci_config_path / auto_devops attributes. READ-ONLY diagnostics for
      deploy-job pipeline wiring (coding-standards #88 series).
      Example: oelite-gitlab.sh project-clusters oelite/helios/kortex

  pipeline-jobs <project-path> <pipeline-id>
      List pipeline job status and failure reasons WITHOUT printing job traces.
      Use this to diagnose a failed pipeline reported by mr-status / mr-show.
      Example: oelite-gitlab.sh pipeline-jobs venus/mellow 9342

   pipeline-job-trace <project-path> <job-id>
      Print one job's trace for diagnosis. Treat the output as sensitive build data.
      Example: oelite-gitlab.sh pipeline-job-trace venus/mellow 12345

   pipeline-job-play <project-path> <job-id> [<agent>]
      Play (trigger) a manual job on its existing pipeline, attributed to
      <agent> (default emma). Use to run deploy jobs that wait on manual action.
      Example: oelite-gitlab.sh pipeline-job-play oelite/uranus/evitale 115406 emma

   pipeline-job-retry <project-path> <job-id> [<agent>]
      Retry a single failed job on its existing pipeline (same SHA), attributed to
      <agent> (default emma). Use for known-flaky failures so the reviewed head SHA
      is preserved instead of pushing a new commit.
      Example: oelite-gitlab.sh pipeline-job-retry oelite/helios/kortex 84300 ethan

   job-artifact <project-path> <job-id> <artifact-path> [--info] [--output <file>]
      Retrieve a single job artifact by path. Without --output the artifact is
      streamed to stdout (may be binary); --output <file> saves it to a file;
      --info reports safe metadata only (filename, size, job status) without
      fetching content. Fails closed on non-2xx responses; PATs are never printed.
      Example: oelite-gitlab.sh job-artifact oelite/venus/obelisk 93425 dist/sbom.json --info
      Example: oelite-gitlab.sh job-artifact oelite/venus/obelisk 93425 dist/sbom.json --output sbom.json

   registry-repositories <project-path>
      READ-ONLY: list the project's container-registry repositories (id + location).
      Empty registry prints a friendly message (exit 0).
      Example: oelite-gitlab.sh registry-repositories oelite/jupiter/apex

   registry-tag <project-path> <repository-id> <tag>
      READ-ONLY: resolve one container-registry tag to its immutable digest
      (name/digest/location/created_at) for Gate-3 image-pin evidence. Input is
      validated before any request; errors report HTTP status only (no body).
      Example: oelite-gitlab.sh registry-tag oelite/jupiter/apex 42 v1.2.3

   project-merge-method <project-path>
   project-merge-method <project-path> <agent> ff
      Read mode: print the project's current merge method (read-only).
      Update mode: set the merge method, agent attribution required. Only 'ff'
      (FF-only policy) is accepted; the authoritative server value is read back
      after the update. Mutations are attributed to the named agent's PAT.
      Example: oelite-gitlab.sh project-merge-method oelite/venus/obelisk
      Example: oelite-gitlab.sh project-merge-method oelite/venus/obelisk emma ff

   pipeline-cancel <project-path> <pipeline-id> [<agent>]
      Cancel a queued/running pipeline, attributed to <agent> (default emma). Use
      to clear redundant push pipelines (duplicates of MR pipelines) and superseded
      pipelines (merged branches) so the serialized runner is freed for work that
      actually gates a merge. GUARDED: refuses merge_request_event pipelines and
      unparseable resolve payloads (fail-closed), per review note 55358.
      Example: oelite-gitlab.sh pipeline-cancel oelite/uranus/origin-auth 11034 ethan

   pipeline-cancel-superseded <project-path> [<agent>] [--apply]
      Cancel ONLY pipelines that are provably obsolete: an MR pipeline whose MR
      head has moved (or whose MR is no longer opened), or a branch pipeline
      whose branch tip has moved. Resolves refs/merge-requests/<iid>/head via the
      MR and refs/heads/<branch> via the branch tip; skips merge-train refs, tags
      and anything it cannot resolve (fail-closed). The pipeline at the current
      head is never cancelled. Without --apply it prints the table and cancels
      nothing. Does NOT loosen pipeline-cancel, which still refuses MR pipelines.
      Example: oelite-gitlab.sh pipeline-cancel-superseded oelite/jupiter/apex emma --apply

  pipeline-retry <project-path> <pipeline-id> [<agent>]
      Retry a failed pipeline (all failed jobs) on its existing SHA, attributed to
      <agent> (default emma). Preserves the reviewed head SHA.
      Example: oelite-gitlab.sh pipeline-retry oelite/helios/kortex 84400 ethan

  mr-pipeline-create <project-path> <mr-iid> <agent>
      Create detached MR pipeline after source Git ref, MR Git ref, API SHA and diff head agree.
      Same-project MRs only; SSH read access required. Does NOT repair stale MR refs.
      Reports pipeline ID/SHA/source/status, rejects mismatched or merged-results evidence.
      Rechecks head after creation; never retries or changes approvals/CI configuration.

  pipeline-run <project-path> <ref> [<agent>]
      Create and run a new pipeline on <ref>, attributed to <agent> (default emma).
      Example: oelite-gitlab.sh pipeline-run oelite/helios/kortex develop ethan

  mr-close <project-path> <mr-iid> <agent>
    Close a merge request without merging (e.g. superseded, obsolete).
    Example: oelite-gitlab.sh mr-close uranus/origin-auth 15 emma

  mr-reopen <project-path> <mr-iid> <agent>
    Reopen a CLOSED merge request at the same head (#276) — the sanctioned
    inverse of mr-close. Refuses a merged MR; a no-op on an already-open MR.
    Records no approval or verdict: consent must be rebuilt after a reopen.
    Example: oelite-gitlab.sh mr-reopen uranus/origin-auth 15 emma

  identity-audit [--last N] [--identity NAME] [--target SUBSTRING]
    READ-ONLY, value-free view of the durable local identity audit (#254).
    Every identity-bearing command (mr-approve, mr-unapprove, mr-comment,
    mr-note-edit, mr-merge, mr-create, mr-close, mr-reopen, issue-comment,
    issue-status)
    appends an
    append-only record BEFORE its API call: UTC timestamp, subcommand, claimed
    identity, invoking session id (OPENCODE_SESSION_ID/CLAUDE_SESSION_ID or
    OELITE_SESSION_ID), target, and the outcome after the call. The log lives
    at $OELITE_IDENTITY_AUDIT when set, otherwise
    $XDG_STATE_HOME/oelite/identity-audit.log (default ~/.local/state/...);
    directory 0700, file 0600. No token material can reach the log. The
    read-back needs no credential (dispatches before the PAT loader).
    Example: oelite-gitlab.sh identity-audit --last 20 --identity ethan
    Example: oelite-gitlab.sh identity-audit --target 'oelite/jupiter/apex'

  issue-audit <project-path>
    List issues still open whose linked MRs were merged (#230).
    Paginates the open-issue and merged-MR scans to completion (no per_page
    window; loud [AUDIT-OVERFLOW] and a nonzero exit if ever capped). Linkage
    uses GitLab closes_issues (authoritative) plus explicit Refs/Part-of/issue-URL
    and branch-IID references; closings are [ACTION], reference-only links are
    [REVIEW]. Bare in-prose #N mentions are not treated as linkage. Also flags
    open issues carrying the Done label. Used for post-merge audit.
    Example: oelite-gitlab.sh issue-audit oelite/uranus/origin-auth

  mr-check-eligible <project-path>
    Check which open MRs meet auto-approval criteria. Fetches the open-MR list,
    then per-MR details for real head_pipeline evidence (the list endpoint does not
    serialize pipelines). Eligible = mergeable content, pipeline success on head SHA,
    not draft/WIP, not manual-review flagged, age >=10min. Unknown evidence fails closed.
    Pass --raw to dump the read-only list endpoint response.
    Example: oelite-gitlab.sh mr-check-eligible oelite/helios/core

mr-auto-approve <project-path>
     Auto-approve all MRs that meet eligibility criteria. Uses caller's PAT for approval attribution.
     Note: Security-sensitive MRs must be reviewed manually by Maya; architecture-critical by Marcus.
     Example: oelite-gitlab.sh mr-auto-approve oelite/helios/core

sync <worktree-id>
     Rebase the worktree's feature branch on the latest origin/develop.
     <worktree-id> is either <agent> or <agent>-<issue>.
     Use this to resolve conflicts before creating/updating an MR.
     Example: oelite-gitlab.sh sync daniel-42
     Example: oelite-gitlab.sh sync daniel

  status
    Show overall status: all worktrees, ahead/behind develop, stale detection.

  help
    Show this help message.

AGENTS:
  emma, marcus, daniel, sophia, jonathan, olivia,
  ethan, maya, victor, grace, felix, isabella

ENVIRONMENT:
  PATs are loaded from macOS Keychain via oelite-gitlab-env.sh.
  GitLab API: $OELITE_GITLAB_API (https://code.phanes.ltd/api/v4)
EOF
}

# Test hook: regression tests source the script with OELITE_SOURCABLE=1 to
# exercise functions directly (no CLI dispatch, no network, no PATs needed).
if [[ "${OELITE_SOURCABLE:-0}" == "1" ]]; then
  return 0 2>/dev/null || true
fi

if [[ $# -lt 1 ]]; then
  cmd_help
  exit 0
fi

command="$1"
shift

# #263: surface the tool-checkout revision on every real command (never on
# help). Best-effort and non-fatal — a stale tool is sometimes the only one
# available, but it must never be silent. Suppressible with OELITE_TOOLCHAIN_QUIET=1.
if [[ "${OELITE_TOOLCHAIN_QUIET:-0}" != "1" ]]; then
  case "$command" in
    help|--help|-h) ;;
    *) toolchain_report ;;
  esac
fi

case "$command" in
  setup)          cmd_setup "$@" ;;
  issues)         cmd_issues "$@" ;;
  issue-show)     cmd_issue_show "$@" ;;
  issue-notes)    cmd_issue_notes "$@" ;;
  checkpoint)     cmd_checkpoint "$@" ;;
  issue-create)   cmd_issue_create "$@" ;;
  issue-assign)   cmd_issue_assign "$@" ;;
  issue-comment)  cmd_issue_comment "$@" ;;
  issue-status)   cmd_issue_status "$@" ;;
  issue-label)    cmd_issue_label "$@" ;;
  issue-update)   cmd_issue_update "$@" ;;
 worktree-create) cmd_worktree_create "$@" ;;
 worktree-sync) cmd_worktree_sync "$@" ;;
 worktree-list) cmd_worktree_list "$@" ;;
  worktree-remove) cmd_worktree_remove "$@" ;;
  worktree-cleanup) cmd_worktree_cleanup "$@" ;;
  worktree-check-stale) cmd_worktree_check_stale "$@" ;;
  push-check)     cmd_push_check "$@" ;;
  mr-create)      cmd_mr_create "$@" ;;
  mr-list)        cmd_mr_list "$@" ;;
  mr-comment)     cmd_mr_comment "$@" ;;
  mr-upload)      cmd_mr_upload "$@" ;;
  mr-note-edit)   cmd_mr_note_edit "$@" ;;
  mr-approve)     cmd_mr_approve "$@" ;;
  mr-unapprove)   cmd_mr_unapprove "$@" ;;
  mr-update)      cmd_mr_update "$@" ;;
  mr-undraft)     cmd_mr_undraft "$@" ;;
  mr-reviewer)    cmd_mr_reviewer "$@" ;;
  mr-status)      cmd_mr_status "$@" ;;
  mr-approvals)   cmd_mr_approvals "$@" ;;
  mr-show)        cmd_mr_show "$@" ;;
  mr-commits)     cmd_mr_commits "$@" ;;
  mr-notes)       cmd_mr_notes "$@" ;;
  pipeline-list)  cmd_pipeline_list "$@" ;;
  job-token-allowlist-add) cmd_job_token_allowlist_add "$@" ;;
  project-create) cmd_project_create "$@" ;;
  branch-create)  cmd_branch_create "$@" ;;
  protected-branches) cmd_protected_branches "$@" ;;
  protected-branch-show) cmd_protected_branch_show "$@" ;;
  protected-branch-code-owner) cmd_protected_branch_code_owner "$@" ;;
  protected-tags) cmd_protected_tags "$@" ;;
  protected-tags-set) cmd_protected_tags_set "$@" ;;
  project-variable-set) cmd_project_variable_set "$@" ;;
  pipeline-must-succeed) cmd_pipeline_must_succeed "$@" ;;
  approvals-set)  cmd_approvals_set "$@" ;;
  project-permissions) cmd_project_permissions "$@" ;;
  project-approvals)   cmd_project_approvals "$@" ;;
  project-approvals-set) cmd_project_approvals_set "$@" ;;
  project-approval-setting) cmd_project_approval_setting "$@" ;;
  project-approval-rules) cmd_project_approval_rules "$@" ;;
  ci-vars)        cmd_ci_vars "$@" ;;
  ci-variable-set) cmd_ci_variable_set "$@" ;;
  ci-variable-delete) cmd_ci_variable_delete "$@" ;;
  ci-lint)        cmd_ci_lint "$@" ;;
  project-clusters) cmd_project_clusters "$@" ;;
  runners)        cmd_project_runners "$@" ;;
  pipeline-jobs)  cmd_pipeline_jobs "$@" ;;
  pipeline-job-trace) cmd_pipeline_job_trace "$@" ;;
  job-artifact) cmd_job_artifact "$@" ;;
  project-merge-method) cmd_project_merge_method "$@" ;;
  pipeline-job-retry) cmd_pipeline_job_retry "$@" ;;
  pipeline-job-cancel) cmd_pipeline_job_cancel "$@" ;;
  pipeline-job-play) cmd_pipeline_job_play "$@" ;;
  runner-list) cmd_runner_list "$@" ;;
  runner-show) cmd_runner_show "$@" ;;
  registry-repositories) cmd_registry_repositories "$@" ;;
  registry-tag) cmd_registry_tag "$@" ;;
  pipelines) cmd_pipelines "$@" ;;
  pipeline-cancel) cmd_pipeline_cancel "$@" ;;
  pipeline-cancel-superseded) cmd_pipeline_cancel_superseded "$@" ;;
  pat-rotate) cmd_pat_rotate "$@" ;;
  pipeline-retry) cmd_pipeline_retry "$@" ;;
  mr-pipeline-create) cmd_mr_pipeline_create "$@" ;;
  pipeline-run) cmd_pipeline_run "$@" ;;
  mr-merge)       cmd_mr_merge "$@" ;;
  mr-close)       cmd_mr_close "$@" ;;
  mr-reopen)      cmd_mr_reopen "$@" ;;
  mr-check-eligible) cmd_mr_check_eligible "$@" ;;
  mr-auto-approve)  cmd_mr_auto_approve "$@" ;;
  issue-audit)    cmd_issue_audit "$@" ;;
  sync)           cmd_sync "$@" ;;
  status)         cmd_status "$@" ;;
  worktree-owner) cmd_worktree_owner "$@" ;;
  oe-scope)       cmd_oe_scope "$@" ;;
  help|--help|-h) cmd_help ;;
  *)
    echo "[ERROR] Unknown command: $command" >&2
    echo "Run 'oelite-gitlab.sh help' for usage." >&2
    exit 1
    ;;
esac
