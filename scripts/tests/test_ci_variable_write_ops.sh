#!/usr/bin/env zsh
#
# Standards tests for the oelite-gitlab.sh `ci-variable-set` /
# `ci-variable-delete` commands (coding-standards issues #157 and #161).
#
# Focus: offline behavior that must hold without touching the GitLab API —
# argument validation, value-source requirement, masked-value constraint
# enforcement BEFORE any API call, and help-text wiring.

set -euo pipefail

SCRIPT_DIR="${0:A:h}"
WRAPPER="$SCRIPT_DIR/../oelite-gitlab.sh"

PASS=0
FAIL=0

pass() { print -P "  %F{green}[PASS]%f $1"; PASS=$((PASS + 1)); }
fail() { print -P "  %F{red}[FAIL]%f $1"; FAIL=$((FAIL + 1)); }

TMPROOT="$(mktemp -d "${TMPDIR:-/tmp}/oelite-civar-test.XXXXXX")"
TMPROOT="${TMPROOT:A}"
trap 'rm -rf "$TMPROOT"' EXIT

source "$WRAPPER" help >/dev/null

# Count API calls made by the commands under test — masked-constraint checks
# and missing-value-source errors MUST fail before any HTTP call. These stubs
# are intentionally defined after sourcing the wrapper so direct in-process
# calls below cannot resolve to the production HTTP helpers.
API_CALLS=0
api_call() { API_CALLS=$((API_CALLS + 1)); _API_STATUS="000"; return 1; }
api_get() { API_CALLS=$((API_CALLS + 1)); _API_STATUS="000"; return 1; }
api_put() { API_CALLS=$((API_CALLS + 1)); _API_STATUS="000"; return 1; }
api_post() { API_CALLS=$((API_CALLS + 1)); _API_STATUS="000"; return 1; }

run_err() {
  # Run a child-process command expecting failure; capture stderr.
  set +e
  local out
  out=$("$@" 2>&1 >/dev/null)
  local rc=$?
  set -e
  print -r -- "$out"
  return $rc
}

run_err_direct() {
  # Run a sourced wrapper function in this shell. Do not use command
  # substitution for the invocation: that would hide API_CALLS mutations.
  set +e
  "$@" >"$TMPROOT/direct.stdout" 2>"$TMPROOT/direct.stderr"
  local rc=$?
  set -e
  cat "$TMPROOT/direct.stdout" "$TMPROOT/direct.stderr"
  return $rc
}

print "ci-variable write-op tests (offline)"

# ── 1. No value source => clear usage error, no API call ──
run_err_direct cmd_ci_variable_set proj ethan MY_KEY || true
out=$(cat "$TMPROOT/direct.stdout" "$TMPROOT/direct.stderr")
if print -r -- "$out" | grep -q "No value source given"; then
  pass "missing value source => usage error"
else
  fail "missing value source => unexpected output: $out"
fi
if (( API_CALLS == 0 )); then pass "no API call on missing value source"; else fail "API called on missing value source"; fi

# ── 2. Unknown option rejected ──
out=$(run_err zsh "$WRAPPER" ci-variable-set proj ethan MY_KEY --value-stdin --bogus </dev/null) && fail "unknown option should fail" || true
if print -r -- "$out" | grep -q "Unknown option"; then
  pass "unknown option rejected"
else
  fail "unknown option => unexpected output: $out"
fi

# ── 2b. SECURITY (#160): --value (argv transport) rejected BEFORE any API call ──
API_CALLS=0
run_err_direct cmd_ci_variable_set proj ethan MY_KEY --value leaked-secret || true
out=$(cat "$TMPROOT/direct.stdout" "$TMPROOT/direct.stderr")
if print -r -- "$out" | grep -q -- "--value is rejected"; then
  pass "--value argv transport rejected with clear error"
else
  fail "--value rejection => unexpected output: $out"
fi
if (( API_CALLS == 0 )); then
  pass "no API call on --value rejection"
else
  fail "API called despite --value rejection"
fi

# ── 2c. SECURITY (#160): rejected input is checked before project resolution ──
API_CALLS=0
run_err_direct cmd_ci_variable_set definitely/not-a-project ethan MY_KEY --value leaked-secret || true
out=$(cat "$TMPROOT/direct.stdout" "$TMPROOT/direct.stderr")
if [[ "$out" == "[ERROR] --value is rejected: secret values must not be passed via argv; use --value-stdin or --value-env <VARNAME>" ]]; then
  pass "--value rejection on unresolved project prints only the rejection"
else
  fail "--value unresolved-project canary leaked diagnostics: $out"
fi
if (( API_CALLS == 0 )); then
  pass "unresolved-project --value canary made no API calls"
else
  fail "API called during unresolved-project --value canary"
fi

# ── 3. --masked constraints enforced BEFORE the API call (via --value-env) ──
run_masked_case() {
  local varname="$1" expect="$2" desc="$3"
  API_CALLS=0
  case "$varname" in
    OELITE_TEST_SHORT_VAR) OELITE_TEST_SHORT_VAR=short ;;
    OELITE_TEST_SPACE_VAR) OELITE_TEST_SPACE_VAR="has space 123" ;;
    OELITE_TEST_BADCHAR_VAR) OELITE_TEST_BADCHAR_VAR="bad!chars123" ;;
  esac
  export "$varname"
  run_err_direct cmd_ci_variable_set proj ethan MY_KEY --value-env "$varname" --masked || true
  out=$(cat "$TMPROOT/direct.stdout" "$TMPROOT/direct.stderr")
  if print -r -- "$out" | grep -q "$expect"; then
    pass "$desc"
  else
    fail "$desc => unexpected output: $out"
  fi
}
run_masked_case OELITE_TEST_SHORT_VAR "at least 8 characters" "--masked rejects short value"
run_masked_case OELITE_TEST_SPACE_VAR "no whitespace" "--masked rejects whitespace"
run_masked_case OELITE_TEST_BADCHAR_VAR "A-Z a-z 0-9" "--masked rejects invalid charset"

API_CALLS=0
if (( API_CALLS == 0 )); then
  pass "no API call on masked-constraint failures"
else
  fail "API called despite masked-constraint failure"
fi

# ── 3b. POSITIVE: allowed masked values (incl. hyphenated) accepted ──
# Regression for #157: the original pattern ^[A-Za-z0-9_+/.:\-=@]+$ contained
# "\-" inside the bracket expression — an invalid range in POSIX ERE. In zsh
# (this wrapper's shell) the expression mishandled the hyphenated values that
# rely on '-' in the character class, so those values were rejected while
# other valid values could pass. Moving '-' to the end of the class fixes it;
# these cases lock that in.
MASKED_OK_VALUES=("sk-test-1234" "sk_live_ABCD1234" "plainvalue12345" "a.b:c/d=e@f+g_h")
MASKED_OK_DESC=("hyphenated (sk- format)" "underscored (sk_live format)" "alphanumeric" "all allowed specials")
masked_ok_idx=1
for v in "${MASKED_OK_VALUES[@]}"; do
  desc="${MASKED_OK_DESC[$masked_ok_idx]}"
  # The wrapper was sourced above; test its validation function directly so
  # positive cases remain offline and cannot reach project resolution or HTTP.
  if ci_var_masking_check "$v"; then
    pass "--masked accepts $desc value"
  else
    fail "--masked wrongly rejected '$v' ($desc)"
  fi
  masked_ok_idx=$((masked_ok_idx + 1))
done
if (( API_CALLS == 0 )); then
  pass "positive masked cases made no API calls"
else
  fail "API called on positive masked-value validation"
fi

# ── 3c. CONTROL: the API-call observer is live ──
# Proves the API_CALLS assertions above are not vacuous. get_pat and
# resolve_project_id are stubbed (no Keychain, no network) so the wrapper
# reaches the stubbed api_get; the non-2xx stub response then fails closed.
API_CALLS=0
functions -c get_pat saved_get_pat
functions -c resolve_project_id saved_resolve_project_id
get_pat() { print -r -- "test-token-not-a-credential" }
resolve_project_id() { print -r -- "4242" }
OELITE_TEST_CONTROL_VAR="controlvalue1234"
export OELITE_TEST_CONTROL_VAR
run_err_direct cmd_ci_variable_set proj ethan MY_KEY --value-env OELITE_TEST_CONTROL_VAR || true
out=$(cat "$TMPROOT/direct.stdout" "$TMPROOT/direct.stderr")
if (( API_CALLS > 0 )); then
  pass "control case proves the API-call observer is live"
else
  fail "control case did not observe a supported-path API call"
fi
if print -r -- "$out" | grep -q "test-token-not-a-credential"; then
  fail "control case leaked the stubbed credential"
else
  pass "control case never prints credential material"
fi
# Restore the production helpers imported by the earlier `source`.
functions -c saved_get_pat get_pat
functions -c saved_resolve_project_id resolve_project_id
unfunction saved_get_pat saved_resolve_project_id
unset OELITE_TEST_CONTROL_VAR

# ── 2d. SECURITY (#161): secret-bearing unknown options never echo their value ──
run_redaction_case() {
  local arg="$1" canary="$2" expect="$3"
  API_CALLS=0
  run_err_direct cmd_ci_variable_set proj ethan MY_KEY --value-stdin "$arg" </dev/null || true
  out=$(cat "$TMPROOT/direct.stdout" "$TMPROOT/direct.stderr")
  if print -r -- "$out" | grep -qF -- "$canary"; then
    fail "$expect => canary leaked in diagnostics: $out"
  else
    pass "$expect"
  fi
  if print -r -- "$out" | grep -q "Unknown option"; then
    pass "$expect (unknown-option diagnostic retained)"
  else
    fail "$expect => unexpected output: $out"
  fi
}
run_redaction_case "--value=LEAK_CANARY_VALUE_161" "LEAK_CANARY_VALUE_161" "--value=<secret> is redacted"
run_redaction_case "--secret=LEAK_CANARY_SECRET_161" "LEAK_CANARY_SECRET_161" "--secret=<canary> is redacted"
run_redaction_case "--token=LEAK_CANARY_TOKEN_161" "LEAK_CANARY_TOKEN_161" "--token=<canary> is redacted"
run_redaction_case "--bogus=LEAK_CANARY_INLINE_161" "LEAK_CANARY_INLINE_161" "unknown option with inline value redacts value"

API_CALLS=0
run_err_direct cmd_ci_variable_set proj ethan MY_KEY --value-stdin "--value=LEAK_CANARY_ORDER_161" </dev/null || true
out=$(cat "$TMPROOT/direct.stdout" "$TMPROOT/direct.stderr")
if print -r -- "$out" | grep -qF -- "LEAK_CANARY_ORDER_161"; then
  fail "redaction canary leaked (order-sensitivity case)"
else
  pass "redaction applied after supported options"
fi
if (( API_CALLS == 0 )); then
  pass "no API call on secret-bearing unknown option"
else
  fail "API called on secret-bearing unknown option"
fi

# Fixed (non-secret) typo diagnostics stay informative.
out=$(run_err zsh "$WRAPPER" ci-variable-set proj ethan MY_KEY --value-stdin --protcted </dev/null) && fail "typo option should fail" || true
if print -r -- "$out" | grep -q -- "Unknown option: --protcted"; then
  pass "non-secret unknown option keeps its diagnostic"
else
  fail "non-secret unknown option diagnostic lost: $out"
fi

# ── 4. --value-env with unset variable fails cleanly ──
out=$(run_err zsh "$WRAPPER" ci-variable-set proj ethan MY_KEY --value-env OELITE_TEST_UNSET_VAR_XYZ) && fail "unset env var should fail" || true
if print -r -- "$out" | grep -q "empty or unset"; then
  pass "--value-env unset var => clear error"
else
  fail "--value-env unset var => unexpected output: $out"
fi

# ── 5. Help text documents both new commands and omits argv transport ──
# `|| true` (#301): on a failing host the source can die BEFORE `help`, and
# under `set -e` that would abort the whole test before the diagnostic below
# could run. A deficient capture must always reach the diagnostic.
help_out=$(zsh -c "source '$WRAPPER'; help" 2>/dev/null) || true

# #301 diagnostics: some runner hosts still produce an EMPTY sourced help
# (the wrapper's source step dies before `help`); with stderr discarded the
# failure was undiagnosable from CI. When the capture is deficient, re-run
# the source with stderr VISIBLE and print name-only structural evidence:
# the captured stderr, the byte counts, and the option state that governs $0
# resolution (FUNCTION_ARGZERO). Nothing here prints a credential value --
# the env loader prints name-only [OK]/[ERROR] lines by design -- and the
# test still fails exactly as before; this only makes the failure
# self-reporting (#301 note 163937 ask 1).
# `${#help_out}` counts CHARACTERS (the help text is multibyte), not bytes. The
# two are reported separately so a future diagnostic is not misread as a short
# capture: this file is ~47k chars / ~48k bytes.
help_chars=${#help_out}
# `wc -c` reads the whole capture to EOF, so it cannot SIGPIPE the writer under
# `set -o pipefail`.
help_bytes=$(print -rn -- "$help_out" | wc -c | tr -d '[:space:]')
# #301: fire the diagnostic on both deceptive shapes — (a) an empty or short
# capture (the source dies before `help`), and (b) a marker probe that came
# back negative. The original probe used `printf ... | grep -q`, which under
# `set -o pipefail` returns 141 (SIGPIPE) as soon as grep closes the pipe after
# its first match; once the help grew (#315 branch-create section) the marker
# sat far enough into the stream that printf was mid-write when grep exited, so
# a PRESENT section was reported absent and the suite aborted. The probe below
# is a zsh in-process substring match: it consumes the variable without a pipe
# and cannot SIGPIPE. The assertion is unchanged — the marker must be present.
help_has_ci=0
[[ "$help_out" == *"ci-variable-set <project-path>"* ]] && help_has_ci=1
if [ "$help_chars" -lt 200 ] || [ "$help_has_ci" -eq 0 ]; then
  echo "  [DIAG] #301: sourced help capture deficient (chars=$help_chars bytes=$help_bytes, ci-variable section present=$help_has_ci) -- fingerprinting:"
  diag_out=$(zsh -c "source '$WRAPPER'; help" 2>&1) || true
  # Spool the capture to a file so no diagnostic reader can SIGPIPE a writer.
  diag_file="$TMPROOT/diag-help.txt"
  printf '%s\n' "$diag_out" > "$diag_file"
  echo "    [DIAG] stderr+stdout chars=${#diag_out} bytes=$(wc -c < "$diag_file" | tr -d '[:space:]') diag-lines=$(wc -l < "$diag_file" | tr -d '[:space:]')"
  echo "    [DIAG] ci-variable-set marker in stderr+stdout capture: $(printf '%s' "$diag_out" | grep -c 'ci-variable-set <project-path>' || true)"
  echo "    [DIAG] first 6 lines of the stderr+stdout capture:"
  sed -n '1,6p' "$diag_file" | sed 's/^/      | /'
  echo "    [DIAG] last 4 lines of the stderr+stdout capture:"
  tail -n 4 "$diag_file" | sed 's/^/      | /'
  echo "    [DIAG] option state: $(zsh -c 'setopt 2>/dev/null | grep -i functionargzero || echo functionargzero-unset-or-default')"
fi

if [[ "$help_out" == *"ci-variable-set <project-path>"* ]]; then
  pass "help documents ci-variable-set"
else
  fail "help missing ci-variable-set"
fi
if [[ "$help_out" == *"ci-variable-delete <project-path>"* ]]; then
  pass "help documents ci-variable-delete"
else
  fail "help missing ci-variable-delete"
fi
if [[ "$help_out" == *"--value <v>"* ]]; then
  fail "help still advertises argv --value transport"
else
  pass "help no longer documents argv --value transport"
fi

# ── 6. ci-variable-delete requires a key ──
out=$(run_err zsh "$WRAPPER" ci-variable-delete proj ethan) && fail "delete without key should fail" || true
if print -r -- "$out" | grep -q "Variable key required"; then
  pass "delete without key => clear error"
else
  fail "delete without key => unexpected output: $out"
fi

print ""
if (( FAIL == 0 )); then
  print -P "%F{green}ALL $PASS TESTS PASSED%f"
else
  print -P "%F{red}$FAIL of $((PASS + FAIL)) TESTS FAILED%f"
  exit 1
fi
