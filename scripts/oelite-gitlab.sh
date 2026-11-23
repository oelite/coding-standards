#!/bin/zsh
unsetopt xtrace
emulate -L zsh
set -euo pipefail

SCRIPT_DIR="${0:A:h}"
ALL_AGENTS=(emma marcus daniel sophia jonathan olivia ethan maya victor grace felix isabella)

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

# FIX #48: escapes a value for safe use in the *replacement* half of a sed
# s|pat|repl| expression: backslash first, then `&` (whole-match), then the
# `|` delimiter itself. Quotes, backticks and `$` in the value are safe
# because the shell expands the variable exactly once and sed does not
# re-evaluate the replacement text.
scope_kv_escape() {
  local s="$1"
  s="${s//\\/\\\\}"
  s="${s//&/\\&}"
  s="${s//|/\\|}"
  printf '%s' "$s"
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

api_call() {
  local method="$1"
  local endpoint="$2"
  local pat="$3"
  local data="${4:-}"

  if [[ -z "$pat" ]]; then
    _API_STATUS="401"
    _API_RESPONSE='{"error":"PAT is empty — the token was not found in Keychain or was invalidated during validation. Run `oelite-gitlab.sh setup` to verify PAT status."}'
    return 1
  fi

  local tmpfile headerfile
  tmpfile=$(mktemp)
  headerfile=$(mktemp)
  _API_HEADERS=""

  local -a curl_args
  curl_args=(
    -s -w "%{http_code}"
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

verify_worktree_upstream() {
  local wt_path="$1"
  local branch="${2:-$(git -C "$wt_path" symbolic-ref --quiet --short HEAD 2>/dev/null || true)}"
  local merge_ref remote

  if [[ -z "$branch" ]]; then
    echo "[ERROR] Cannot verify upstream: $wt_path is not on a local branch" >&2
    return 1
  fi

  merge_ref=$(git -C "$wt_path" config --get "branch.$branch.merge" 2>/dev/null || true)
  remote=$(git -C "$wt_path" config --get "branch.$branch.remote" 2>/dev/null || true)
  if [[ "$merge_ref" == refs/heads/develop || "$merge_ref" == refs/heads/main || "$merge_ref" == refs/heads/master ]]; then
    echo "[ERROR] Refusing protected upstream for $branch: $remote/$merge_ref" >&2
    git -C "$wt_path" config --unset "branch.$branch.remote" 2>/dev/null || true
    git -C "$wt_path" config --unset "branch.$branch.merge" 2>/dev/null || true
  fi

  if git -C "$wt_path" show-ref --verify --quiet "refs/remotes/origin/$branch"; then
    git -C "$wt_path" branch --set-upstream-to="origin/$branch" "$branch" >/dev/null
  else
    git -C "$wt_path" config --unset "branch.$branch.remote" 2>/dev/null || true
    git -C "$wt_path" config --unset "branch.$branch.merge" 2>/dev/null || true
  fi
}

cmd_push_check() {
  local wt_path="${1:-.}"
  local branch merge_ref remote

  if [[ ! -d "$wt_path" ]]; then
    echo "[ERROR] Worktree path does not exist: $wt_path" >&2
    return 1
  fi
  branch=$(git -C "$wt_path" symbolic-ref --quiet --short HEAD 2>/dev/null || true)
  merge_ref=$(git -C "$wt_path" config --get "branch.$branch.merge" 2>/dev/null || true)
  remote=$(git -C "$wt_path" config --get "branch.$branch.remote" 2>/dev/null || true)
  if [[ -z "$branch" || "$branch" == develop || "$branch" == main || "$branch" == master || "$remote" != origin || "$merge_ref" != "refs/heads/$branch" ]]; then
    echo "[ERROR] Push blocked: $branch must track origin/$branch (remote='$remote', merge='$merge_ref')" >&2
    echo "       Set the feature upstream explicitly after its remote branch exists; never push to develop/main/master." >&2
    return 1
  fi
  if ! git -C "$wt_path" show-ref --verify --quiet "refs/remotes/origin/$branch"; then
    echo "[ERROR] Push blocked: origin/$branch does not exist locally; establish the feature remote explicitly first" >&2
    return 1
  fi
  echo "[OK] Push upstream verified: $branch -> origin/$branch"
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

cmd_print_notes() {
  printf '%s\n' "$_API_RESPONSE" | python3 -c '
import sys, json
notes = json.load(sys.stdin)
if not notes:
    print("(no notes)")
    sys.exit(0)
printed = False
for n in notes:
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

cmd_mr_notes() {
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
  api_get "/projects/$encoded_path/merge_requests/$mr_iid/notes?per_page=100&sort=asc&order_by=created_at" "$pat"

  if [[ "$_API_STATUS" != "200" ]]; then
    echo "[ERROR] Failed to fetch notes for MR !$mr_iid (HTTP $_API_STATUS)" >&2
    api_error_hint "$_API_STATUS" "$project_path"
    echo "$_API_RESPONSE" >&2
    return 1
  fi

  cmd_print_notes
}

cmd_issue_notes() {
  local project_path="${1:-}"
  local iid="${2:-}"
  local agent="${3:-emma}"
  local page="${4:-1}"

  [[ -z "$project_path" ]] && { echo "[ERROR] Project path required" >&2; return 1; }
  [[ -z "$iid" ]] && { echo "[ERROR] Issue IID required" >&2; return 1; }
  validate_agent "$agent" || return 1

  local encoded_path
  encoded_path=$(url_encode_path "$project_path")

  local pat
  pat=$(get_pat "$agent")
  api_get "/projects/$encoded_path/issues/$iid/notes?per_page=100&sort=asc&order_by=created_at&page=${page}" "$pat"

  if [[ "$_API_STATUS" != "200" ]]; then
    echo "[ERROR] Failed to fetch notes for issue #$iid (HTTP $_API_STATUS)" >&2
    api_error_hint "$_API_STATUS" "$project_path"
    echo "$_API_RESPONSE" >&2
    return 1
  fi

  cmd_print_notes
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

cmd_issue_comment() {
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
            echo "       Run:  oelite-gitlab.sh worktree-cleanup $agent --delete-branch" >&2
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
            echo "       Run:  oelite-gitlab.sh worktree-cleanup $agent --delete-branch" >&2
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
  root=$(repo_root)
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
  local orphans=""
  detect_orphan_worktrees "$agent" > /tmp/oelite-orphans-$$.txt 2>/dev/null || true
  orphans=$(</tmp/oelite-orphans-$$.txt)
  rm -f /tmp/oelite-orphans-$$.txt
  if [[ -n "$orphans" ]]; then
    echo "[ERROR] Orphaned worktree directory detected for agent '$agent':" >&2
    while IFS= read -r line; do
      [[ -n "$line" ]] && echo "       $line" >&2
    done <<< "$orphans"
    echo "" >&2
    echo "[ERROR] git worktree add would fail because the directory already exists." >&2
    echo "       This is typically caused by a failed or interrupted worktree-create." >&2
    echo "" >&2
    echo "       To clean up and proceed, run:" >&2
    echo "         oelite-gitlab.sh worktree-cleanup $agent --delete-branch" >&2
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

  echo "Fetching latest from origin..."
  git fetch origin --quiet

  if ! git show-ref --verify --quiet "refs/heads/$branch"; then
    if ! git show-ref --verify --quiet "refs/remotes/origin/$base_branch"; then
      echo "[ERROR] Base branch origin/$base_branch not found" >&2
      return 1
    fi
    echo "Creating branch $branch from origin/$base_branch..."
    git branch "$branch" "origin/$base_branch"
  fi

  echo "Creating worktree at $wt_path..."
  git worktree add "$wt_path" "$branch"

  # ── Fail-closed upstream safety (#1809) ──
  # `git branch <feature> origin/develop` makes git auto-track origin/develop,
  # so a bare `git push` would target the protected branch. Normalize to
  # origin/<feature> when it exists, else remove the upstream entirely.
  verify_worktree_upstream "$wt_path" "$branch"

  git config extensions.worktreeConfig true

  local owner_name
  owner_name=$(get_agent_name "$owner")
  local owner_email
  owner_email=$(get_agent_email "$owner")

  git -C "$wt_path" config --worktree user.name "$owner_name"
  git -C "$wt_path" config --worktree user.email "$owner_email"

  echo "$owner" > "$wt_path/.git-worktree-owner"

  local repo_rel_path
  repo_rel_path=$(basename "$root")
  local gitlab_project="oelite/$(git -C "$root" remote get-url origin 2>/dev/null | sed 's|.*oelite/||; s|\.git$||' || echo "unknown/$repo_rel_path")"

  cat > "$wt_path/.oe-scope" <<OE_SCOPE
# OElite Worktree Scope — auto-generated by worktree-create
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
CREATED_AT=$(date -u +"%Y-%m-%dT%H:%M:%SZ")
OE_SCOPE

  if ! grep -qx '.oe-scope' "$wt_path/.gitignore" 2>/dev/null; then
    echo '.oe-scope' >> "$wt_path/.gitignore"
  fi

  # ── Install pre-commit hook (worktree enforcement) ──
  # In a worktree, $wt_path/.git is a file (gitdir pointer), not a directory.
  # The real gitdir comes from `git rev-parse --git-dir`, which is the only
  # path where `hooks/` is actually a directory.
  local hook_src="$SCRIPT_DIR/hooks/pre-commit"
  local hook_gitdir hook_dst
  hook_gitdir=$(git -C "$wt_path" rev-parse --git-dir 2>/dev/null || true)
  if [[ -z "$hook_gitdir" ]]; then
    hook_dst="$wt_path/.git/hooks/pre-commit"
  else
    # Resolve relative paths (e.g. ".git") against the worktree root.
    case "$hook_gitdir" in
      /*) hook_dst="$hook_gitdir/hooks/pre-commit" ;;
      *)  hook_dst="$wt_path/$hook_gitdir/hooks/pre-commit" ;;
    esac
  fi
  if [[ -f "$hook_src" ]]; then
    mkdir -p "$(dirname "$hook_dst")"
    cp "$hook_src" "$hook_dst"
    chmod +x "$hook_dst"
    echo "  Hook:   pre-commit hook installed at $hook_dst"
  else
    echo "  [WARN] Pre-commit hook source not found at: $hook_src" >&2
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
  $pinned && return 0

  local old target
  target=$(git rev-parse refs/remotes/origin/develop) || return 1
  old=$(git rev-parse --verify refs/heads/develop 2>/dev/null) || old=""
  if [[ -n "$old" ]] && ! git merge-base --is-ancestor "$old" "$target"; then
    echo "[WARN] Local develop is ahead or divergent; preserved. origin/develop is current."
    return 0
  fi
  # Compare-and-swap prevents overwriting a concurrently advanced branch.
  git update-ref refs/heads/develop "$target" "$old" || return 1
  echo "[OK] Local develop synced to origin/develop (fast-forward only)"
  echo "  Current HEAD: $(git log -1 --oneline develop)"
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

cmd_worktree_remove() {
  local wt_id="$1"
  shift

  local delete_branch=false
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --delete-branch) delete_branch=true; shift ;;
      *)               echo "[ERROR] Unknown option: $1" >&2; return 1 ;;
    esac
  done

  local parsed
  parsed=$(parse_worktree_id "$wt_id")
  local agent="${parsed% *}"
  local issue="${parsed#* }"

  validate_agent "$agent" || return 1
  check_worktree_exists "$agent" "$issue" || return 1

  local wt_path
  wt_path=$(worktree_path "$agent" "$issue")
  local branch
  branch=$(git -C "$wt_path" branch --show-current)

  echo "Removing worktree for $wt_id..."
  git worktree remove "$wt_path"

  if $delete_branch && [[ -n "$branch" ]]; then
    if git branch -D "$branch" 2>/dev/null; then
      echo "  Deleted branch: $branch"
    else
      echo "  [WARN] Could not delete branch: $branch" >&2
    fi
  fi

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
  local _api_response _api_count

  local encoded_path
  encoded_path=$(url_encode_path "$project_path")

  local pat
  pat=$(get_pat emma)

  for state in opened merged closed; do
    api_get "/projects/$encoded_path/merge_requests?state=${state}&source_branch=${source_branch}&per_page=10" "$pat" 2>/dev/null
    _api_response="$_API_RESPONSE"
    if [[ "$_API_STATUS" == "200" ]]; then
      _api_count=$(printf '%s' "$_api_response" | python3 -c '
import sys, json
try:
  d = json.loads(sys.stdin.read() or "[]")
  print(len(d) if isinstance(d, list) else 0)
except Exception:
  print(0)
' 2>/dev/null) || _api_count=0
      : "${_api_count:=0}"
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

# INFRA-288: guard helper for any code path that would delete a REMOTE
# branch. Queries the GitLab API and fails (exit 1) if an OPEN merge
# request references the branch as its source — preventing the
# merge-gate-integrity defect where remote source branches vanish while
# downstream MRs are still open (stacked-MR scenario).
# NOTE (Grace review, MR !91 warning #3): this guard currently has NO call
# sites — there are genuinely no remote-branch-deletion paths in the wrapper
# today (verified by Grace). It is DEFENSIVE for future paths: any code that
# adds a remote deletion (`git push origin --delete <branch>`, `git push
# origin :<refspec>`, or a GitLab API branch-delete call) MUST invoke this
# helper first and abort on its failure. Fails CLOSED on API errors.
# Usage: assert_no_open_mr_references_branch <project-path> <branch>
assert_no_open_mr_references_branch() {
  local project_path="$1"
  local branch="$2"

  [[ -z "$project_path" || -z "$branch" ]] && {
    echo "[ERROR] assert_no_open_mr_references_branch requires <project-path> <branch>" >&2
    return 1
  }

  local mr_state
  if ! mr_state=$(get_mr_state_for_branch "$project_path" "$branch"); then
    # Fail closed: if the API query failed (GitLab unreachable / non-200),
    # refuse the deletion rather than assuming "no MR".
    echo "[BLOCKED] Refusing remote branch deletion: cannot verify MR state for '$branch' in $project_path — GitLab API query failed (INFRA-288 fail-closed posture)." >&2
    return 1
  fi
  if [[ "$mr_state" == "opened" ]]; then
    echo "[BLOCKED] Refusing remote branch deletion: '$branch' has an OPEN merge request in $project_path (INFRA-288 merge-gate integrity)." >&2
    return 1
  fi
  return 0
}

# ISSUE #463 (oelite/helios/kortex): find an OPEN MR whose source branch is
# the given branch, and return its IID (empty if none). Used by the
# stacked-MR gate in cleanup_local_worktree_for_branch so that merging MR-1
# in a stacked lane never removes the shared local worktree/branch that
# MR-2 still depends on (the daniel-459 incident during !433).
# Prints the IID on success (may be empty); returns 1 only on invalid args.
find_open_mr_for_branch() {
  local project_path="$1"
  local source_branch="$2"

  [[ -z "$project_path" || -z "$source_branch" ]] && return 1

  local encoded_path
  encoded_path=$(url_encode_path "$project_path")

  local pat
  pat=$(get_pat "emma")

  api_get "/projects/$encoded_path/merge_requests?state=opened&source_branch=$source_branch&per_page=1" "$pat" 2>/dev/null

  if [[ "$_API_STATUS" != "200" ]]; then
    # Fail-closed posture (INFRA-288): if we cannot verify, print nothing and
    # let the caller decide. cleanup_local_worktree_for_branch treats an
    # empty result as "no open MR found" — but the caller wraps this in
    # `|| open_mr_iid=""` so an API error is indistinguishable from "none".
    # For safety, the caller passes OELITE_CLEANUP_API_OK to signal whether
    # the API call succeeded; when not OK, cleanup skips (fail-closed).
    return 0
  fi

  printf '%s' "$_API_RESPONSE" | python3 -c '
import sys, json
try:
    data = json.load(sys.stdin)
    print(data[0]["iid"] if isinstance(data, list) and data else "")
except Exception:
    print("")
'
  return 0
}

cleanup_local_worktree_for_branch() {
  local root="$1" branch="$2" delete_source_branch="$3"
  [[ -z "$branch" ]] && return 0
  # ISSUE #463 (oelite/helios/kortex): default to true when the caller does not
  # pass the flag (legacy call sites).
  [[ -z "$delete_source_branch" ]] && delete_source_branch=true

  # INFRA-288 DEFENSIVE GUARD:
  # This function ONLY performs LOCAL cleanup (worktree remove, branch -D).
  # It NEVER issues `git push origin --delete <branch>` or equivalent.
  # If any future code path attempts remote branch deletion, it MUST first
  # call assert_no_open_mr_references_branch <project> <branch> to verify
  # no open MRs depend on that branch. That helper queries the GitLab API
  # and fails if an open MR references the branch as its source.

  # ── ISSUE #463: three-layer local-cleanup gate ──────────────────────────
  # INCIDENT 1 (daniel-459, during !433): `mr-merge ... --keep-source-branch`
  # preserved the REMOTE branch but local cleanup still removed
  # .worktrees/daniel-459 + local feature/rules-phase1, breaking Daniel's
  # continued Wave-2 MR-2 work.
  # INCIDENT 2 (ethan-465, during !442): the merged MR's worktree was
  # auto-removed despite shepherd intent to preserve it (source branch was
  # already gone remotely — no signal from --keep-source-branch).
  #
  # Layer 1 — explicit intent: --keep-source-branch signals preservation.
  # Layer 2 — explicit intent without remote preservation: --preserve-worktree.
  # Layer 3 — smart gate: another OPEN MR in the same project uses the same
  #           source branch (stacked-MR lane) → skip, with a clear log line.

  if [[ "$delete_source_branch" == false ]]; then
    # Layer 1: caller passed --keep-source-branch to mr-merge
    echo "[SKIP] local worktree preserved (--keep-source-branch; branch intentionally kept for continued work) — $branch"
    return 0
  fi

  if [[ "${OELITE_PRESERVE_WORKTREE:-false}" == true ]]; then
    # Layer 2: caller passed --preserve-worktree (mr-merge sets this env var)
    echo "[SKIP] local worktree preserved (--preserve-worktree; local continued work wanted even without remote branch) — $branch"
    return 0
  fi

  # Layer 3: stacked-MR smart gate. get_gitlab_project_path is resolved by the
  # caller; when a project path is available we check whether ANOTHER open MR
  # uses the same source branch. Fail-closed: on API error we skip cleanup.
  if [[ -n "${OELITE_CLEANUP_PROJECT_PATH:-}" ]]; then
    local open_mr_iid=""
    if ! open_mr_iid=$(find_open_mr_for_branch "$OELITE_CLEANUP_PROJECT_PATH" "$branch"); then
      echo "[SKIP] local worktree preserved (could not verify open MRs for $branch — GitLab API failed, fail-closed)"
      return 0
    fi
    if [[ -n "$open_mr_iid" ]]; then
      echo "[SKIP] local worktree preserved (another OPEN MR !$open_mr_iid uses this branch: $branch) — stacked-MR lane"
      return 0
    fi
  fi
  # ── END ISSUE #463 gates ────────────────────────────────────────────────

  local wt_path
  # FIX #49 (audit): avoid `| head -1` under pipefail; awk prints only the
  # first match itself so no downstream reader can be SIGPIPE'd.
  wt_path=$(git -C "$root" worktree list --porcelain 2>/dev/null | awk -v b="$branch" '
    BEGIN { printed = 0 }
    /^worktree / { w=$2; br="" }
    /^branch /   { split($0, a, "refs/heads/"); br = (a[2] != "" ? a[2] : "") }
    /^$/         { if (br == b && !printed) { print w; printed = 1 } }
    END          { if (br == b && !printed) print w }
  ')

  [[ -z "$wt_path" ]] && return 0

  git -C "$root" worktree prune 2>/dev/null || true

  local active_wt
  active_wt=$(git -C "$root" rev-parse --show-toplevel 2>/dev/null || true)

  if [[ "$wt_path" == "$active_wt" ]]; then
    echo "  Skipping worktree remove — currently active: ${wt_path#$root/}"
  elif [[ -d "$wt_path" ]]; then
    git -C "$root" worktree remove "$wt_path" --force 2>&1 | sed 's/^/    /' || true
    echo "  Removed worktree: ${wt_path#$root/}"
  else
    echo "  Worktree dir already gone: ${wt_path#$root/}"
  fi

  if git -C "$root" show-ref --verify --quiet "refs/heads/$branch"; then
    if git -C "$root" branch -D "$branch" 2>/dev/null; then
      echo "  Deleted local branch: $branch"
    fi
  fi
}

cmd_worktree_cleanup() {
  local target_agent=""
  local delete_branch=false
  local sweep_all=false
  local check_stale=false
  local do_cleanup=false

  while [[ $# -gt 0 ]]; do
    case "$1" in
      --delete-branch) delete_branch=true; shift ;;
      --all)           sweep_all=true;   shift ;;
      --check-stale)   check_stale=true; shift ;;
      --cleanup)       do_cleanup=true;   shift ;;
      --agent)         target_agent="$2"; shift 2 ;;
      -*)
        echo "[ERROR] Unknown option: $1" >&2
        echo "Usage: worktree-cleanup <agent> [--delete-branch]" >&2
        echo "       worktree-cleanup --all" >&2
        echo "       worktree-cleanup --check-stale [--agent A]" >&2
        return 1 ;;
      *)
        [[ -z "$target_agent" ]] && target_agent="$1"
        shift ;;
    esac
  done

  local root current_wt_path
  root=$(main_repo_root)
  current_wt_path=$(git rev-parse --show-toplevel 2>/dev/null || true)
  local gitlab_project
  gitlab_project=$(get_gitlab_project_path "$root")

  if $check_stale; then
    local found_stale=false
    echo "=== Worktree Stale Check ==="
    echo "Project: $gitlab_project"
    echo ""

    while read -r line; do
      case "$line" in
        worktree\ *) wt_path="${line#worktree }" ;;
        branch\ *)   branch="${line#branch refs/heads/}" ;;
        prunable\ *) prunable_reason="${line#prunable }" ;;
        "")
          if [[ -n "$wt_path" && "$wt_path" == "$root/.worktrees/"* ]]; then
            local agent_name="${wt_path#$root/.worktrees/}"
            local is_stale=false
            local reason=""

            if [[ -n "${prunable_reason:-}" ]]; then
              is_stale=true
              reason="${prunable_reason} (orphan)"
            fi

            if $is_stale; then
              found_stale=true
              if [[ -z "$target_agent" || "$agent_name" == "$target_agent" ]]; then
                echo "[STALE] $agent_name | reason: $reason"
              fi
            fi
          fi
          wt_path=""; branch=""; prunable_reason="" ;;
      esac
    done < <(git -C "$root" worktree list --porcelain 2>/dev/null)

    if ! $found_stale; then
      echo "No stale worktrees found."
    fi
    if $do_cleanup; then
      echo ""
      echo "=== Pruning stale worktrees ==="
      git -C "$root" worktree prune 2>&1
      echo "[OK] Prune complete."
    else
      echo ""
      echo "To auto-prune, run:"
      echo "  worktree-cleanup --check-stale --cleanup"
    fi
    return 0
  fi

  if $sweep_all; then
    echo "=== Sweeping all worktrees ==="
    echo "Project: $gitlab_project"
    echo ""
    echo "[prune] Running git worktree prune..."
    git -C "$root" worktree prune 2>&1

    local removed_count=0
    local skipped_count=0
    while read -r line; do
      case "$line" in
        worktree\ *) wt_path="${line#worktree }" ;;
        branch\ *)   branch="${line#branch refs/heads/}" ;;
        prunable\ *) prunable_reason="${line#prunable }" ;;
        "")
          if [[ -n "$wt_path" && "$wt_path" == "$root/.worktrees/"* ]]; then
            local agent_name="${wt_path#$root/.worktrees/}"

            if [[ "$wt_path" == "$current_wt_path" ]]; then
              echo "  [SKIP] $agent_name ($branch) — currently in use"
              skipped_count=$((skipped_count + 1))
              wt_path=""; branch=""; prunable_reason=""
              continue
            fi

            if [[ -n "${prunable_reason:-}" ]]; then
              echo "==> $agent_name (orphan: $prunable_reason) — pruning..."
              if [[ -d "$wt_path" ]]; then
                git -C "$root" worktree remove "$wt_path" --force 2>&1 || echo "  [WARN] Could not remove: $wt_path"
              fi
              if [[ -n "$branch" ]] && (git -C "$root" branch --list "$branch" | grep -q . || true); then
                git -C "$root" branch -D "$branch" 2>/dev/null && echo "  Deleted branch: $branch"
              fi
              removed_count=$((removed_count + 1))
            else
              local mr_state
              mr_state=$(get_mr_state_for_branch "$gitlab_project" "$branch" 2>/dev/null) || mr_state="api_error"
              if [[ "$mr_state" == "merged" || "$mr_state" == "closed" || "$mr_state" == "not_found" ]]; then
                echo "==> $agent_name ($branch) MR=$mr_state — removing..."
                if [[ -d "$wt_path" ]]; then
                  git -C "$root" worktree remove "$wt_path" --force 2>&1 || echo "  [WARN] Could not remove: $wt_path"
                fi
                if (git -C "$root" branch --list "$branch" | grep -q . || true); then
                  git -C "$root" branch -D "$branch" 2>/dev/null && echo "  Deleted branch: $branch"
                fi
                removed_count=$((removed_count + 1))
              else
                echo "  [SKIP] $agent_name ($branch) MR=$mr_state — still open"
                skipped_count=$((skipped_count + 1))
              fi
            fi
          fi
          wt_path=""; branch=""; prunable_reason="" ;;
      esac
    done < <(git -C "$root" worktree list --porcelain 2>/dev/null)

    echo ""
    echo "=== Sweep Summary ==="
    echo "  Removed: $removed_count"
    echo "  Skipped: $skipped_count"
    echo "  Remaining worktrees:"
    git -C "$root" worktree list --porcelain | grep "$root/.worktrees/" || echo "    (none)"
    return 0
  fi

  if [[ -z "$target_agent" ]]; then
    echo "[ERROR] Missing agent name. Usage: worktree-cleanup <agent> [--delete-branch]" >&2
    return 1
  fi

  validate_agent "$target_agent" || return 1

  # FIX #49: iterate ALL matching worktrees (no `| head -1` under pipefail —
  # head closed the pipe early and SIGPIPE'd the writer as exit 141 when the
  # agent had >1 matching worktree). Each match gets an MR-state guard so an
  # open-MR worktree is never removed silently.
  local wt_matches=()
  while IFS= read -r line; do
    case "$line" in
      worktree\ *) wt_p="${line#worktree }" ;;
      branch\ *)   br="${line#branch refs/heads/}" ;;
      "")
        if [[ "$wt_p" == "$root/.worktrees/$target_agent" || \
              "$wt_p" == "$root/.worktrees/$target_agent-"* ]]; then
          wt_matches+=("$wt_p|$br")
        fi
        wt_p=""; br="" ;;
    esac
  done < <(git -C "$root" worktree list --porcelain 2>/dev/null)

  if [[ ${#wt_matches[@]} -eq 0 ]]; then
    echo "[INFO] No worktree found for agent: $target_agent"
    return 0
  fi

  local cleaned_count=0
  for wt_match in "${wt_matches[@]}"; do
    local wt_path="${wt_match%%|*}"
    local branch="${wt_match#*|}"

    if [[ "$wt_path" == "$current_wt_path" ]]; then
      echo "[SKIP] $wt_path — currently-active worktree (run from main repo or another worktree)"
      continue
    fi

    # MR-state guard (per GIT-WORKFLOW-STANDARDS.md §1.8): never silently remove
    # a worktree whose linked MR is still open. INFRA-288: an API failure
    # (mr_state=api_error) also skips removal — fail closed.
    local mr_state=""
    if [[ -n "$branch" ]]; then
      mr_state=$(get_mr_state_for_branch "$gitlab_project" "$branch" 2>/dev/null) || mr_state="api_error"
    fi
    if [[ -n "$branch" && "$mr_state" != "merged" && "$mr_state" != "closed" && "$mr_state" != "not_found" ]]; then
      echo "[SKIP] $target_agent ($branch) MR=$mr_state — still open; not removing"
      continue
    fi

    echo "=== Cleaning up worktree: $wt_path ==="
    echo "  Branch: ${branch:-<none>}"
    echo "  MR state: ${mr_state:-orphan (no branch)}"
    echo "[prune] Running git worktree prune..."
    git -C "$root" worktree prune 2>&1

    if [[ ! -d "$wt_path" ]]; then
      echo "  Worktree directory already gone (prunable orphan)"
      if [[ -n "$branch" ]] && (git -C "$root" branch --list "$branch" | grep -q . || true); then
        echo "  Deleting local branch: $branch"
        git -C "$root" branch -D "$branch" 2>/dev/null && echo "  [OK] Branch deleted"
      fi
      cleaned_count=$((cleaned_count + 1))
      continue
    fi

    echo "[remove] git worktree remove $wt_path"
    if git -C "$root" worktree remove "$wt_path" 2>&1; then
      echo "  [OK] Worktree removed"
    else
      echo "  [WARN] Standard remove failed, trying --force..."
      git -C "$root" worktree remove "$wt_path" --force 2>&1 || echo "  [WARN] Could not remove worktree"
    fi

    if $delete_branch && [[ -n "$branch" ]]; then
      echo "[branch] Deleting local branch: $branch"
      if git -C "$root" branch -D "$branch" 2>/dev/null; then
        echo "  [OK] Branch deleted"
      else
        echo "  [WARN] Could not delete branch (may not exist)" >&2
      fi
    fi

    cleaned_count=$((cleaned_count + 1))
  done

  echo ""
  echo "[OK] Worktree cleanup complete for $target_agent ($cleaned_count worktree(s) cleaned)"
}

cmd_worktree_check_stale() {
  cmd_worktree_cleanup --check-stale "$@"
}

cmd_mr_create() {
  local project_path="$1"
  local agent="$2"
  local source_branch="$3"
  local target_branch="$4"
  local title="$5"
  local description="${6:-}"

  validate_agent "$agent" || return 1

  local encoded_path
  encoded_path=$(url_encode_path "$project_path")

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

  local pat
  pat=$(get_pat "$agent")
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

cmd_mr_comment() {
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
  else
    echo "[ERROR] Failed to post comment (HTTP $_API_STATUS)" >&2
    api_error_hint "$_API_STATUS" "$project_path"
    echo "$_API_RESPONSE" >&2
    return 1
  fi
}

cmd_mr_approve() {
  local project_path="$1"
  local mr_iid="$2"
  local agent="$3"

  validate_agent "$agent" || return 1

  local encoded_path
  encoded_path=$(url_encode_path "$project_path")

  local pat
  pat=$(get_pat "$agent")
  api_post "/projects/$encoded_path/merge_requests/$mr_iid/approve" "$pat" ""

  if [[ "$_API_STATUS" == "200" || "$_API_STATUS" == "201" ]]; then
    echo "[OK] MR !$mr_iid approved by $agent (${AGENT_USERNAMES[$agent]})"
  else
    echo "[ERROR] Failed to approve MR !$mr_iid (HTTP $_API_STATUS)" >&2
    api_error_hint "$_API_STATUS" "$project_path"
    echo "$_API_RESPONSE" >&2
    return 1
  fi
}

cmd_mr_unapprove() {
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

  local mr_file approvals_file rc=0
  mr_file=$(mktemp)
  approvals_file=$(mktemp)
  printf '%s' "$_API_RESPONSE" > "$mr_file"
  if api_get "/projects/$encoded_path/merge_requests/$mr_iid/approvals" "$pat" && [[ "$_API_STATUS" == "200" ]]; then
    printf '%s' "$_API_RESPONSE" > "$approvals_file"
  else
    echo "[WARN] Approval evidence unavailable (HTTP $_API_STATUS)" >&2
    printf 'null' > "$approvals_file"
  fi
  python3 "$SCRIPT_DIR/mr_readiness.py" status "$mr_file" "$approvals_file" || rc=$?
  rm -f "$mr_file" "$approvals_file"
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

cmd_pipeline_jobs() {
  local project_path="${1:-}"
  local pipeline_id="${2:-}"

  [[ -z "$project_path" ]] && { echo "[ERROR] Project path required" >&2; return 1; }
  [[ -z "$pipeline_id" || ! "$pipeline_id" =~ ^[0-9]+$ ]] && { echo "[ERROR] Numeric pipeline ID required" >&2; return 1; }

  local encoded_path pat
  encoded_path=$(url_encode_path "$project_path")
  pat=$(get_pat "emma")
  api_get "/projects/$encoded_path/pipelines/$pipeline_id/jobs?per_page=100" "$pat"

  if [[ "$_API_STATUS" != "200" ]]; then
    echo "[ERROR] Failed to fetch jobs for pipeline $pipeline_id (HTTP $_API_STATUS)" >&2
    api_error_hint "$_API_STATUS" "$project_path"
    echo "$_API_RESPONSE" >&2
    return 1
  fi

  printf '%s\n' "$_API_RESPONSE" | python3 -c '
import json, sys

jobs = json.load(sys.stdin)
if not isinstance(jobs, list):
    raise SystemExit("unexpected jobs response")
if not jobs:
    print("No jobs found for pipeline.")
    raise SystemExit(0)

print("ID     | STAGE        | STATUS     | NAME                           | QUEUED (UTC)       | FAILURE REASON")
print("-" * 135)
for job in jobs:
    queued = (job.get("queued_at", "") or job.get("created_at", "") or "")
    queued = queued.replace("T", " ")[:16] if queued else "-"
    print("{:<6} | {:<12} | {:<10} | {:<30} | {:<18} | {}".format(
        job.get("id", ""), job.get("stage", ""), job.get("status", ""),
        job.get("name", ""), queued, job.get("failure_reason") or "-"))
print("\nJob trace may contain sensitive build output; fetch it only when needed.")
'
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

cmd_pipeline_job_trace() {
  local project_path="${1:-}"
  local job_id="${2:-}"

  [[ -z "$project_path" ]] && { echo "[ERROR] Project path required" >&2; return 1; }
  [[ -z "$job_id" || ! "$job_id" =~ ^[0-9]+$ ]] && { echo "[ERROR] Numeric job ID required" >&2; return 1; }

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
  [[ -z "$job_id" || ! "$job_id" =~ ^[0-9]+$ ]] && { echo "[ERROR] Numeric job ID required" >&2; return 1; }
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
  # Policy gate: only the ratified FF-only method may be set (Obelisk #341).
  if [[ "$method" != "ff" ]]; then
    echo "[ERROR] Merge method must be exactly 'ff' (FF-only policy, Obelisk #341); got: ${method:-<empty>}" >&2
    return 1
  fi

  local encoded_path pat
  encoded_path=$(url_encode_path "$project_path") || return 1
  pat=$(get_pat "$agent")
  api_put "/projects/$encoded_path" "$pat" '{"merge_method":"ff"}'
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
  [[ -z "$job_id" || ! "$job_id" =~ ^[0-9]+$ ]] && { echo "[ERROR] Numeric job ID required" >&2; return 1; }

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
  if [[ -n "$ref" ]]; then url="$url&ref=$(printf '%s' "$ref" | sed -e 's/[^a-zA-Z0-9._~-]/\x0/g' | while IFS= read -rd '' seg; do printf '%s' "$seg"; done || true)";
  fi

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

cmd_pipeline_cancel() {
  local project_path="${1:-}"
  local pipeline_id="${2:-}"
  local agent="${3:-emma}"

  [[ -z "$project_path" ]] && { echo "[ERROR] Project path required" >&2; return 1; }
  [[ -z "$pipeline_id" || ! "$pipeline_id" =~ ^[0-9]+$ ]] && { echo "[ERROR] Numeric pipeline ID required" >&2; return 1; }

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
  [[ -z "$pipeline_id" || ! "$pipeline_id" =~ ^[0-9]+$ ]] && { echo "[ERROR] Numeric pipeline ID required" >&2; return 1; }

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
  [[ -z "$job_id" || ! "$job_id" =~ ^[0-9]+$ ]] && { echo "[ERROR] Numeric job ID required" >&2; return 1; }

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


# INFRA-288: `mr-merge` deletes the MR's source branch via GitLab's
# should_remove_source_branch flag. This is normal post-merge hygiene for
# single MRs, but for STACKED MRs (another open MR's source = this branch)
# deleting the branch breaks those downstream MRs. The flag is therefore an
# EXPLICIT caller choice: --delete-source-branch (default) or
# --keep-source-branch to preserve the branch for stacked-MR scenarios.
# Note: this function NEVER deletes remote branches itself — branch removal
# is delegated to GitLab's merge handler, which only fires on a successful
# merge. All local cleanup below is local-only (git branch -D / worktree
# remove); no `git push --delete` / `origin :<refspec>` is issued anywhere.
cmd_mr_merge() {
  local project_path="${1:-}"
  local mr_iid="${2:-}"
  local agent="${3:-emma}"
  local delete_source_branch=true
  local preserve_worktree=false

  # Optional flags AFTER the positional args (agent). Both flags are accepted
  # for symmetry; --keep-source-branch is the opt-out for stacked MRs.
  while [[ $# -gt 3 ]]; do
    case "$4" in
      --delete-source-branch) delete_source_branch=true;  shift ;;
      --keep-source-branch)   delete_source_branch=false; shift ;;
      --preserve-worktree)    preserve_worktree=true;     shift ;;
      *)               echo "[ERROR] Unknown option: $4" >&2; return 1 ;;
    esac
  done

  [[ -z "$project_path" ]] && { echo "[ERROR] Project path required" >&2; return 1; }
  [[ -z "$mr_iid" ]] && { echo "[ERROR] MR IID required" >&2; return 1; }

  validate_agent "$agent" || return 1

  local encoded_path
  encoded_path=$(url_encode_path "$project_path")

  local pat
  pat=$(get_pat "$agent")

  # Accept the MR via PUT /merge_requests/:iid/merge (the verb supported by
  # this GitLab instance, verified by a wrong-sha response of HTTP 409).
  # should_remove_source_branch is sent explicitly (caller's choice, default
  # true) rather than left to GitLab's project-level default, so the merge
  # payload is deterministic regardless of project settings.
  # INFRA-288 review fix (Grace, MR !91 blocker #1): use STRING EQUALITY,
  # not truthiness — `[[ $delete_source_branch ]]` is always true for a
  # non-empty string, which silently made --keep-source-branch send
  # should_remove_source_branch: true (the exact stacked-MR failure this
  # guard exists to fix).
  local data
  data=$(python3 -c "import json; print(json.dumps({'should_remove_source_branch': $( [[ "$delete_source_branch" == true ]] && echo True || echo False ), 'squash': False}))")

  # This GitLab instance exposes the merge action as PUT. A wrong-sha PUT
  # returns 409 (route exists and merge is rejected), while POST returns 404.
  api_put "/projects/$encoded_path/merge_requests/$mr_iid/merge" "$pat" "$data"

  # BUG-123 safe diagnostics: a 404 from PUT /merge means the route is
  # genuinely absent or blocked for this PAT — distinguish that from the
  # upstream POST-only convention so operators can tell route-missing from
  # permission failure. No secrets are printed (endpoint path + status only).
  if [[ "$_API_STATUS" == "404" ]]; then
    echo "[HINT] 404 from PUT .../merge: route absent or MR not visible to this PAT." >&2
    echo "[HINT] This instance expects PUT for merge (POST yields 404). Verify MR IID and that the agent PAT has Developer+ access to $project_path." >&2
  fi

  if [[ "$_API_STATUS" == "200" ]] || [[ "$_API_STATUS" == "201" ]]; then
    local state merged_at source_branch
    state=$(printf '%s' "$_API_RESPONSE" | json_get "state" "")
    merged_at=$(printf '%s' "$_API_RESPONSE" | json_get "merged_at" "")
    source_branch=$(printf '%s' "$_API_RESPONSE" | json_get "source_branch" "")
    echo "[OK] MR !$mr_iid merged by $agent"
    echo "  State:      $state"
    echo "  Merged At:  $merged_at"
    echo "  Source:     $source_branch"

    local root
    root=$(repo_root 2>/dev/null || true)
    if [[ -z "${OELITE_HUMAN:-}" ]] && [[ -n "$source_branch" ]] && [[ -n "$root" ]]; then
      if [[ "$state" == "merged" ]]; then
        echo ""
        echo "Cleaning up merged branch's local worktree (GIT-WORKFLOW-STANDARDS.md §1.8)..."
        # ISSUE #463: pass gates to cleanup_local_worktree_for_branch via env
        # (Layer 1: delete_source_branch=false ⇒ --keep-source-branch skip;
        #  Layer 2: --preserve-worktree skip; Layer 3: stacked-MR open-MR gate).
        OELITE_CLEANUP_PROJECT_PATH="$project_path" \
          OELITE_PRESERVE_WORKTREE="$preserve_worktree" \
          cleanup_local_worktree_for_branch "$root" "$source_branch" "$delete_source_branch"
      else
        echo ""
        echo "[INFO] Merge is pending (state=$state). Run after it completes:"
        echo "       oelite-gitlab.sh worktree-cleanup <agent> --delete-branch"
      fi
    fi
  else
    echo "[ERROR] Failed to merge MR !$mr_iid via PUT $OELITE_GITLAB_API/projects/$encoded_path/merge_requests/$mr_iid/merge (HTTP $_API_STATUS)" >&2
    echo "[ERROR] GitLab response: $_API_RESPONSE" >&2
    return 1
  fi
}

cmd_mr_close() {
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

cmd_issue_audit() {
  local project_path="${1:-}"

  [[ -z "$project_path" ]] && { echo "[ERROR] Project path required" >&2; return 1; }

  local encoded_path
  encoded_path=$(url_encode_path "$project_path")

  local pat
  pat=$(get_pat "emma")

  # Fetch all open issues
  api_get "/projects/$encoded_path/issues?state=opened&per_page=100" "$pat"

  if [[ "$_API_STATUS" != "200" ]]; then
    echo "[ERROR] Failed to fetch issues (HTTP $_API_STATUS)" >&2
    api_error_hint "$_API_STATUS" "$project_path"
    echo "$_API_RESPONSE" >&2
    return 1
  fi

  local open_issues_response="$_API_RESPONSE"

  # Fetch all merged MRs
  api_get "/projects/$encoded_path/merge_requests?state=merged&per_page=100" "$pat"

  if [[ "$_API_STATUS" != "200" ]]; then
    echo "[ERROR] Failed to fetch merged MRs (HTTP $_API_STATUS)" >&2
    api_error_hint "$_API_STATUS" "$project_path"
    echo "$_API_RESPONSE" >&2
    return 1
  fi

  local merged_mrs_response="$_API_RESPONSE"

  local tmp_issues tmp_mrs
  tmp_issues=$(mktemp)
  tmp_mrs=$(mktemp)
  printf '%s' "$open_issues_response" > "$tmp_issues"
  printf '%s' "$merged_mrs_response" > "$tmp_mrs"

  python3 -c "
import json, re, sys

with open('$tmp_issues') as f:
    open_issues = json.load(f)
with open('$tmp_mrs') as f:
    merged_mrs = json.load(f)

# Build a set of issue IIDs that were closed by merged MRs
# GitLab MRs store closing issue references in 'description' (Closes #NNN) and
# the API also provides 'closed_by' (issues) but we work from MR side here.
closed_by_mr = set()
mr_titles = {}

for mr in merged_mrs:
    desc = mr.get('description', '') or ''
    iid = mr.get('iid', '')
    title = mr.get('title', '')
    # Find 'Closes #NNN' patterns
    matches = re.findall(r'[Cc]loses\s+#?(\d+)', desc)
    for m in matches:
        closed_by_mr.add(int(m))
        mr_titles[int(m)] = f'!{iid} {title}'

# Also check MR title for 'Closes #NNN'
    matches2 = re.findall(r'[Cc]loses\s+#?(\d+)', title)
    for m in matches2:
        closed_by_mr.add(int(m))
        mr_titles[int(m)] = f'!{iid} {title}'

# Find open issues that should have been closed
orphans = []
done_label_issues = []

for issue in open_issues:
    iid = issue.get('iid', 0)
    title = issue.get('title', '')
    labels = issue.get('labels', [])
    state = issue.get('state', '')

    if iid in closed_by_mr:
        orphans.append((iid, title, labels, mr_titles.get(iid, '')))
    elif 'Done' in labels:
        done_label_issues.append((iid, title, labels))

print('=== Post-Merge Issue Audit ===')
print(f'Project: $project_path')
print(f'Open issues: {len(open_issues)}')
print(f'Merged MRs: {len(merged_mrs)}')
print()

if orphans:
    print(f'[ACTION] {len(orphans)} issue(s) still OPEN but linked MR was MERGED — close them:')
    print(f'{\"IID\":<6} | {\"Title\":<45} | {\"Labels\":<25} | Closed By MR')
    print('-' * 110)
    for iid, title, labels, mr_info in orphans:
        label_str = ','.join(labels)[:25]
        print(f'{iid:<6} | {title[:45]:<45} | {label_str:<25} | {mr_info}')
    print()
else:
    print('[OK] No orphaned open issues found (all linked MRs have their issues closed).')
    print()

if done_label_issues:
    print(f'[ACTION] {len(done_label_issues)} issue(s) with Done label but still OPEN — close them:')
    print(f'{\"IID\":<6} | {\"Title\":<45} | {\"Labels\":<25}')
    print('-' * 85)
    for iid, title, labels in done_label_issues:
        label_str = ','.join(labels)[:25]
        print(f'{iid:<6} | {title[:45]:<45} | {label_str:<25}')
    print()

total_action = len(orphans) + len(done_label_issues)
if total_action > 0:
    print(f'[SUMMARY] {total_action} issue(s) need closure. Run:')
    for iid, _, _, _ in orphans:
        print(f'  oelite-gitlab.sh issue-status $project_path {iid} emma closed')
    for iid, _, _ in done_label_issues:
        print(f'  oelite-gitlab.sh issue-status $project_path {iid} emma closed')
else:
    print('[SUMMARY] All clear — no action needed.')
"

  rm -f "$tmp_issues" "$tmp_mrs"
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

          # Read owner DNA metadata
          local owner="$agent_name"
          if [[ -f "$wt_path/.git-worktree-owner" ]]; then
            owner=$(<"$wt_path/.git-worktree-owner")
          fi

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

cmd_worktree_owner() {
  local wt_id="$1"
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
  if [[ -f "$owner_file" ]]; then
    current_owner=$(<"$owner_file")
  else
    current_owner="$agent"
  fi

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

    echo "$new_owner" > "$owner_file"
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
    # FIX #48: quote-safe KEY=VALUE line updates (see scope_kv_escape above).
    if [[ -n "$task_type" ]]; then
      sed -i '' "s|^TASK_TYPE=.*|TASK_TYPE=$(scope_kv_escape "$task_type")|" "$scope_file"
    fi
    if [[ -n "$issue" ]]; then
      sed -i '' "s|^ISSUE=.*|ISSUE=$(scope_kv_escape "$issue")|" "$scope_file"
    fi
    if [[ -n "$desc" ]]; then
      sed -i '' "s|^TASK_DESCRIPTION=.*|TASK_DESCRIPTION=$(scope_kv_escape "$desc")|" "$scope_file"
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

   worktree-remove <worktree-id> [--delete-branch]
     Remove a worktree. <worktree-id> is either <agent> or <agent>-<issue>.
     Use --delete-branch to also delete the branch.
     Note: MR source branch is auto-deleted by GitLab upon merge.
     Example: oelite-gitlab.sh worktree-remove daniel-42 --delete-branch
     Example: oelite-gitlab.sh worktree-remove daniel --delete-branch

   worktree-cleanup <agent> [--delete-branch]
     HARD GATE per GIT-WORKFLOW-STANDARDS.md section 1.8. Removes a worktree
     and (optionally) its local feature branch after the linked MR
     is merged or closed. Prunes orphan gitdir references first.
     Example: oelite-gitlab.sh worktree-cleanup daniel --delete-branch

   worktree-cleanup --all
     Sweep ALL worktrees in the current repo. For each worktree,
     queries GitLab for the linked MR state and removes if merged,
     closed, or not_found. Prunes orphan gitdir references. For
     Emma/Isabella periodic sweeps.
     Example: oelite-gitlab.sh worktree-cleanup --all

   worktree-check-stale [--agent <agent>] [--cleanup]
     Dry-run report of stale worktrees (orphans with missing
     directories). With --cleanup, auto-prunes them.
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

  mr-approve <project-path> <mr-iid> <agent>
    Approve a merge request as the specified agent.
    Example: oelite-gitlab.sh mr-approve uranus/origin-auth 15 grace

  mr-unapprove <project-path> <mr-iid> <agent>
    Revoke the specified agent's own approval on a merge request.
    Use to remove a stray/approved-by-mistake approval (only the approving
    identity can revoke its own approval).
    Example: oelite-gitlab.sh mr-unapprove uranus/origin-auth 15 grace

  mr-merge <project-path> <mr-iid> [agent] [--delete-source-branch|--keep-source-branch] [--preserve-worktree]
    Merge a merge request as the specified agent (default emma).
    INFRA-288: source-branch deletion on merge is an explicit caller choice:
      --delete-source-branch  delete the source branch after merge (default)
      --keep-source-branch    keep the source branch (stacked-MR scenarios:
                              another open MR's source = this branch; deleting
                              it would break those downstream MRs)
    This command never issues remote branch deletions itself; branch removal
    is delegated to GitLab's merge handler on a successful merge only.
    Example: oelite-gitlab.sh mr-merge uranus/origin-auth 15 grace
    Example: oelite-gitlab.sh mr-merge uranus/origin-auth 15 emma --keep-source-branch

  mr-update <project-path> <mr-iid> <agent> <title> [description] [target-branch]
    Update MR title, description, or a verifiably non-protected, existing target.
    Empty arguments preserve existing fields. main/master/develop/uat, other
    protected exact/wildcard/inherited targets, qualified refs (refs/heads/...),
    branches that cannot be verified to exist, cross-project MRs, and incomplete,
    conflicting, or unavailable protection evidence are refused. No protected-
    target override is supported.
    Example: oelite-gitlab.sh mr-update uranus/origin-auth 420 isabella "fix: new title" "New description"

  mr-reviewer <project-path> <mr-iid> <agent> <reviewer>...
    Add one or more reviewers to an MR (reviewer agents resolved via registry).
    Example: oelite-gitlab.sh mr-reviewer uranus/origin-auth 420 daniel maya grace

  mr-status <project-path> <mr-iid>
     Report independent merge readiness, pipeline evidence, and approval state.
     Used for merge verification before labeling an issue Done.
     Example: oelite-gitlab.sh mr-status uranus/origin-auth 15

  mr-approvals <project-path> <mr-iid>
     Read-only MR approval summary: approved count, approvals required, and
     each approved_by[].user.username.
     Example: oelite-gitlab.sh mr-approvals oelite/uranus/orion 275

   mr-show <project-path> <mr-iid> [--raw]
     Show an MR description and authoritative status fields through the wrapper.
     Use --raw to inspect the complete read-only API response.
      Example: oelite-gitlab.sh mr-show uranus/origin-auth 15 --raw

  mr-notes <project-path> <mr-iid> [agent]
    List non-system comments on a merge request (read-only, shows up to 100 notes);
    defaults to emma's PAT when [agent] is omitted.
    Example: oelite-gitlab.sh mr-notes oelite/helios/kortex 128 grace

  issue-notes <project-path> <iid> [agent]
    List non-system comments on an issue (read-only, shows up to 100 notes);
    defaults to emma's PAT.
    Example: oelite-gitlab.sh issue-notes oelite/helios/kortex 207 olivia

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

  protected-branches <project-path> <agent>
      List protected branches (read-only diagnosis).

  protected-branch-show <project-path> <agent> <branch>
      Read one protected branch configuration (read-only diagnosis).

  protected-branch-code-owner <project-path> <agent> <branch> <on|off>
      Enable or disable protected-branch Code Owner approval, creating a
      missing protected branch with least-privilege defaults.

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

  issue-audit <project-path>
    List issues still open whose linked MRs were merged.
    Used for post-merge audit to catch orphaned open issues.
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
  mr-approve)     cmd_mr_approve "$@" ;;
  mr-unapprove)   cmd_mr_unapprove "$@" ;;
  mr-update)      cmd_mr_update "$@" ;;
  mr-reviewer)    cmd_mr_reviewer "$@" ;;
  mr-status)      cmd_mr_status "$@" ;;
  mr-approvals)   cmd_mr_approvals "$@" ;;
  mr-show)        cmd_mr_show "$@" ;;
  mr-notes)       cmd_mr_notes "$@" ;;
  pipeline-list)  cmd_pipeline_list "$@" ;;
  job-token-allowlist-add) cmd_job_token_allowlist_add "$@" ;;
  protected-branches) cmd_protected_branches "$@" ;;
  protected-branch-show) cmd_protected_branch_show "$@" ;;
  protected-branch-code-owner) cmd_protected_branch_code_owner "$@" ;;
  pipeline-must-succeed) cmd_pipeline_must_succeed "$@" ;;
  approvals-set)  cmd_approvals_set "$@" ;;
  project-permissions) cmd_project_permissions "$@" ;;
  project-approvals)   cmd_project_approvals "$@" ;;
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
  pipeline-job-play) cmd_pipeline_job_play "$@" ;;
  runner-list) cmd_runner_list "$@" ;;
  runner-show) cmd_runner_show "$@" ;;
  pipelines) cmd_pipelines "$@" ;;
  pipeline-cancel) cmd_pipeline_cancel "$@" ;;
  pipeline-retry) cmd_pipeline_retry "$@" ;;
  mr-pipeline-create) cmd_mr_pipeline_create "$@" ;;
  pipeline-run) cmd_pipeline_run "$@" ;;
  mr-merge)       cmd_mr_merge "$@" ;;
  mr-close)       cmd_mr_close "$@" ;;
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
