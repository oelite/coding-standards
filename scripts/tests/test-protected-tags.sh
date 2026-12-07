#!/usr/bin/env zsh
# Offline suite for the #306 `protected-tags` / `protected-tags-set` commands
# (capability required by oelite/helios/nexus#243 AC2).
#
# Covers, with NO network access and NO live project mutation:
#   * argument/usage validation (rejected before any credential or transport)
#   * project-path and tag-name allowlists (no regex module dependency)
#   * Emma-only refusal with ZERO requests (in-process AND full-CLI entry)
#   * read-only listing: value-free table, empty state, fail-closed on
#     malformed/ambiguous evidence with no partial table
#   * pagination: X-Next-Page walking and page merging, refusal of a full page
#     with no forward link, the 10-page bound, malformed X-Next-Page, preflight
#     detection of a tag that exists only on a later page, and (the #306 HOLD
#     finding) no zsh `local` output leaking into any captured channel
#   * idempotent no-op when the rule already matches
#   * refusal to rewrite an existing rule with a different level (no POST)
#   * POST shape: /projects/<encoded>/protected_tags with
#     {"name":..., "create_access_level":<int>}
#   * write failure (409) => nonzero, no success claim
#   * read-back mismatch/absence => nonzero, no success claim
#   * token/raw-response hygiene (no credential or raw body ever echoed)
#
# Transport is supplied by in-process api_get/api_post doubles; the full-CLI
# zero-request case uses shimmed `security`/`curl` marker files.
#
# Run from anywhere:
#   coding-standards/scripts/tests/test-protected-tags.sh

set -euo pipefail

SCRIPT_DIR="${0:A:h}"
WRAPPER="$SCRIPT_DIR/../oelite-gitlab.sh"

PASS=0
FAIL=0
pass() { print -P "  %F{green}[PASS]%f ${1//\%/%%}"; PASS=$((PASS + 1)); }
fail() { print -P "  %F{red}[FAIL]%f ${1//\%/%%}"; FAIL=$((FAIL + 1)); }

TMPROOT="$(mktemp -d "${TMPDIR:-/tmp}/oelite-ptags-test.XXXXXX")"
TMPROOT="${TMPROOT:A}"
trap 'rm -rf "$TMPROOT"' EXIT

# Synthetic credential source for the wrapper's environment loader.
security() {
  [[ "$1" == find-generic-password ]] || return 1
  print -r -- 'offline-ptags-fixture'
}
export OELITE_VALIDATE_PATS=false

source "$WRAPPER" help >/dev/null

# ── in-process transport doubles ───────────────────────────────────────────
# Command substitution runs the command in a subshell, so transport state
# lives in FILES (variables set inside api_* would vanish).
PT_CALL_LOG="$TMPROOT/calls.log"
PT_GETPAT_LOG="$TMPROOT/getpat.log"
PT_GET_COUNT="$TMPROOT/get.count"
PT_GET1_BODY="$TMPROOT/get1.body"
PT_GET1_HTTP="$TMPROOT/get1.http"
PT_GET2_BODY="$TMPROOT/get2.body"
PT_GET2_HTTP="$TMPROOT/get2.http"
PT_POST_STATUS="$TMPROOT/post.http"
PT_POST_ENDPOINT="$TMPROOT/post.endpoint"
PT_POST_PAYLOAD="$TMPROOT/post.payload"
PT_TOKEN='offline-fixture-token'
PT_MARKER='synthetic-sensitive-response'

api_get() {
  print -r -- "GET:$1" >> "$PT_CALL_LOG"
  local n=0
  if [[ -f "$PT_GET_COUNT" ]]; then n=$(<"$PT_GET_COUNT"); fi
  n=$(( n + 1 ))
  print -r -- "$n" > "$PT_GET_COUNT"
  _API_HEADERS=""
  if (( n == 1 )); then
    _API_STATUS="$(<"$PT_GET1_HTTP")"
    _API_RESPONSE="$(<"$PT_GET1_BODY")"
  else
    _API_STATUS="$(<"$PT_GET2_HTTP")"
    _API_RESPONSE="$(<"$PT_GET2_BODY")"
  fi
  return 0
}
api_post() {
  print -r -- "POST:$1" >> "$PT_CALL_LOG"
  print -r -- "$1" > "$PT_POST_ENDPOINT"
  print -r -- "${3:-}" > "$PT_POST_PAYLOAD"
  _API_STATUS="$(<"$PT_POST_STATUS")"
  _API_RESPONSE="$PT_MARKER"
  _API_HEADERS=""
  return 0
}
get_pat() { print -r -- called >> "$PT_GETPAT_LOG"; print -r -- "$PT_TOKEN"; }

# Build a protected-tags response from name/level pairs.
tags_json() {
  python3 - "$@" <<'PY'
import json, sys
args = sys.argv[1:]
labels = {0: "No one", 30: "Developers", 40: "Maintainers"}
entries = []
for index in range(0, len(args), 2):
    level = int(args[index + 1])
    entries.append({
        "name": args[index],
        "create_access_levels": [{
            "access_level": level,
            "access_level_description": labels.get(level, "Unknown"),
        }],
    })
print(json.dumps(entries))
PY
}

set_get1() { print -r -- "$1" > "$PT_GET1_BODY"; print -r -- "${2:-200}" > "$PT_GET1_HTTP"; }
set_get2() { print -r -- "$1" > "$PT_GET2_BODY"; print -r -- "${2:-200}" > "$PT_GET2_HTTP"; }
set_post() { print -r -- "${1:-201}" > "$PT_POST_STATUS"; }

pt_prepare() {
  : > "$PT_CALL_LOG"; : > "$PT_GETPAT_LOG"
  rm -f "$PT_GET_COUNT" "$PT_POST_ENDPOINT" "$PT_POST_PAYLOAD"
  set_get1 '[]'
  set_get2 '[]'
  set_post 201
}

pt_run() { # args...
  RC=0
  OUT=$(cmd_protected_tags_set "$@" 2>&1) || RC=$?
  CALLS="$(<"$PT_CALL_LOG")"
  WRITES=$(grep -E '^(POST|PUT):' "$PT_CALL_LOG" || true)
  PT_WRITE_COUNT=$(grep -cE '^(POST|PUT):' "$PT_CALL_LOG" || true)
  PT_WRITE_EP_VAL=''
  if [[ -f "$PT_POST_ENDPOINT" ]]; then PT_WRITE_EP_VAL=$(<"$PT_POST_ENDPOINT"); fi
  PT_WRITE_PL_VAL=''
  if [[ -f "$PT_POST_PAYLOAD" ]]; then PT_WRITE_PL_VAL=$(<"$PT_POST_PAYLOAD"); fi
  PT_GETPAT_VAL=''
  if [[ -f "$PT_GETPAT_LOG" ]]; then PT_GETPAT_VAL=$(<"$PT_GETPAT_LOG"); fi
  CALL_SEQ=$(awk '{printf "%s%s", (NR>1?" ":""), $0} END{print ""}' "$PT_CALL_LOG")
}

pt_case() { pt_prepare; pt_run "$@"; }

pt_list_run() { # args...
  RC=0
  OUT=$(cmd_protected_tags "$@" 2>&1) || RC=$?
  PT_GETPAT_VAL=''
  if [[ -f "$PT_GETPAT_LOG" ]]; then PT_GETPAT_VAL=$(<"$PT_GETPAT_LOG"); fi
  CALLS="$(<"$PT_CALL_LOG")"
}

expect_no_request_rejection() { # label expected-substring
  if [[ $RC -ne 0 && "$OUT" == *"$2"* && -z "$CALLS" && -z "$PT_GETPAT_VAL" ]]; then
    pass "$1"
  else
    fail "$1 (rc=$RC getpat=[$PT_GETPAT_VAL] calls=[$CALLS] out=$OUT)"
  fi
}

print "\nPart A — argument and usage validation (zero requests)"

pt_case
expect_no_request_rejection 'A1 missing project path refused' 'requires a namespaced project path'
pt_case fixture --tag uat --create-access-level 0
expect_no_request_rejection 'A2 non-namespaced project refused' 'requires a namespaced project path'
pt_case 'fixture/pro ject' --tag uat --create-access-level 0
expect_no_request_rejection 'A3 project path with a space refused' 'requires a namespaced project path'
pt_case fixture/project nobody --tag uat --create-access-level 0
expect_no_request_rejection 'A4 unknown agent refused' 'unknown agent'
pt_case fixture/project emma
expect_no_request_rejection 'A5 missing --tag refused' '--tag <name> is mandatory'
pt_case fixture/project emma --tag uat
expect_no_request_rejection 'A6 missing --create-access-level refused' '--create-access-level <0|30|40> is mandatory'
for bad in 20 -1 40x '+0' ' 0' 1e1; do
  pt_case fixture/project emma --tag uat --create-access-level "$bad"
  expect_no_request_rejection "A7 --create-access-level '${(qq)bad}' refused" 'must be 0 (No one), 30 (Developer) or 40 (Maintainer)'
done
pt_case fixture/project emma --tag uat --tag main --create-access-level 0
expect_no_request_rejection 'A8 duplicate --tag refused' 'Duplicate protected-tags-set option: --tag'
pt_case fixture/project emma --tag uat --create-access-level 0 --create-access-level 0
expect_no_request_rejection 'A9 duplicate --create-access-level refused' 'Duplicate protected-tags-set option: --create-access-level'
pt_case fixture/project emma --tag
expect_no_request_rejection 'A10 --tag without value refused' '--tag requires a value'
pt_case fixture/project emma --tag uat --create-access-level
expect_no_request_rejection 'A11 --create-access-level without value refused' '--create-access-level requires a value'
pt_case fixture/project emma --tag uat --create-access-level 0 --bogus
expect_no_request_rejection 'A12 unknown option refused' 'Unknown protected-tags-set option'
for bad_tag in 'a b' '-uat' '..' 'uat..x' 'uat/' '/uat' 'uat~1' 'uat:1' 'uat?'; do
  pt_case fixture/project emma --tag "$bad_tag" --create-access-level 0
  if [[ $RC -ne 0 && -z "$CALLS" && -z "$PT_GETPAT_VAL" && "$OUT" == *'--tag'* ]]; then
    pass "A13 invalid tag name '${(qq)bad_tag}' refused"
  else
    fail "A13 '${(qq)bad_tag}' (rc=$RC calls=[$CALLS] out=$OUT)"
  fi
done
long_tag="$(python3 -c 'print("a" * 256)')"
pt_case fixture/project emma --tag "$long_tag" --create-access-level 0
expect_no_request_rejection 'A14 over-long tag name refused' 'must be 1..255 characters'

print "\nPart B — Emma-only identity (zero requests, in-process)"

pt_case fixture/project ethan --tag uat --create-access-level 0
if [[ $RC -ne 0 && "$OUT" == *'Emma-only'* && "$OUT" == *'No request was sent.'* && -z "$CALLS" && -z "$PT_GETPAT_VAL" ]]; then
  pass 'B1 non-emma (ethan) refused before any credential load or transport'
else
  fail "B1 (rc=$RC getpat=[$PT_GETPAT_VAL] calls=[$CALLS] out=$OUT)"
fi
pt_case fixture/project grace --tag uat --create-access-level 0
if [[ $RC -ne 0 && "$OUT" == *'Emma-only'* && -z "$CALLS" && -z "$PT_GETPAT_VAL" ]]; then
  pass 'B2 non-emma (grace) refused'
else
  fail "B2 (rc=$RC getpat=[$PT_GETPAT_VAL] calls=[$CALLS] out=$OUT)"
fi

print "\nPart B2 — Emma-only refusal at full-CLI entry precedes credential loading"

shim_dir="$TMPROOT/shim"; mkdir -p "$shim_dir"
loader_marker="$TMPROOT/loader.marker"
transport_marker="$TMPROOT/transport.marker"
zsh_bin="$(command -v zsh)"
cat > "$shim_dir/security" <<SHIM
#!$zsh_bin
print -r -- called >> "$loader_marker"
print -r -- 'glpat-offline-secret'
SHIM
cat > "$shim_dir/curl" <<SHIM
#!$zsh_bin
print -r -- called >> "$transport_marker"
exit 22
SHIM
chmod +x "$shim_dir/security" "$shim_dir/curl"
run_pt_cli() { # args...
  rm -f "$loader_marker" "$transport_marker"
  RC=0
  CLI_OUT=$(env -i PATH="$shim_dir:$PATH" HOME="$TMPROOT" ZDOTDIR="${ZDOTDIR:-$TMPROOT}" TMPDIR="$TMPROOT" \
    OELITE_VALIDATE_PATS=true "$zsh_bin" "$WRAPPER" protected-tags-set "$@" 2>&1) || RC=$?
}
run_pt_cli fixture/project ethan --tag uat --create-access-level 0
if [[ $RC -ne 0 && "$CLI_OUT" == *'Emma-only'* && ! -e "$loader_marker" && ! -e "$transport_marker" && "$CLI_OUT" != *'glpat-offline-secret'* ]]; then
  pass 'B3 CLI non-emma refusal: no Keychain access, no network, no token echo'
else
  fail "B3 (rc=$RC loader=$([[ -e $loader_marker ]] && echo yes || echo no) transport=$([[ -e $transport_marker ]] && echo yes || echo no) out=$CLI_OUT)"
fi
# Positive control: an emma caller with a valid shape DOES reach the credential
# loader / transport (proving the B3 markers would have fired otherwise).
run_pt_cli fixture/project emma --tag uat --create-access-level 0
if [[ -e "$loader_marker" || -e "$transport_marker" ]]; then
  pass 'B4 positive control: emma caller reaches credential loading/transport'
else
  fail "B4 positive control did not reach the loader/transport (rc=$RC)"
fi

print "\nPart C — read-only listing (value-free, fail-closed)"

pt_prepare; set_get1 "$(tags_json uat 0 main 0 'v1.*' 30)"
pt_list_run fixture/project emma
if [[ $RC -eq 0 && "$OUT" == *'Protected tags:       3'* &&
      "$OUT" == *'uat '* && "$OUT" == *'No one (0)'* &&
      "$OUT" == *'Developers (30)'* && "$OUT" != *"$PT_TOKEN"* && "$OUT" != *"$PT_MARKER"* ]]; then
  pass 'C1 listing renders name + create-access label, no token/raw body'
else
  fail "C1 (rc=$RC out=$OUT)"
fi
pt_prepare; set_get1 '[]'
pt_list_run fixture/project
if [[ $RC -eq 0 && "$OUT" == *'No protected tags found.'* && "$PT_GETPAT_VAL" == called ]]; then
  pass 'C2 empty listing defaults to emma and reports the empty state'
else
  fail "C2 (rc=$RC getpat=[$PT_GETPAT_VAL] out=$OUT)"
fi
for bad in '{"name":"uat"}' 'null' 'not-json' '["uat"]'; do
  pt_prepare; set_get1 "$bad"
  pt_list_run fixture/project emma
  if [[ $RC -ne 0 && "$OUT" == *'malformed'* && "$OUT" != *'Protected tags:'* ]]; then
    pass "C3 malformed listing fails closed with no partial table (${(qq)bad})"
  else
    fail "C3 (${(qq)bad}) rc=$RC out=$OUT"
  fi
done
pt_prepare; set_get1 '[{"name":"uat","create_access_levels":[{"access_level":"0"}]}]'
pt_list_run fixture/project emma
if [[ $RC -ne 0 && "$OUT" == *'malformed or ambiguous'* ]]; then
  pass 'C4 non-integer access level fails closed'
else
  fail "C4 (rc=$RC out=$OUT)"
fi
pt_prepare; set_get1 '[]' 403
pt_list_run fixture/project emma
if [[ $RC -ne 0 && "$OUT" == *'HTTP 403'* ]]; then
  pass 'C5 listing entitlement failure reports the HTTP status and exits nonzero'
else
  fail "C5 (rc=$RC out=$OUT)"
fi

print "\nPart D — protected-tags-set behaviour"

pt_prepare; set_get1 "$(tags_json uat 0)"
pt_run fixture/project emma --tag uat --create-access-level 0
if [[ $RC -eq 0 && -z "$WRITES" && "$OUT" == *'already protected'* ]]; then
  pass 'D1 same level => verified no-op, no write'
else
  fail "D1 (rc=$RC writes=[$WRITES] out=$OUT)"
fi

pt_prepare; set_get1 "$(tags_json uat 40)"
pt_run fixture/project emma --tag uat --create-access-level 0
if [[ $RC -ne 0 && -z "$WRITES" && "$OUT" == *'already protected'* && "$OUT" == *'level(s) 40'* && "$OUT" == *'explicitly authorized action'* ]]; then
  pass 'D2 different level => refused without rewriting the rule'
else
  fail "D2 (rc=$RC writes=[$WRITES] out=$OUT)"
fi

pt_prepare; set_get1 '[]'; set_get2 "$(tags_json uat 0)"; set_post 201
pt_run fixture/project emma --tag uat --create-access-level 0
if [[ $RC -eq 0 &&
      "$PT_WRITE_EP_VAL" == '/projects/fixture%2Fproject/protected_tags' &&
      "$PT_WRITE_PL_VAL" == '{"name":"uat","create_access_level":0}' &&
      "$CALL_SEQ" == 'GET:/projects/fixture%2Fproject/protected_tags?per_page=100&page=1 POST:/projects/fixture%2Fproject/protected_tags GET:/projects/fixture%2Fproject/protected_tags?per_page=100&page=1' &&
      "$OUT" == *'[READBACK] tag=uat create_access_level=0 (No one) (verified)'* &&
      "$OUT" == *'[OK]'* ]]; then
  pass 'D3 write shape + independent read-back confirmation'
else
  fail "D3 (rc=$RC ep=$PT_WRITE_EP_VAL payload=$PT_WRITE_PL_VAL seq=[$CALL_SEQ] out=$OUT)"
fi

pt_prepare; set_post 200; set_get2 "$(tags_json main 40)"
pt_run fixture/project emma --tag main --create-access-level 40
if [[ $RC -eq 0 && "$PT_WRITE_PL_VAL" == '{"name":"main","create_access_level":40}' && "$OUT" == *'Maintainer (40)'* ]]; then
  pass 'D4 HTTP 200 is accepted as write-attempted and verified by read-back'
else
  fail "D4 (rc=$RC payload=$PT_WRITE_PL_VAL out=$OUT)"
fi

pt_prepare; set_post 409
pt_run fixture/project emma --tag uat --create-access-level 0
if [[ $RC -ne 0 && "$OUT" == *'HTTP 409'* && "$OUT" == *'NOT verified'* && "$OUT" != *'[OK]'* ]]; then
  pass 'D5 POST failure fails closed with no success claim'
else
  fail "D5 (rc=$RC out=$OUT)"
fi

pt_prepare; set_get1 '[]'; set_get2 '[]'
pt_run fixture/project emma --tag uat --create-access-level 0
if [[ $RC -ne 0 && "$OUT" == *'read-back mismatch'* && "$OUT" == *'absent'* && "$OUT" != *'[OK]'* ]]; then
  pass 'D6 read-back absence is a mismatch, not a success claim'
else
  fail "D6 (rc=$RC out=$OUT)"
fi

pt_prepare; set_get1 '{"nope":true}'
pt_run fixture/project emma --tag uat --create-access-level 0
if [[ $RC -ne 0 && -z "$WRITES" && "$OUT" == *'fail closed'* ]]; then
  pass 'D7 malformed preflight refuses before any write'
else
  fail "D7 (rc=$RC writes=[$WRITES] out=$OUT)"
fi

pt_prepare; set_get1 '[]'; set_get2 '{"nope":true}'
pt_run fixture/project emma --tag uat --create-access-level 0
if [[ $RC -ne 0 && "$OUT" == *'read-back'* && "$OUT" != *'[OK]'* ]]; then
  pass 'D8 malformed read-back fails closed'
else
  fail "D8 (rc=$RC out=$OUT)"
fi

pt_prepare; set_get1 '[]' 403
pt_run fixture/project emma --tag uat --create-access-level 0
if [[ $RC -ne 0 && -z "$WRITES" && "$OUT" == *'fail closed'* ]]; then
  pass 'D9 preflight entitlement failure refuses before any write'
else
  fail "D9 (rc=$RC writes=[$WRITES] out=$OUT)"
fi

print "\nPart E — credential and raw-response hygiene"

pt_prepare; set_get1 '[]'; set_get2 "$(tags_json uat 0)"
pt_run fixture/project emma --tag uat --create-access-level 0
if [[ "$OUT" != *"$PT_TOKEN"* && "$OUT" != *"$PT_MARKER"* ]]; then
  pass 'E1 success path echoes neither the PAT nor the raw API body'
else
  fail "E1 token/raw body leaked: $OUT"
fi

print "\nPart F — pagination (X-Next-Page walk, fail-closed bounds, no local leaks)"

# The single-page double above answers exactly two calls in sequence, which
# cannot express a page walk. Part F redefines the transport to be
# page-addressed:
#   <pages>/page<N>.body  — the JSON array GitLab returns for page N
#   <pages>/page<N>.next  — the X-Next-Page value (file absent => no header)
# A successful POST appends the created entry to <pages>/added.json, which
# api_get merges into the LAST page, so a read-back observes the write the way
# GitLab would (a static fixture could never verify a write).
PT_PAGES_DIR="$TMPROOT/pages"

api_get() {
  print -r -- "GET:$1" >> "$PT_CALL_LOG"
  local page
  page=$(printf '%s' "$1" | python3 -c 'import sys, urllib.parse as u
print((u.parse_qs(u.urlsplit(sys.stdin.read().strip()).query).get("page") or ["1"])[0])') || page=1
  _API_HEADERS=""
  local body_file="$PT_PAGES_DIR/page$page.body"
  local next_file="$PT_PAGES_DIR/page$page.next"
  if [[ ! -f "$body_file" ]]; then
    _API_STATUS=404
    _API_RESPONSE='{"message":"404 Not Found"}'
    return 0
  fi
  _API_STATUS=200
  _API_RESPONSE="$(<"$body_file")"
  if [[ -f "$next_file" ]]; then
    _API_HEADERS="x-next-page: $(<"$next_file")"
  fi
  if [[ ! -f "$next_file" && -f "$PT_PAGES_DIR/added.json" ]]; then
    _API_RESPONSE=$(python3 - "$_API_RESPONSE" "$(<"$PT_PAGES_DIR/added.json")" <<'PYADD'
import json, sys
page = json.loads(sys.argv[1])
added = json.loads(sys.argv[2])
if not isinstance(page, list) or not isinstance(added, list):
    sys.exit(1)
print(json.dumps(page + added))
PYADD
    ) || { _API_STATUS=500; _API_RESPONSE='[]'; }
  fi
  return 0
}

api_post() {
  print -r -- "POST:$1" >> "$PT_CALL_LOG"
  print -r -- "$1" > "$PT_POST_ENDPOINT"
  print -r -- "${3:-}" > "$PT_POST_PAYLOAD"
  _API_STATUS="$(<"$PT_POST_STATUS")"
  _API_RESPONSE="$PT_MARKER"
  _API_HEADERS=""
  if [[ "$_API_STATUS" == 2* ]]; then
    python3 - "${3:-}" "$PT_PAGES_DIR/added.json" <<'PYPOST' || true
import json, sys
payload = json.loads(sys.argv[1])
labels = {0: "No one", 30: "Developers", 40: "Maintainers"}
entry = {
    "name": payload["name"],
    "create_access_levels": [{
        "access_level": payload["create_access_level"],
        "access_level_description": labels.get(payload["create_access_level"], "Unknown"),
    }],
}
try:
    with open(sys.argv[2]) as handle:
        entries = json.load(handle)
except Exception:
    entries = []
entries.append(entry)
with open(sys.argv[2], "w") as handle:
    json.dump(entries, handle)
PYPOST
  fi
  return 0
}

pt_pages_reset() {
  rm -rf "$PT_PAGES_DIR"; mkdir -p "$PT_PAGES_DIR"
  : > "$PT_CALL_LOG"; : > "$PT_GETPAT_LOG"
  rm -f "$PT_POST_ENDPOINT" "$PT_POST_PAYLOAD"
  set_post 201
}

pt_page() { # <n> <body> [next-page]
  print -r -- "$2" > "$PT_PAGES_DIR/page$1.body"
  if [[ -n "${3:-}" ]]; then
    print -r -- "$3" > "$PT_PAGES_DIR/page$1.next"
  else
    rm -f "$PT_PAGES_DIR/page$1.next"
  fi
}

big_tags_json() { # <count> -> JSON array of <count> protected-tag entries
  python3 - "$1" <<'PYBIG'
import json, sys
count = int(sys.argv[1])
print(json.dumps([
    {"name": "tag%03d" % index,
     "create_access_levels": [{"access_level": 0, "access_level_description": "No one"}]}
    for index in range(count)
]))
PYBIG
}

# The #306 HOLD finding: with typeset_silent unset, a `local` declared INSIDE
# the page loop re-prints already-set params on every iteration after the
# first. That text landed in the captured listing/read-back channels and made
# protected-tags-set read a false "already protected" state (refused write).
# Every Part F capture is asserted free of it.
expect_no_local_leak() { # label
  local leaked=''
  local token
  for token in 'next_page=' 'page_count=' 'page_rc='; do
    [[ "$OUT" == *"$token"* ]] && leaked="$leaked $token"
  done
  if [[ -z "$leaked" ]]; then
    pass "$1"
  else
    fail "$1 leaked zsh local output:$leaked (out=$OUT)"
  fi
}

# F1 — two-page listing follows X-Next-Page and merges both pages.
pt_pages_reset
pt_page 1 "$(tags_json uat 0 main 0)" 2
pt_page 2 "$(tags_json develop 0)"
pt_list_run fixture/project emma
if [[ $RC -eq 0 && "$OUT" == *'Protected tags:       3'* &&
      "$OUT" == *'uat '* && "$OUT" == *'main '* && "$OUT" == *'develop '* &&
      "$CALLS" == *'page=1'* && "$CALLS" == *'page=2'* ]]; then
  pass 'F1 two-page listing follows X-Next-Page and merges both pages'
else
  fail "F1 (rc=$RC calls=[$CALLS] out=$OUT)"
fi
expect_no_local_leak 'F1 no next_page=/page_count= leak in the merged listing'

# F2 — a full page with NO X-Next-Page is ambiguous, never a last page.
pt_pages_reset
pt_page 1 "$(big_tags_json 100)"
pt_list_run fixture/project emma
if [[ $RC -ne 0 && "$OUT" == *'GitLab returned no X-Next-Page'* && "$OUT" != *'Protected tags:'* ]]; then
  pass 'F2 full page without X-Next-Page is refused with no partial table'
else
  fail "F2 (rc=$RC out=$OUT)"
fi
expect_no_local_leak 'F2 no local leak on the full-page refusal'

# F3 — the 10-page bound refuses an 11th page instead of truncating.
pt_pages_reset
for n in {1..10}; do pt_page "$n" "$(big_tags_json 100)" "$(( n + 1 ))"; done
pt_list_run fixture/project emma
if [[ $RC -ne 0 && "$OUT" == *'exceeded 10 pages'* && "$OUT" != *'Protected tags:'* ]]; then
  pass 'F3 11th page refused at the 10-page bound (no truncated table)'
else
  fail "F3 (rc=$RC out=$OUT)"
fi
expect_no_local_leak 'F3 no local leak on the page-bound refusal'

# F4 — a malformed X-Next-Page is refused, not trusted.
for bad_next in 'abc' '-1' '2.5' '0x2'; do
  pt_pages_reset
  pt_page 1 "$(tags_json uat 0)" "$bad_next"
  pt_list_run fixture/project emma
  if [[ $RC -ne 0 && "$OUT" == *'malformed X-Next-Page'* && "$OUT" != *'Protected tags:'* ]]; then
    pass "F4 malformed X-Next-Page '${(qq)bad_next}' refused"
  else
    fail "F4 '${(qq)bad_next}' (rc=$RC out=$OUT)"
  fi
done
pt_pages_reset
pt_page 1 "$(tags_json uat 0)" 'abc'
pt_list_run fixture/project emma
expect_no_local_leak 'F4 no local leak on the malformed-pagination refusal'

# F5 — preflight must SEE a tag that exists only on page 2.
# Same level => verified no-op, no write (the leaked-local bug produced a false
# 'already protected with level(s) next_page=…' refusal here instead).
pt_pages_reset
pt_page 1 "$(tags_json main 0)" 2
pt_page 2 "$(tags_json uat 0)"
pt_run fixture/project emma --tag uat --create-access-level 0
if [[ $RC -eq 0 && -z "$WRITES" && "$OUT" == *"already protected with create access No one (0)"* &&
      "$OUT" == *'no write needed'* && "$OUT" != *'level(s)'* ]]; then
  pass 'F5 page-2 tag detected on preflight => verified no-op, no write'
else
  fail "F5 (rc=$RC writes=[$WRITES] out=$OUT)"
fi
expect_no_local_leak 'F5 no local leak in the page-2 preflight no-op'

# F5b — page-2 tag with a DIFFERENT level is refused without a write.
pt_pages_reset
pt_page 1 "$(tags_json main 0)" 2
pt_page 2 "$(tags_json uat 40)"
pt_run fixture/project emma --tag uat --create-access-level 0
if [[ $RC -ne 0 && -z "$WRITES" && "$OUT" == *'level(s) 40'* && "$OUT" == *'explicitly authorized action'* ]]; then
  pass 'F5b page-2 tag at another level refused without rewriting the rule'
else
  fail "F5b (rc=$RC writes=[$WRITES] out=$OUT)"
fi
expect_no_local_leak 'F5b no local leak in the page-2 refusal'

# F6 — a tag on NO page proceeds to POST and is verified by a page walk.
pt_pages_reset
pt_page 1 "$(tags_json main 0)" 2
pt_page 2 "$(tags_json develop 0)"
pt_run fixture/project emma --tag uat --create-access-level 0
if [[ $RC -eq 0 && "$PT_WRITE_PL_VAL" == '{"name":"uat","create_access_level":0}' &&
      "$OUT" == *'[READBACK] tag=uat create_access_level=0 (No one) (verified)'* &&
      "$OUT" == *'[OK]'* && "${PT_WRITE_COUNT:-0}" -eq 1 ]]; then
  pass 'F6 absent-on-all-pages tag proceeds to POST and read-back verifies'
else
  fail "F6 (rc=$RC payload=$PT_WRITE_PL_VAL writes=[$WRITES] out=$OUT)"
fi
expect_no_local_leak 'F6 no local leak in the multi-page read-back confirmation'

# F7 — a multi-page preflight read failure still fails closed before any write.
pt_pages_reset
pt_page 1 "$(tags_json main 0)" 2
pt_page 2 '{"nope":true}'
pt_run fixture/project emma --tag uat --create-access-level 0
if [[ $RC -ne 0 && -z "$WRITES" && "$OUT" == *'fail closed'* ]]; then
  pass 'F7 malformed page 2 refuses the preflight before any write'
else
  fail "F7 (rc=$RC writes=[$WRITES] out=$OUT)"
fi
expect_no_local_leak 'F7 no local leak on the multi-page preflight refusal'

print ""
print "Result: $PASS passed, $FAIL failed"
(( FAIL == 0 ))
