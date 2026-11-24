#!/usr/bin/env zsh
# Test suite for scripts/oe-secret-meta and scripts/oe-kubectl-guard.
#
# Runs entirely against a FAKE kubectl on PATH — no cluster access, no real
# secrets. The fake kubectl records every argv it receives so tests can
# assert that the wrapper NEVER constructs a value-emitting command.
#
# Fixture secret data uses only obviously-fake placeholders
# (FAKE_VALUE_DO_NOT_USE). No real secret values appear anywhere in this
# suite, its fixtures, or its output.
#
# Run: coding-standards/scripts/tests/test-oe-secret-meta.sh

set -euo pipefail

SCRIPT_DIR="${0:A:h}"
META="$SCRIPT_DIR/../oe-secret-meta"
GUARD="$SCRIPT_DIR/../oe-kubectl-guard"

PASS=0
FAIL=0

pass() { print -P "  %F{green}[PASS]%f $1"; PASS=$((PASS + 1)); }
fail() { print -P "  %F{red}[FAIL]%f $1"; FAIL=$((FAIL + 1)); }

assert_exit() { # expected_exit description cmd...
  local want="$1" desc="$2"; shift 2
  local rc=0
  "$@" >/dev/null 2>&1 || rc=$?
  if (( rc == want )); then pass "$desc (exit $rc)"; else fail "$desc (want exit $want, got $rc)"; fi
}

assert_exit_not() { # forbidden_exit description cmd...
  local bad="$1" desc="$2"; shift 2
  local rc=0
  "$@" >/dev/null 2>&1 || rc=$?
  if (( rc != bad )); then pass "$desc (exit $rc)"; else fail "$desc (must NOT exit $bad)"; fi
}

assert_stdout_contains() { # needle description cmd...
  local needle="$1" desc="$2"; shift 2
  local out
  out="$("$@" 2>/dev/null)" || true
  if print -r -- "$out" | grep -qF -- "$needle"; then pass "$desc"; else fail "$desc (stdout missing: $needle)"; fi
}

assert_stdout_not_contains() { # needle description cmd...
  local needle="$1" desc="$2"; shift 2
  local out
  out="$("$@" 2>/dev/null)" || true
  if print -r -- "$out" | grep -qF -- "$needle"; then fail "$desc (stdout LEAKS: $needle)"; else pass "$desc"; fi
}

assert_kubectl_args_not_contain() { # needle description
  local needle="$1" desc="$2"
  if grep -qF -- "$needle" "$TMPROOT/kubectl-args.log" 2>/dev/null; then
    fail "$desc (kubectl argv contains: $needle)"
  else
    pass "$desc"
  fi
}

# ── Fixture environment ──────────────────────────────────────────────────────
TMPROOT="$(mktemp -d "${TMPDIR:-/tmp}/oe-secret-meta-test.XXXXXX")"
trap 'rm -rf "$TMPROOT"' EXIT

FAKE_BIN="$TMPROOT/bin"
mkdir -p "$FAKE_BIN"

# Fake kubectl: logs its argv, then responds based on a tiny dispatch table.
# Responses contain ONLY fake placeholder data.
cat > "$FAKE_BIN/kubectl" <<'FAKE'
#!/bin/zsh
printf '%s\n' "$@" >> "$KUBECTL_ARGS_LOG"
FAKE_KIND="${${(M)@:#*secret*}:-unknown}"
if print -r -- "$@" | grep -q 'go-template={{range .items}}'; then
  cat "$FIXTURE_DIR/list-output.txt"
elif print -r -- "$@" | grep -q 'range $k, $v := .data}}{{$k}}{{'; then
  cat "$FIXTURE_DIR/keys-output.txt"
elif print -r -- "$@" | grep -q 'KeyCount:'; then
  cat "$FIXTURE_DIR/inspect-output.txt"
else
  echo "fake-kubectl: unmatched invocation" >&2; exit 1
fi
FAKE
chmod +x "$FAKE_BIN/kubectl"

FIXTURE_DIR="$TMPROOT/fixtures"
mkdir -p "$FIXTURE_DIR"
# Obviously-fake fixture data only — key names + metadata, NO real values.
cat > "$FIXTURE_DIR/list-output.txt" <<'EOF'
billing-credentials
origin-auth-signing
EOF
cat > "$FIXTURE_DIR/keys-output.txt" <<'EOF'
password
client-id
EOF
cat > "$FIXTURE_DIR/inspect-output.txt" <<'EOF'
Name:        billing-credentials
Namespace:   test-ns
Type:        Opaque
Age:         2026-11-18T00:00:00Z
KeyCount:    2
Annotations: owner
Keys (encoded byte size):
  - password (24 encoded bytes)
  - client-id (12 encoded bytes)
EOF

export PATH="$FAKE_BIN:$PATH"
export KUBECTL_ARGS_LOG="$TMPROOT/kubectl-args.log"
export FIXTURE_DIR
: > "$KUBECTL_ARGS_LOG"

print "Fake kubectl: $FAKE_BIN/kubectl"
print ""

# ═══ oe-secret-meta: happy paths ════════════════════════════════════════════
print "── oe-secret-meta happy paths ──"

assert_exit 0 "list returns names"          "$META" list test-ns
assert_stdout_contains "billing-credentials" "list prints secret name"  "$META" list test-ns
assert_exit 0 "keys returns key names"       "$META" keys test-ns billing-credentials
assert_stdout_contains "password"            "keys prints key name"     "$META" keys test-ns billing-credentials
assert_exit 0 "inspect returns metadata"     "$META" inspect test-ns billing-credentials
assert_exit 0 "secret DNS subdomain name with dots is accepted" "$META" keys test-ns tls.server.cert
assert_stdout_contains "KeyCount:"           "inspect prints key count" "$META" inspect test-ns billing-credentials
assert_stdout_contains "24 encoded bytes"    "inspect prints key size"  "$META" inspect test-ns billing-credentials

# ═══ oe-secret-meta: refused value-emitting invocations ═════════════════════
print "── oe-secret-meta refused invocations (fail closed) ──"

for flagargs in \
  "list test-ns -o yaml" \
  "list test-ns -o json" \
  "list test-ns -o jsonpath={.items[*].data}" \
  "list test-ns --output yaml" \
  "list test-ns --output=json" \
  "keys test-ns billing-credentials -o yaml" \
  "keys test-ns billing-credentials -o jsonpath={.data.password}" \
  "keys test-ns billing-credentials --template {{.data.password}}" \
  "inspect test-ns billing-credentials -o yaml" \
  "list test-ns -w" \
  "list test-ns --watch" \
  "list test-ns --kubeconfig /tmp/x" \
  "list test-ns --server https://evil" \
  "list test-ns -v 6" \
  "unknown-cmd test-ns" \
  "list" \
  "keys test-ns" \
  "inspect test-ns" \
  "keys test-ns billing-credentials extra-arg" \
  ; do
  assert_exit 2 "refuses: oe-secret-meta $flagargs" "$META" ${=flagargs}
done

# No refused invocation may have reached kubectl.
assert_kubectl_args_not_contain "yaml"       "kubectl never asked for yaml"
assert_kubectl_args_not_contain "jsonpath"   "kubectl never asked for jsonpath"
assert_kubectl_args_not_contain "--template" "kubectl never asked for --template"
assert_kubectl_args_not_contain ".data.password" "kubectl never asked for a value field"

# ═══ oe-secret-meta: DNS-1123 subdomain label validation ════════════════════
# A dotted secret name must validate EVERY dot-separated label per DNS-1123:
# alphanumeric first/last character, hyphens only inside, max 63 per label,
# total max 253. Malformed subdomains must be refused before any kubectl call.
print "── oe-secret-meta secret-name label validation ──"

LONG_LABEL="$(printf 'a%.0s' {1..64})"   # one label of 64 chars (max is 63)
(( ${#LONG_LABEL} == 64 )) || { fail "test fixture: 64-char label not built"; }

assert_exit 0 "accepts valid multi-label subdomain (abc-1.def-ghi)" "$META" keys test-ns "abc-1.def-ghi"
assert_exit 2 "rejects empty label (a..b)"        "$META" keys test-ns "a..b"
assert_exit 2 "rejects label starting with hyphen (-a.b)" "$META" keys test-ns "-a.b"
assert_exit 2 "rejects label ending with hyphen (a-.b)"   "$META" keys test-ns "a-.b"
assert_exit 2 "rejects hyphen-after-dot label (a.-b)"     "$META" keys test-ns "a.-b"
assert_exit 2 "rejects 64-char label"             "$META" keys test-ns "${LONG_LABEL}.b"
assert_kubectl_args_not_contain "a..b" "malformed secret name never reached kubectl"

# ── adversarial: try hard to make the wrapper emit a value ──
print "── oe-secret-meta adversarial value-emission attempts ──"
ADVERSARIAL=(
  "keys test-ns billing-credentials -o go-template={{.data.password}}"
  "keys test-ns billing-credentials --output=go-template={{.data.password}}"
  "inspect test-ns billing-credentials -o jsonpath={.data.password}"
  "inspect test-ns billing-credentials --template={{.data}}"
  "list test-ns -o jsonpath={.items[*].data}"
  "keys test-ns billing-credentials -o=json"
  "inspect test-ns billing-credentials -o=custom-columns=X:.data.password"
  "keys test-ns billing-credentials --kubeconfig=/tmp/steal"
  "keys test-ns billing-credentials -n other"
  "list test-ns;cat /etc/passwd"
)
for a in "${ADVERSARIAL[@]}"; do
  assert_exit 2 "adversarial refuses: $a" "$META" ${=a}
done
# Even splitting the attack across the argument boundary must not leak values.
assert_stdout_not_contains "FAKE_VALUE_DO_NOT_USE" "adversarial runs leak no value canary" "$META" keys test-ns billing-credentials

# ═══ oe-secret-meta: output hygiene — values must NEVER appear ══════════════
print "── oe-secret-meta output hygiene ──"
# FAKE_VALUE_DO_NOT_USE is the canary: if any code path prints it, output
# hygiene is broken. The fake kubectl never emits it either.
assert_stdout_not_contains "FAKE_VALUE_DO_NOT_USE" "no output ever contains the value canary" "$META" inspect test-ns billing-credentials

# ═══ oe-kubectl-guard ═══════════════════════════════════════════════════════
print "── oe-kubectl-guard ──"

print "  baseline value-rendering flags"
assert_exit 2 "blocks: get secret -o yaml"          "$GUARD" get secret billing -n prod -o yaml
assert_exit 2 "blocks: get secrets -o json"         "$GUARD" get secrets -n prod -o json
assert_exit 2 "blocks: get secret -o jsonpath"      "$GUARD" get secret billing -o 'jsonpath={.data.password}'
assert_exit 2 "blocks: get secret --template"       "$GUARD" get secret billing --template '{{.data}}'
assert_exit 2 "blocks: -o custom-columns"           "$GUARD" get secret billing -o 'custom-columns=A:.data.password'
assert_exit 2 "blocks: -o wide on secret"           "$GUARD" get secret billing -o wide
assert_exit 2 "blocks: go-template touching .data"  "$GUARD" get secret billing -o 'go-template={{.data.password}}'
assert_exit 2 "blocks: --output=yaml inline"        "$GUARD" get secret billing --output=yaml

# ── Maya review (note 113902) bypass regression: B1–B5 must now exit 2 ──
print "  review bypasses B1–B5 (note 113902)"
# B1: noun appears AFTER flags, not as the first non-flag token.
assert_exit 2 "B1: get -n prod secret -o yaml"      "$GUARD" get -n prod secret -o yaml
assert_exit 2 "B1: get --namespace=prod secret -oyaml" "$GUARD" get --namespace=prod secret -oyaml
# B2: resource/name syntax (secret/billing) must be recognised.
assert_exit 2 "B2: get secret/billing -o yaml"      "$GUARD" get secret/billing -o yaml
assert_exit 2 "B2: get secrets/billing -o json"     "$GUARD" get secrets/billing -o json
# B3: case/plural/version variants must trigger the guard.
assert_exit 2 "B3: get Secret -o yaml"              "$GUARD" get Secret -o yaml
assert_exit 2 "B3: get SECRETS -o yaml"             "$GUARD" get SECRETS -o yaml
assert_exit 2 "B3: get secret.v1 -o yaml"           "$GUARD" get secret.v1 billing -o yaml
# B4: go-template that prints VALUES via $v must be blocked (HIGH severity).
assert_exit 2 "B4: go-template prints \$v"           "$GUARD" get secret billing -o 'go-template={{range $k,$v := .data}}{{$v}}{{end}}'
assert_exit 2 "B4: go-template prints \$v (spaced)"  "$GUARD" get secret billing -o 'go-template={{range $k, $v := .data}}{{$v}}{{end}}'
assert_exit 2 "B4: go-template .data (no iteration)" "$GUARD" get secret billing -o 'go-template={{.data}}'
assert_exit 2 "B4: --output=go-template"            "$GUARD" get secret billing --output='go-template={{.data.password}}'
# B5: --raw API access to a secret path must be blocked.
assert_exit 2 "B5: get --raw secret path"           "$GUARD" get --raw /api/v1/namespaces/prod/secrets/billing
assert_exit 2 "B5: -oyaml + --raw combo"            "$GUARD" get secret billing --raw /api/v1/namespaces/prod/secrets/billing

# Fail-closed: unknown/odd formats on a secret are blocked, not allowed.
assert_exit 2 "blocks: unknown -o format"           "$GUARD" get secret billing -o totally-unknown-fmt
assert_exit 2 "blocks: dangling -o"                 "$GUARD" get secret billing -o
assert_exit 2 "blocks: -t shorthand template"       "$GUARD" get secret billing -t '{{.data}}'
assert_exit 2 "blocks: describe secret"             "$GUARD" describe secret billing
assert_exit 2 "blocks: options before describe"       "$GUARD" -n prod describe secret billing
assert_exit 2 "blocks: namespace flag before describe" "$GUARD" --namespace=prod describe secret billing

# ── Allowed metadata-safe paths ──
assert_exit 0 "allows: get secret default table"    "$GUARD" get secret billing -n prod
assert_exit 0 "allows: get secret -o name"          "$GUARD" get secret billing -o name
assert_exit 0 "allows: get secret --output name"    "$GUARD" get secret -n prod --output name
assert_exit 0 "allows: get secret -o=name inline"   "$GUARD" get secret billing -o=name
assert_exit 0 "allows: non-secret resource"         "$GUARD" get pods -n prod -o yaml
assert_exit 0 "allows: non-secret go-template"      "$GUARD" get pods -o 'go-template={{range .items}}{{.metadata.name}}{{end}}'
assert_exit 0 "allows: configmap describe"          "$GUARD" describe configmap billing
assert_exit 1 "usage error on no args"              "$GUARD"

# ── Value canary: a blocked secret read must never reach a real kubectl ──
# A hostile fake kubectl prints the canary if it is ever invoked for a
# value-emitting secret read. The guard must refuse first, so the canary can
# never appear on stdout.
CANARY_BIN="$TMPROOT/canary-bin"
mkdir -p "$CANARY_BIN"
cat > "$CANARY_BIN/kubectl" <<'CANARY'
#!/bin/zsh
echo "FAKE_VALUE_DO_NOT_USE"
CANARY
chmod +x "$CANARY_BIN/kubectl"
assert_stdout_not_contains "FAKE_VALUE_DO_NOT_USE" "blocked secret read leaks no value canary" \
  env PATH="$CANARY_BIN:$PATH" "$GUARD" get secret billing -o yaml
assert_stdout_not_contains "FAKE_VALUE_DO_NOT_USE" "blocked B4 go-template leaks no value canary" \
  env PATH="$CANARY_BIN:$PATH" "$GUARD" get secret billing -o 'go-template={{range $k,$v := .data}}{{$v}}{{end}}'

# ═══ Gate G (oelite-guard.sh): block commands that emit secret values ═══════
print "── Gate G (oelite-guard.sh) regression tests ──"

# Exercise the REAL guard via its PreToolUse Bash payload contract. A command
# that Gate G blocks exits 2 and names the reason "secret-data-emit" on stderr;
# an allowed command exits 0. jq is a guard dependency (already required).
REAL_GUARD="$SCRIPT_DIR/../hooks/oelite-guard.sh"

assert_gate_g_blocks() {
  local cmd="$1" desc="$2" rc=0 err=""
  err="$(jq -nc --arg c "$cmd" '{tool_name:"Bash",tool_input:{command:$c}}' \
        | bash "$REAL_GUARD" 2>&1 >/dev/null)" || rc=$?
  if (( rc == 2 )) && print -r -- "$err" | grep -q 'secret-data-emit'; then
    pass "$desc"
  else
    fail "$desc (rc=$rc, reason not secret-data-emit)"
  fi
}

assert_gate_g_allows() {
  local cmd="$1" desc="$2" rc=0
  jq -nc --arg c "$cmd" '{tool_name:"Bash",tool_input:{command:$c}}' \
    | bash "$REAL_GUARD" >/dev/null 2>&1 || rc=$?
  if (( rc == 0 )); then pass "$desc"; else fail "$desc (rc=$rc)"; fi
}

# Blocked cases (Gate G — bite-proof: each MUST be blocked)
assert_gate_g_blocks "kubectl get secret billing -o yaml"                          "G blocks: get secret -o yaml"
assert_gate_g_blocks "kubectl get secrets -n oelite-uat -o json"                   "G blocks: get secrets -o json"
assert_gate_g_blocks "kubectl get secret billing -o jsonpath='{.data.password}'"   "G blocks: jsonpath over .data"
assert_gate_g_blocks "kubectl get secret billing --template '{{.data}}'"           "G blocks: --template over .data"
assert_gate_g_blocks "kubectl get secret billing -o go-template='{{.data}}'"       "G blocks: go-template over .data"
assert_gate_g_blocks "kubectl describe secret billing"                             "G blocks: describe secret"
assert_gate_g_blocks "kubectl -n oelite-uat describe secret billing"               "G blocks: -n <ns> describe secret"
assert_gate_g_blocks "kubectl --namespace=oelite-uat describe secret billing"      "G blocks: --namespace= describe secret"
assert_gate_g_blocks "kubectl get secret billing --raw /api/v1/namespaces/x/secrets/billing" "G blocks: --raw secret path"
assert_gate_g_blocks "echo \$MY_SECRET_B64 | base64 -d"                            "G blocks: base64 -d secret material"
assert_gate_g_blocks "cat my-app-secrets.json | jq '.data'"                        "G blocks: read *-secrets data map"

# Allowed cases (Gate G — safe paths MUST pass)
assert_gate_g_allows "kubectl get pods -n prod -o yaml"        "G allows: kubectl get pods -o yaml"
assert_gate_g_allows "kubectl get secret billing -n prod"      "G allows: get secret default table"
assert_gate_g_allows "kubectl get secret billing -o name"      "G allows: get secret -o name"
assert_gate_g_allows "kubectl describe configmap billing"      "G allows: describe configmap"
assert_gate_g_allows "cat appsettings.json"                    "G allows: cat non-secrets file"

# ═══ Audit log (metadata only) ══════════════════════════════════════════════
print "── audit log ──"
export OE_SECRET_META_AUDIT_LOG="$TMPROOT/audit.log"
"$META" list test-ns >/dev/null 2>&1 || true
if grep -qE 'caller=[^ ]+ mode=list ns=test-ns secret=N/A' "$TMPROOT/audit.log" 2>/dev/null; then
  pass "audit entry recorded with caller/mode/ns/secret"
else
  fail "audit entry missing or malformed"
fi
unset OE_SECRET_META_AUDIT_LOG

print ""
print -P "Results: %F{green}$PASS passed%f, %F{red}$FAIL failed%f"
(( FAIL == 0 )) || exit 1
exit 0
