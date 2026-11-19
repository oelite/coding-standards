#!/usr/bin/env bash
# Targeted regressions for the shared-stack egress-deny harness (issue #142).
#
# Hermetic: no Docker daemon, no network, no shared stack. A fake `docker` shim
# plus fake `iptables`/`ip6tables`/`getent`/`curl` executables model a container's
# network namespace so the harness control flow can be asserted deterministically.
#
# Covered:
#   1. empty `getent ahostsv6` falls back to family-filtered `getent hosts`
#   2. IPv6 /128 rules are applied with ip6tables (iptables /128 would fail),
#      state records both families, and both families are deleted on cleanup
#   3. every equivalent IPv4-mapped spelling (::ffff:a.b.c.d, hex, fully
#      expanded, mixed case, and compressed forms like ::0:ffff:1:2) and
#      malformed values are rejected, never denied
#   4. cleanup is fail-closed on listing errors, deletion errors, and residual
#      marker rules that survive a "successful" delete
#   5. executed entrypoint (script is executable + oelite-stack.sh dispatch)
#   6. no false VERIFIED when a resolving family has no pre-deny reachability
#   7. post-deny verification failure reports a PROVEN rollback only when cleanup
#      succeeds; otherwise state is retained and the run fails
#   8. rule-insertion failure rolls back earlier rules when cleanup is proven, or
#      retains state and returns a retry command when it is not
#   9. a quote-containing FQDN is inert shell data (no inner command injection)
#
# These fixtures prove control flow only. Real IPv6 acceptance requires an
# operator-provided IPv6-enabled network with routable IPv6 and pre-deny curl -6.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
STACK_DIR="$(cd "$HERE/.." && pwd)"
HARNESS="$STACK_DIR/scripts/egress-deny.sh"
OELITE_STACK="$STACK_DIR/oelite-stack.sh"

PASS=0
FAIL=0
pass() { printf '  [PASS] %s\n' "$1"; PASS=$((PASS + 1)); }
fail() { printf '  [FAIL] %s\n' "$1"; FAIL=$((FAIL + 1)); }

SANDBOX="$(mktemp -d "${TMPDIR:-/tmp}/oelite-egress-test.XXXXXX")"
trap 'rm -rf "$SANDBOX"' EXIT

SHIM_BIN="$SANDBOX/bin"
STATE="$SANDBOX/state"
mkdir -p "$SHIM_BIN" "$STATE"
SHIM_STATE="$SANDBOX/rules"
mkdir -p "$SHIM_STATE"
export SHIM_BIN SHIM_STATE

# ── fake in-container binaries ───────────────────────────────────────────────
cat > "$SHIM_BIN/getent" <<'SH'
#!/bin/sh
mode="$1"; shift
case "$mode" in
  ahostsv4) set -- ${SHIM_AHOSTSV4:-} ;;
  ahostsv6) set -- ${SHIM_AHOSTSV6:-} ;;
  hosts)    set -- ${SHIM_HOSTS:-} ;;
  *) exit 0 ;;
esac
for a in "$@"; do printf '%s STREAM target\n' "$a"; done
exit 0
SH

cat > "$SHIM_BIN/curl" <<'SH'
#!/bin/sh
fam=4
for a in "$@"; do case "$a" in -4) fam=4 ;; -6) fam=6 ;; esac; done
if [ "${SHIM_FORCE_REACHABLE:-0}" = 1 ]; then exit 0; fi
if [ "$fam" = 6 ]; then rules="$SHIM_STATE/ip6tables.rules"; ok="${SHIM_V6_OK:-0}"; else rules="$SHIM_STATE/iptables.rules"; ok="${SHIM_V4_OK:-1}"; fi
[ -s "$rules" ] && exit 7
[ "$ok" = 1 ] && exit 0 || exit 7
SH

write_xtables() {
  local name="$1" family="$2"
  cat > "$SHIM_BIN/$name" <<SH
#!/bin/sh
FAMILY=$family
export FAMILY
rules="\$SHIM_STATE/iptables.rules"
[ "\$FAMILY" = 6 ] && rules="\$SHIM_STATE/ip6tables.rules"
touch "\$rules"
op="\$1"; shift
case "\$op" in
  -I)
    n=0; [ ! -f "\$SHIM_STATE/inserts" ] || n=\$(cat "\$SHIM_STATE/inserts")
    n=\$((n + 1)); printf '%s\n' "\$n" > "\$SHIM_STATE/inserts"
    [ "\${SHIM_FAIL_INSERT_AT:-0}" != "\$n" ] || exit 1
    [ "\${1:-}" = "OUTPUT" ] && shift
    [ "\${1:-}" = "1" ] && shift
    rest="\$*"
    if [ "\$FAMILY" = 4 ]; then
      case "\$rest" in
        *"/128"*) echo "iptables v1.8.10 (nf_tables): invalid mask \\\`128' specified" >&2; exit 2 ;;
        *":"*)    echo "iptables v1.8.10 (nf_tables): host/network not found" >&2; exit 2 ;;
      esac
    fi
    printf '%s\n' "\$rest" >> "\$rules"; exit 0 ;;
  -D)
    [ "\${SHIM_DEL_FAIL:-0}" = 1 ] && { echo "iptables: can't delete (simulated)" >&2; exit 1; }
    [ "\${SHIM_STICKY:-0}" = 1 ] && exit 0
    [ "\${1:-}" = "OUTPUT" ] && shift
    rest="\$*"; tmp="\$rules.tmp"; : > "\$tmp"; found=0
    while IFS= read -r l; do
      if [ "\$l" = "\$rest" ] && [ "\$found" = 0 ]; then found=1; else printf '%s\n' "\$l" >> "\$tmp"; fi
    done < "\$rules"
    mv "\$tmp" "\$rules"
    [ "\$found" = 1 ] && exit 0 || exit 1 ;;
  -S)
    [ "\${SHIM_LIST_FAIL:-0}" = 1 ] && { echo "iptables: can't initialize (simulated)" >&2; exit 1; }
    echo "-P OUTPUT ACCEPT"
    [ -f "\$rules" ] && while IFS= read -r l; do printf '%s\n' "-A OUTPUT \$l"; done < "\$rules"
    exit 0 ;;
esac
exit 0
SH
  chmod +x "$SHIM_BIN/$name"
}
write_xtables iptables 4
write_xtables ip6tables 6
chmod +x "$SHIM_BIN/getent" "$SHIM_BIN/curl"

cat > "$SHIM_BIN/docker" <<'SH'
#!/bin/sh
cmd="${1:-}"; shift || true
case "$cmd" in
  inspect) exit 0 ;;
  exec)
    _c="$1"; shift
    PATH="$SHIM_BIN:$PATH" "$@"
    exit $?
    ;;
esac
exit 0
SH
chmod +x "$SHIM_BIN/docker"

# ── helpers ──────────────────────────────────────────────────────────────────
reset_shim() {
  rm -f "$SHIM_STATE"/iptables.rules "$SHIM_STATE"/ip6tables.rules "$SHIM_STATE"/inserts
  rm -rf "$STATE"; mkdir -p "$STATE"
  unset SHIM_AHOSTSV4 SHIM_AHOSTSV6 SHIM_HOSTS SHIM_V4_OK SHIM_V6_OK SHIM_LIST_FAIL SHIM_DEL_FAIL SHIM_FORCE_REACHABLE SHIM_STICKY SHIM_FAIL_INSERT_AT
  unset OE_EGRESS_DENY_STRICT_FAMILIES
}
count_in() { local n; n="$(grep -c "$1" "$2" 2>/dev/null)"; echo "${n:-0}"; }
run_h() { # run_h <args...>; captures OUT/RC
  OUT="$(PATH="$SHIM_BIN:$PATH" OE_EGRESS_DENY_STATE_DIR="$STATE" bash "$HARNESS" "$@" 2>&1)"
  RC=$?
}

# ── 1+2. empty ahostsv6 fallback + ip6tables insertion/verification ───────────
echo "Scenario 1+2: empty ahostsv6 fallback -> ip6tables /128 deny + verification"
reset_shim
export SHIM_AHOSTSV4="104.18.94.41 104.18.95.41"
export SHIM_AHOSTSV6=""                                  # glibc suppression (empty, exit 0)
export SHIM_HOSTS="2606:4700::6812:5f29 2606:4700::6812:5e29"
export SHIM_V4_OK=1
export SHIM_V6_OK=1
run_h on testctr
if [ "$RC" = 0 ]; then pass "on exits 0 for dual-stack target"; else fail "on exited $RC: $OUT"; fi
if grep -q '2606:4700::6812:5f29/128' <<<"$OUT"; then pass "AAAA discovered via getent hosts fallback"; else fail "AAAA not discovered: $OUT"; fi
if grep -q 'VERIFIED.*IPv6' <<<"$OUT"; then pass "IPv6 verified (baseline reachable pre-deny)"; else fail "IPv6 not verified: $OUT"; fi
if grep -qi 'invalid mask' <<<"$OUT"; then fail "iptables used for IPv6 (invalid mask)"; else pass "no iptables misuse for IPv6"; fi
v4n="$(count_in . "$SHIM_STATE/iptables.rules")"
v6n="$(count_in . "$SHIM_STATE/ip6tables.rules")"
[ "$v4n" = 2 ] && pass "2 IPv4 /32 rules applied" || fail "expected 2 IPv4 rules, got $v4n"
[ "$v6n" = 2 ] && pass "2 IPv6 /128 rules applied via ip6tables" || fail "expected 2 IPv6 rules, got $v6n"
[ "$(count_in '^IP4=' "$STATE/testctr.state")" = 2 ] && [ "$(count_in '^IP6=' "$STATE/testctr.state")" = 2 ] && pass "state records both families" || fail "incorrect dual-stack state"
run_h off testctr
[ "$RC" = 0 ] && [ ! -s "$SHIM_STATE/iptables.rules" ] && [ ! -s "$SHIM_STATE/ip6tables.rules" ] && [ ! -f "$STATE/testctr.state" ] && pass "both family rules deleted and state cleared" || fail "dual-stack cleanup failed: $OUT"

# ── 6. no false VERIFIED when IPv6 resolves but has no pre-deny route ─────────
echo "Scenario 6: IPv6 resolves but unreachable pre-deny -> NOT-EXERCISED, no false VERIFIED"
reset_shim
export SHIM_AHOSTSV4="104.18.94.41"
export SHIM_AHOSTSV6=""
export SHIM_HOSTS="2606:4700::6812:5f29"
export SHIM_V4_OK=1
export SHIM_V6_OK=0                                       # no IPv6 route
run_h on testctr
if grep -q 'VERIFIED.*IPv6' <<<"$OUT"; then fail "false IPv6 verification: $OUT"; else pass "no false IPv6 VERIFIED"; fi
if grep -q 'NOT-EXERCISED.*IPv6' <<<"$OUT"; then pass "IPv6 reported NOT-EXERCISED"; else fail "missing NOT-EXERCISED marker: $OUT"; fi
if grep -q 'VERIFIED.*IPv4' <<<"$OUT"; then pass "IPv4 still verified"; else fail "IPv4 verification lost: $OUT"; fi
if [ "$RC" = 0 ]; then pass "on exits 0 (non-strict default)"; else fail "on exited $RC: $OUT"; fi

echo "Scenario 6b: strict mode fails closed when IPv6 is not exercisable"
reset_shim
export SHIM_AHOSTSV4="104.18.94.41"; export SHIM_AHOSTSV6=""; export SHIM_HOSTS="2606:4700::6812:5f29"
export SHIM_V4_OK=1; export SHIM_V6_OK=0; export OE_EGRESS_DENY_STRICT_FAMILIES=1
run_h on testctr
[ "$RC" != 0 ] && pass "strict: on exits non-zero" || fail "strict: on unexpectedly exited 0: $OUT"
if grep -q 'VERIFIED.*IPv6' <<<"$OUT"; then fail "strict: false IPv6 verification"; else pass "strict: no false IPv6 VERIFIED"; fi
[ -z "$(ls -A "$STATE" 2>/dev/null)" ] && pass "strict: no state file written (fail before apply)" || fail "strict: state file left behind"

# ── 3. IPv4-mapped + malformed rejected ──────────────────────────────────────
echo "Scenario 3: IPv4-mapped (::ffff:) and malformed candidates rejected"
reset_shim
export SHIM_AHOSTSV4="142.250.1.1 999.1.1.1 not.an.ip"
export SHIM_AHOSTSV6="::ffff:142.250.1.1 ::FFFF:0a0a:0a0a 0:0:0:0:0:ffff:0102:0304 0000:0000:0000:0000:0000:FFFF:0102:0304 ::0:ffff:1:2 ::00:ffff:0:1 gggg::1 12345::1 1:2:3:4:5:6:7 ::"
export SHIM_HOSTS="142.250.1.1 ::ffff:142.250.1.1 ::ffff:1 ::0:ffff:1:2"
export SHIM_V4_OK=1; export SHIM_V6_OK=1     # IPv6 reachable -> a mapped leak would false-verify/fail
run_h on testctr
[ "$RC" = 0 ] && pass "on exits 0 with mapped/malformed IPv6 candidates" || fail "on exited $RC: $OUT"
if grep -q '/128' "$SHIM_STATE/ip6tables.rules" 2>/dev/null; then fail "mapped/malformed value turned into an IPv6 rule"; else pass "no IPv6 rule from mapped/malformed values"; fi
if grep -q 'VERIFIED.*IPv6' <<<"$OUT"; then fail "mapped address produced false IPv6 verification"; else pass "mapped address produced no IPv6 verification"; fi
if grep -q 'verification FAILED.*IPv6' <<<"$OUT"; then fail "mapped address produced a false IPv6 failure"; else pass "mapped address produced no false IPv6 failure"; fi
mapped_rules="$(count_in '::ffff:' "$SHIM_STATE/iptables.rules")"
[ "$mapped_rules" = 0 ] && pass "no rule carries a mapped address" || fail "mapped address leaked into iptables rules"
v4rules="$(count_in . "$SHIM_STATE/iptables.rules")"
[ "$v4rules" = 1 ] && pass "only the single valid IPv4 rule was inserted" || fail "expected 1 IPv4 rule, got $v4rules"
# every state entry must correspond to an inserted rule (no phantom entries)
ip4_state="$(count_in '^IP4=' "$STATE/testctr.state")"
ip6_state="$(count_in '^IP6=' "$STATE/testctr.state")"
[ "$ip4_state" = "$v4rules" ] && pass "state IP4 count matches applied rules" || fail "state IP4=$ip4_state vs rules=$v4rules"
[ "$ip6_state" = 0 ] && pass "no phantom IPv6 state entry" || fail "phantom IPv6 state entries: $ip6_state"

echo "Scenario 3b: valid fully-expanded IPv6 is still denied"
reset_shim
export SHIM_AHOSTSV4=""
export SHIM_AHOSTSV6="2606:4700:4700:0000:0000:0000:0000:1111"
export SHIM_HOSTS=""
export SHIM_V6_OK=1
run_h on testctr
[ "$RC" = 0 ] && pass "on exits 0 for expanded IPv6" || fail "on exited $RC: $OUT"
v6rules="$(count_in . "$SHIM_STATE/ip6tables.rules")"
[ "$v6rules" = 1 ] && pass "expanded IPv6 denied as /128" || fail "expected 1 IPv6 rule, got $v6rules"
if grep -q 'VERIFIED.*IPv6' <<<"$OUT"; then pass "expanded IPv6 verified"; else fail "expanded IPv6 not verified: $OUT"; fi

echo "Scenario 3c: compressed IPv6 forms with empty sides are denied (Bash 3.2 set -u)"
reset_shim
export SHIM_AHOSTSV4="104.18.94.41"
export SHIM_AHOSTSV6="::1 2606:4700:: 2001:db8::1 2606:4700:4700:0000:0000:0000:0000:1111"
export SHIM_V4_OK=1 SHIM_V6_OK=1
run_h on testctr
[ "$RC" = 0 ] && pass "on succeeds with compressed and full IPv6 forms" || fail "on failed with compressed IPv6: $OUT"
for address in ::1 2606:4700:: 2001:db8::1 2606:4700:4700:0000:0000:0000:0000:1111; do
  if grep -Fq -- "-d $address/128" "$SHIM_STATE/ip6tables.rules" 2>/dev/null && grep -Fxq "IP6=$address" "$STATE/testctr.state"; then
    pass "$address inserted and recorded as IPv6 /128"
  else
    fail "$address not inserted and recorded: $OUT"
  fi
done
run_h off testctr
[ "$RC" = 0 ] && [ ! -s "$SHIM_STATE/ip6tables.rules" ] && pass "compressed IPv6 rules removed" || fail "compressed IPv6 cleanup failed: $OUT"

echo "Scenario 3d: quote-containing FQDN is inert shell data"
reset_shim
export SHIM_AHOSTSV4="104.18.94.41" SHIM_V4_OK=1
injection_marker="$SANDBOX/injected-marker"
malicious="example.com'; touch '$injection_marker'; : '"
run_h on testctr "$malicious"
[ "$RC" = 0 ] && [ ! -e "$injection_marker" ] && pass "FQDN quote cannot execute inner shell commands" || fail "FQDN injection test failed: $OUT"
run_h off testctr
[ "$RC" = 0 ] && pass "injection test rules cleaned" || fail "injection test cleanup failed: $OUT"

# ── 4. cleanup del/sweep fail-closed ────────────────────────────────────────
echo "Scenario 4: cleanup fail-closed when a rule listing errors"
reset_shim
export SHIM_AHOSTSV4="104.18.94.41"; export SHIM_AHOSTSV6=""; export SHIM_HOSTS=""
export SHIM_V4_OK=1
run_h on testctr
[ "$RC" = 0 ] && pass "on succeeded before cleanup test" || fail "setup on failed: $OUT"
export SHIM_LIST_FAIL=1
run_h off --all
[ "$RC" != 0 ] && pass "off --all exits non-zero when listing fails" || fail "off --all masked a listing failure: $OUT"
[ -f "$STATE/testctr.state" ] && pass "state retained for retry after failed cleanup" || fail "state was dropped despite unproven cleanup"
unset SHIM_LIST_FAIL
run_h off --all
[ "$RC" = 0 ] && pass "off --all exits 0 once listing works" || fail "off --all failed after restore: $OUT"
[ ! -f "$STATE/testctr.state" ] && pass "state removed after proven cleanup" || fail "state not removed after proven cleanup"
run_h verify-clean
[ "$RC" = 0 ] && pass "verify-clean exits 0" || fail "verify-clean exited $RC: $OUT"

# A failed deletion leaves a marker rule -> failure without dropping state.
echo "Scenario 4b: deletion failure leaves a marker and blocks state removal"
reset_shim
export SHIM_AHOSTSV4="104.18.94.41"; export SHIM_AHOSTSV6=""; export SHIM_HOSTS=""
run_h on testctr
export SHIM_DEL_FAIL=1
run_h off testctr
[ "$RC" != 0 ] && pass "off fails when a marked rule cannot be deleted" || fail "deletion failure ignored: $OUT"
[ -f "$STATE/testctr.state" ] && pass "state retained while residual rule present" || fail "state dropped with residual rule present"
unset SHIM_DEL_FAIL
run_h off testctr
[ "$RC" = 0 ] && pass "retry removes rule after deletion recovers" || fail "cleanup retry failed: $OUT"

echo "Scenario 4c: successful delete response with residual marker fails closed"
reset_shim
export SHIM_AHOSTSV4="104.18.94.41"
run_h on testctr
export SHIM_STICKY=1
run_h off testctr
[ "$RC" != 0 ] && [ -f "$STATE/testctr.state" ] && [ -s "$SHIM_STATE/iptables.rules" ] && pass "residual marker detected despite successful delete response" || fail "residual marker not detected: $OUT"
unset SHIM_STICKY
run_h off testctr
[ "$RC" = 0 ] && pass "residual marker cleanup retry succeeds" || fail "residual cleanup retry failed: $OUT"

echo "Scenario 4d: verification rollback distinguishes proven and failed cleanup"
reset_shim
export SHIM_AHOSTSV4="104.18.94.41" SHIM_FORCE_REACHABLE=1
run_h on testctr
[ "$RC" != 0 ] && grep -q 'rollback PROVEN' <<<"$OUT" && [ ! -f "$STATE/testctr.state" ] && [ ! -s "$SHIM_STATE/iptables.rules" ] && pass "successful rollback reported only after cleanup" || fail "successful rollback not proven: $OUT"
reset_shim
export SHIM_AHOSTSV4="104.18.94.41" SHIM_FORCE_REACHABLE=1 SHIM_DEL_FAIL=1
run_h on testctr
[ "$RC" != 0 ] && grep -q 'rollback could NOT be proven' <<<"$OUT" && [ -f "$STATE/testctr.state" ] && [ -s "$SHIM_STATE/iptables.rules" ] && pass "failed rollback retains state and residual rule" || fail "rollback failure masked: $OUT"
if grep -q 'rollback PROVEN' <<<"$OUT"; then fail "failed rollback falsely reported proven"; else pass "failed rollback not reported as proven"; fi
unset SHIM_DEL_FAIL SHIM_FORCE_REACHABLE
run_h off testctr
[ "$RC" = 0 ] && [ ! -f "$STATE/testctr.state" ] && pass "failed rollback can be retried" || fail "rollback cleanup retry failed: $OUT"

echo "Scenario 4e: insertion failure rolls back proven or retains state"
reset_shim
export SHIM_AHOSTSV4="104.18.94.41" SHIM_FAIL_INSERT_AT=1
run_h on testctr
[ "$RC" != 0 ] && grep -q 'rollback PROVEN' <<<"$OUT" && [ ! -f "$STATE/testctr.state" ] && [ ! -s "$SHIM_STATE/iptables.rules" ] && pass "first-insert failure reports proven rollback" || fail "first-insert failure not proven: $OUT"
reset_shim
export SHIM_AHOSTSV4="104.18.94.41 104.18.95.41" SHIM_AHOSTSV6="2001:db8::1" SHIM_FAIL_INSERT_AT=3
run_h on testctr
[ "$RC" != 0 ] && grep -q 'rollback PROVEN' <<<"$OUT" && [ ! -f "$STATE/testctr.state" ] && [ ! -s "$SHIM_STATE/iptables.rules" ] && pass "later-insert failure rolls back earlier rules" || fail "later-insert failure not rolled back: $OUT"
reset_shim
export SHIM_AHOSTSV4="104.18.94.41 104.18.95.41" SHIM_AHOSTSV6="2001:db8::1" SHIM_FAIL_INSERT_AT=3 SHIM_DEL_FAIL=1
run_h on testctr
[ "$RC" != 0 ] && grep -q 'rollback could NOT be proven' <<<"$OUT" && [ -f "$STATE/testctr.state" ] && [ -s "$SHIM_STATE/iptables.rules" ] && pass "unproven rollback retains state and residual rules" || fail "unproven rollback masked: $OUT"
unset SHIM_DEL_FAIL SHIM_FAIL_INSERT_AT
run_h off testctr
[ "$RC" = 0 ] && [ ! -f "$STATE/testctr.state" ] && pass "insertion-failure rollback can be retried" || fail "insertion rollback retry failed: $OUT"

# ── 5. executable entrypoint ────────────────────────────────────────────────
echo "Scenario 5: executable entrypoint"
reset_shim
[ -x "$HARNESS" ] && pass "egress-deny.sh is executable" || fail "egress-deny.sh is not executable"
mode_ok=0
if command -v git >/dev/null 2>&1; then
  mode="$(git -c safe.directory='*' -C "$STACK_DIR/../.." ls-files -s "infrastructure/oelite-stack/scripts/egress-deny.sh" 2>/dev/null | awk '{print $1}')"
  [ "$mode" = 100755 ] && mode_ok=1
fi
if [ "$mode_ok" = 1 ]; then
  pass "git index records mode 100755"
elif [ -x "$HARNESS" ]; then
  pass "executable on disk (git index check unavailable)"
else
  fail "egress-deny.sh is not executable"
fi
OUT="$(PATH="$SHIM_BIN:$PATH" OE_EGRESS_DENY_STATE_DIR="$STATE" bash "$OELITE_STACK" egress-deny verify-clean 2>&1)"; RC=$?
[ "$RC" = 0 ] && pass "oelite-stack.sh egress-deny dispatch works" || fail "oelite-stack.sh dispatch exited $RC: $OUT"

# ── summary ─────────────────────────────────────────────────────────────────
printf '\n=== egress-deny regressions: %d passed, %d failed ===\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ] || exit 1
exit 0
