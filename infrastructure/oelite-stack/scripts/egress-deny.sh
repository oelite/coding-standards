#!/bin/bash
# OElite Shared Stack — Test-Only Egress Deny Harness (issue #222/#142, parent #140 / BR-14-008)
#
# Scoped network-layer egress deny for OUTAGE-journey E2E testing.
# Deliberately NOT machine-wide: rules are injected INSIDE a named Docker
# container's network namespace only. Host /etc/hosts and machine firewall
# are never touched (shared stack is machine-wide — a host-level rule would
# affect every project on this machine).
#
# Usage:
#   ./egress-deny.sh on <container> [fqdn]     # block fqdn (default challenges.cloudflare.com) inside <container>
#   ./egress-deny.sh off <container>           # remove rules recorded for <container>
#   ./egress-deny.sh off --all                 # sweep every recorded container (cleanup guarantee)
#   ./egress-deny.sh status [container]        # list active deny rules
#   ./egress-deny.sh verify-clean              # exit 0 iff no recorded deny rules remain anywhere
#
# Address families (issue #142):
#   - IPv4 A records are denied as /32 with `iptables`.
#   - IPv6 AAAA records are denied as /128 with `ip6tables` — the IPv4 `iptables`
#     command rejects an IPv6 destination ("invalid mask `128' specified").
#   - Family resolution prefers `getent ahostsv4` / `getent ahostsv6`; because
#     glibc suppresses `getent ahostsv6` output when the host has no IPv6 address
#     configured, the family-filtered `getent hosts` fallback runs whenever the
#     preferred lookup returns NO output (not merely on non-zero exit).
#   - IPv4-mapped IPv6 answers (::ffff:a.b.c.d / ::ffff:xxxx:xxxx) and malformed
#     values are rejected and never turned into rules.
#
# Truthful verification (issue #142):
#   - Each resolving family is probed for reachability BEFORE the deny. A family
#     is only reported VERIFIED when it was reachable before and unreachable after
#     — a real deny-caused transport failure, not a no-route false positive.
#   - A family that resolves but has no pre-deny connectivity is recorded as
#     NOT-EXERCISED (never reported as verified). Set OE_EGRESS_DENY_STRICT_FAMILIES=1
#     to make such a run fail closed instead — required for both-family acceptance
#     evidence.
#   - A real dual-stack acceptance needs an IPv6-enabled Docker network with a
#     routable global IPv6 address/route; without it, IPv6 denial cannot be proven.
#
# Safety properties:
#   - Rules carry comment marker OE-EGRESS-DENY-<token>; only self-applied
#     rules are ever listed/removed.
#   - State file per container under STATE_DIR (default /tmp/oelite-egress-deny)
#     records exactly which rules were actually inserted → idempotent, crash-safe cleanup.
#   - Cleanup is fail-closed: a rule listing that errors (as opposed to returning
#     no output) means cleanup cannot be proven; `off` returns non-zero and RETAINS
#     the state file for retry. State is removed only after both families are
#     proven marker-free.
#   - /32 destination matches for IPv4, /128 for IPv6; dport 443 only; OUTPUT chain only.
#   - No secrets, tokens, env values, or .env contents are ever logged —
#     only container name, fqdn, IPs and rule indices.
set -euo pipefail

MARKER_PREFIX="OE-EGRESS-DENY"
STATE_DIR="${OE_EGRESS_DENY_STATE_DIR:-/tmp/oelite-egress-deny}"
DEFAULT_FQDN="challenges.cloudflare.com"
DENY_PORT="${OE_EGRESS_DENY_PORT:-443}"

log()  { echo "[egress-deny] $*"; }
err()  { echo "[egress-deny][ERR] $*" >&2; }

die() { err "$*"; exit 1; }

require_container() {
  local c="$1"
  docker inspect "$c" >/dev/null 2>&1 || die "container '$c' not found (docker ps to list)"
  docker exec "$c" sh -c 'command -v iptables >/dev/null 2>&1' \
    || die "container '$c' has no iptables binary; start the test container with iptables support (or use the documented NET_ADMIN fallback)"
}

container_iptables() {
  local c="$1"; shift
  docker exec "$c" iptables "$@"
}

container_ip6tables() {
  local c="$1"; shift
  docker exec "$c" ip6tables "$@"
}

have_ip6tables() {
  local c="$1"
  docker exec "$c" sh -c 'command -v ip6tables >/dev/null 2>&1'
}

family_reachable() {
  local c="$1" fqdn="$2" family="$3" flag
  case "$family" in
    4) flag="-4" ;;
    6) flag="-6" ;;
    *) return 1 ;;
  esac
  # The FQDN is passed as a positional argument, never interpolated into the
  # inner shell text, so a quote-containing FQDN cannot alter the command.
  docker exec "$c" sh -c 'command -v curl >/dev/null 2>&1 && curl "$1" -sS --connect-timeout 3 -o /dev/null "https://$2/" 2>/dev/null' \
    _ "$flag" "$fqdn"
}

is_ipv4() {
  local a="$1" o
  [[ "$a" =~ ^([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})$ ]] || return 1
  for o in "${BASH_REMATCH[@]:1}"; do
    [ "$o" -le 255 ] || return 1
  done
  return 0
}

# Print a valid IPv6 literal in canonical 32-hex-digit form, or return 1.
# Canonicalization makes mapped-address rejection independent of zero
# compression, group width, and hexadecimal case (e.g. ::0:ffff:1:2).
ipv6_canonical() {
  local a="$1" left right group canon="" count=0 pad i
  local left_count=0 right_count=0
  local IFS=:
  local -a left_groups=() right_groups=() groups=()

  case "$a" in ''|*[!0-9a-fA-F:]*) return 1 ;; esac
  case "$a" in *:*) ;; *) return 1 ;; esac
  case "$a" in *:::*|*::*::*) return 1 ;; esac

  if [[ "$a" == *::* ]]; then
    left="${a%%::*}"
    right="${a#*::}"
    if [ -n "$left" ]; then
      read -r -a left_groups <<< "$left"
      left_count=${#left_groups[@]}
    fi
    if [ -n "$right" ]; then
      read -r -a right_groups <<< "$right"
      right_count=${#right_groups[@]}
    fi
    count=$((left_count + right_count))
    [ "$count" -le 7 ] || return 1
    pad=$((8 - count))
    groups=()
    if [ "$left_count" -gt 0 ]; then
      groups=("${left_groups[@]}")
    fi
    i=0
    while [ "$i" -lt "$pad" ]; do
      groups+=(0)
      i=$((i + 1))
    done
    if [ "$right_count" -gt 0 ]; then
      groups+=("${right_groups[@]}")
    fi
  else
    [[ "$a" != :* && "$a" != *: ]] || return 1
    read -r -a groups <<< "$a"
  fi

  [ "${#groups[@]}" -eq 8 ] || return 1
  for group in "${groups[@]}"; do
    [[ "$group" =~ ^[0-9a-fA-F]{1,4}$ ]] || return 1
    canon="${canon}$(printf '%04x' "0x$group")"
  done
  printf '%s\n' "$canon"
}

is_ipv6() {
  local canonical
  canonical="$(ipv6_canonical "$1")" || return 1
  # An unspecified destination is not a useful real target.
  [ "$canonical" != "00000000000000000000000000000000" ] || return 1
  # IPv4-mapped IPv6 is ::ffff:0:0/96. Matching the canonical 80-bit zero prefix
  # rejects every equivalent spelling, including ::0:ffff:1:2 which textual
  # prefix checks miss.
  case "$canonical" in
    00000000000000000000ffff*) return 1 ;;
  esac
  return 0
}

state_file() {
  local c="$1"
  # sanitize container name into a filesystem-safe token
  local safe
  safe="$(printf '%s' "$c" | tr -c 'A-Za-z0-9._-' '_')"
  echo "$STATE_DIR/$safe.state"
}

session_token() {
  local c="$1"
  local safe
  safe="$(printf '%s' "$c" | tr -c 'A-Za-z0-9._-' '_')"
  echo "OE-EGRESS-DENY-$safe"
}

resolve_in_container() {
  local c="$1" fqdn="$2" family="$3" addrs=""
  # Resolve from inside the container's netns so we deny what THAT container sees.
  # Prefer the address-family-specific lookup (ahostsv4 / ahostsv6), but glibc
  # SUPPRESSES ahostsv6 answers when the host has no IPv6 address configured
  # (AI_ADDRCONFIG-like behaviour) — it exits 0 with NO output even though
  # `getent hosts` still returns AAAA records. The family-filtered `getent hosts`
  # fallback must therefore run whenever the preferred lookup yields no output,
  # not merely when it fails.
  case "$family" in
    4)
      addrs="$(docker exec "$c" sh -c 'getent ahostsv4 "$1" 2>/dev/null | awk "{print \$1}" | grep -v ":" | sort -u' \
        _ "$fqdn" || true)"
      if [ -z "$addrs" ]; then
        addrs="$(docker exec "$c" sh -c 'getent hosts "$1" 2>/dev/null | awk "{print \$1}" | grep -v ":" | sort -u' \
          _ "$fqdn" || true)"
      fi
      ;;
    6)
      addrs="$(docker exec "$c" sh -c 'getent ahostsv6 "$1" 2>/dev/null | awk "{print \$1}" | grep ":" | sort -u' \
        _ "$fqdn" || true)"
      if [ -z "$addrs" ]; then
        addrs="$(docker exec "$c" sh -c 'getent hosts "$1" 2>/dev/null | awk "{print \$1}" | grep ":" | sort -u' \
          _ "$fqdn" || true)"
      fi
      ;;
  esac
  printf '%s\n' "$addrs"
}

# List marker-carrying OUTPUT rules for one family as `-D OUTPUT ...` lines.
# Returns 0 only when the rule listing command itself succeeded (output may be
# empty). Returns 1 when the listing errored — the caller must NOT treat that as
# "no rules", because cleanup cannot be proven without a successful listing.
list_marked_rules() {
  local c="$1" family="$2" token out rc=0
  token="$(session_token "$c")"
  if [ "$family" = "6" ]; then
    # A missing binary or failed exec cannot prove that no IPv6 rule exists.
    have_ip6tables "$c" || return 1
    out="$(container_ip6tables "$c" -S OUTPUT 2>/dev/null)" || rc=1
  else
    out="$(container_iptables "$c" -S OUTPUT 2>/dev/null)" || rc=1
  fi
  [ "$rc" -eq 0 ] || return 1
  printf '%s\n' "$out" | grep -F -- "$token" | sed 's/^-A OUTPUT /-D OUTPUT /' || true
  return 0
}

# Delete every marker-carrying rule in BOTH families. Returns 1 if a listing or a
# deletion command errored. Never reports success when it could not verify.
sweep_marked_rules() {
  local c="$1" family del rules rc=0
  for family in 4 6; do
    if ! rules="$(list_marked_rules "$c" "$family")"; then
      err "could not list marker rules (family $family) in '$c'"
      rc=1
      continue
    fi
    while IFS= read -r del; do
      [ -n "$del" ] || continue
      if [ "$family" = "6" ]; then
        container_ip6tables "$c" $del >/dev/null 2>&1 || rc=1
      else
        container_iptables "$c" $del >/dev/null 2>&1 || rc=1
      fi
    done <<EOF
$rules
EOF
  done
  return $rc
}

# Insert one deny rule. On failure, attempt a PROVEN rollback of any rules already
# applied (both families marker-free). If cleanup cannot be proven, retain state
# and return a retry command — never leave partially applied rules undocumented.
insert_or_rollback() {
  local c="$1" family="$2" hint=""
  shift 2
  if [ "$family" = "6" ]; then
    hint=" + ip6tables"
    container_ip6tables "$c" -I OUTPUT 1 "$@" >/dev/null 2>&1 && return 0
  else
    container_iptables "$c" -I OUTPUT 1 "$@" >/dev/null 2>&1 && return 0
  fi
  err "failed to insert IPv$family deny rule in '$c' (needs NET_ADMIN$hint)"
  if cmd_off "$c" >/dev/null 2>&1; then
    die "rule insertion failed over IPv$family; rollback PROVEN — '$c' is marker-free"
  fi
  die "rule insertion failed over IPv$family AND rollback could NOT be proven — partial rules/state retained in '$c'; retry with: $0 off $c"
}

# After a post-deny verification failure, remove the rules we just applied.
# Report a PROVEN rollback only when cleanup succeeds (marker-free). If cleanup
# cannot be proven, retain state and fail loudly so the operator can retry —
# never claim the state was rolled back when it was not.
rollback_or_fail() {
  local c="$1" family="$2"
  err "verification FAILED: deny did not take effect over IPv$family inside '$c' — attempting rollback"
  if cmd_off "$c" >/dev/null 2>&1; then
    die "egress deny did not take effect over IPv$family; rollback PROVEN — '$c' is marker-free"
  fi
  die "egress deny did not take effect over IPv$family AND rollback could NOT be proven — rules/state retained in '$c'; retry with: $0 off $c"
}

cmd_on() {
  local c="$1"; shift
  local fqdn="${1:-$DEFAULT_FQDN}"
  local strict="${OE_EGRESS_DENY_STRICT_FAMILIES:-0}"

  require_container "$c"

  local token
  token="$(session_token "$c")"

  # Already active? Refuse to double-apply (idempotent re-run of teardown-forgotten state).
  if [ -f "$(state_file "$c")" ]; then
    log "deny already active for '$c' (state file exists) — remove with: $0 off $c"
    exit 1
  fi

  # Resolve both families from inside the container's netns. An IPv6-only
  # `getent hosts` answer must not starve IPv4 denial, and a resolving family is
  # never silently left open.
  local ips4 ips6
  ips4="$(resolve_in_container "$c" "$fqdn" 4)"
  ips6="$(resolve_in_container "$c" "$fqdn" 6)"
  [ -n "$ips4" ] || [ -n "$ips6" ] \
    || die "no IPv4 or IPv6 addresses resolved for '$fqdn' from inside container '$c'"

  # Filter candidates before reachability checks. Verification must be tied to a
  # family for which at least one valid rule can actually be inserted; mapped or
  # malformed candidates must not trigger a false verification/failure.
  local valid4="" valid6="" ip
  while IFS= read -r ip; do
    [ -n "$ip" ] || continue
    if is_ipv4 "$ip"; then valid4+="$ip"$'\n'; else log "SKIP  malformed IPv4 candidate '$ip' for '$fqdn' (not denied)"; fi
  done <<EOF
$ips4
EOF
  while IFS= read -r ip; do
    [ -n "$ip" ] || continue
    if is_ipv6 "$ip"; then valid6+="$ip"$'\n'; else log "SKIP  malformed or IPv4-mapped IPv6 candidate '$ip' for '$fqdn' (not denied)"; fi
  done <<EOF
$ips6
EOF
  [ -n "$valid4" ] || [ -n "$valid6" ] \
    || die "no valid IPv4 or IPv6 addresses resolved for '$fqdn' — nothing to deny"

  if [ -n "$valid6" ]; then
    have_ip6tables "$c" \
      || die "IPv6 (AAAA) resolves for '$fqdn' but container '$c' has no ip6tables binary — cannot deny IPv6 /128 (install ip6tables)"
  fi

  # Pre-deny reachability baseline per valid family. Without a reachable baseline
  # a post-deny curl failure could be environmental (e.g. no IPv6 route) rather
  # than deny-caused, which would be a false verification.
  local v4_ok=0 v6_ok=0
  if [ -n "$valid4" ] && family_reachable "$c" "$fqdn" 4; then v4_ok=1; fi
  if [ -n "$valid6" ] && family_reachable "$c" "$fqdn" 6; then v6_ok=1; fi

  if [ "$strict" = "1" ]; then
    if [ -n "$valid4" ] && [ "$v4_ok" = "0" ]; then
      die "strict: IPv4 resolves for '$fqdn' but is not reachable from '$c' before deny — cannot produce real IPv4 denial evidence"
    fi
    if [ -n "$valid6" ] && [ "$v6_ok" = "0" ]; then
      die "strict: IPv6 (AAAA) resolves for '$fqdn' but is not reachable from '$c' before deny — cannot produce real IPv6 denial evidence. Required operator environment: an IPv6-enabled Docker network with a routable global IPv6 address/route"
    fi
  fi

  mkdir -p "$STATE_DIR"
  local sf
  sf="$(state_file "$c")"
  : > "$sf"

  local applied=0 ip prefix

  # Deny IPv4 A records as /32 with iptables.
  while IFS= read -r ip; do
    [ -n "$ip" ] || continue
    prefix="/32"
    insert_or_rollback "$c" 4 -d "$ip$prefix" -p tcp --dport "$DENY_PORT" -m comment --comment "$token" -j REJECT
    echo "IP4=$ip" >> "$sf"
    applied=$((applied+1))
    log "DENY  $fqdn ($ip$prefix) tcp/$DENY_PORT inside '$c'"
  done <<EOF
$valid4
EOF

  # Deny IPv6 AAAA records as /128 with ip6tables (iptables rejects IPv6 masks).
  while IFS= read -r ip; do
    [ -n "$ip" ] || continue
    prefix="/128"
    insert_or_rollback "$c" 6 -d "$ip$prefix" -p tcp --dport "$DENY_PORT" -m comment --comment "$token" -j REJECT
    echo "IP6=$ip" >> "$sf"
    applied=$((applied+1))
    log "DENY  $fqdn ($ip$prefix) tcp/$DENY_PORT inside '$c'"
  done <<EOF
$valid6
EOF

  [ "$applied" -gt 0 ] || die "no valid IPv4 or IPv6 addresses resolved for '$fqdn' — nothing to deny"
  echo "RULES=$applied" >> "$sf"
  echo "FQDN=$fqdn" >> "$sf"

  # Real-transport self-verification, per family that had a rule inserted. The
  # pre-deny baselines above make a post-deny failure a genuine deny-caused
  # transport failure; a family with no baseline is recorded NOT-EXERCISED.
  if [ -n "$valid4" ]; then
    if family_reachable "$c" "$fqdn" 4; then
      rollback_or_fail "$c" 4
    fi
    if [ "$v4_ok" = "1" ]; then
      log "VERIFIED: https://$fqdn/ unreachable over IPv4 from '$c' (reachable pre-deny)"
    else
      echo "IP4_UNEXERCISED=1" >> "$sf"
      log "NOT-EXERCISED: IPv4 deny rule applied in '$c' but IPv4 was unreachable before deny — no real IPv4 denial evidence"
    fi
  fi
  if [ -n "$valid6" ]; then
    if family_reachable "$c" "$fqdn" 6; then
      rollback_or_fail "$c" 6
    fi
    if [ "$v6_ok" = "1" ]; then
      log "VERIFIED: https://$fqdn/ unreachable over IPv6 from '$c' (reachable pre-deny)"
    else
      echo "IP6_UNEXERCISED=1" >> "$sf"
      log "NOT-EXERCISED: IPv6 deny rule applied in '$c' but IPv6 was unreachable before deny (no IPv6 route in netns) — no real IPv6 denial evidence; provide a dual-stack operator environment"
    fi
  fi
  log "cleanup: $0 off $c  (or $0 off --all)"
}

cmd_off() {
  if [ "${1:-}" = "--all" ]; then
    local rc=0
    if [ ! -d "$STATE_DIR" ]; then log "no state dir — nothing to clean"; return 0; fi
    local f name
    for f in "$STATE_DIR"/*.state; do
      [ -e "$f" ] || continue
      name="$(basename "$f" .state)"
      cmd_off "$name" || rc=1
    done
    return $rc
  fi

  local c="$1"
  local sf
  sf="$(state_file "$c")"
  if [ ! -f "$sf" ]; then
    # Crash-safe sweep: even with no state file, purge any rules carrying our
    # marker in BOTH families. Fail closed if the sweep cannot prove itself.
    if docker inspect "$c" >/dev/null 2>&1; then
      sweep_marked_rules "$c" || { err "cannot prove cleanup in '$c' (rule listing/deletion failed)"; return 1; }
      log "swept any residual marked rules in '$c' (no state file existed)"
    fi
    return 0
  fi

  require_container "$c"
  local token
  token="$(session_token "$c")"

  # Remove by spec (rule is fully identified by ip+prefix+dport+comment) — order-independent.
  # IPv4 /32 rules live in iptables; IPv6 /128 rules live in ip6tables.
  local ip removed=0 k v prefix
  while IFS='=' read -r k v; do
    case "$k" in
      IP4) prefix="/32" ;;
      IP6) prefix="/128" ;;
      *)   continue ;;   # ignore RULES/FQDN/UNEXERCISED/any unrecognised state key
    esac
    ip="$v"
    [ -n "$ip" ] || continue
    if [ "$k" = "IP6" ]; then
      if container_ip6tables "$c" -D OUTPUT -d "$ip$prefix" -p tcp --dport "$DENY_PORT" -m comment --comment "$token" -j REJECT >/dev/null 2>&1; then
        removed=$((removed+1)); log "restored  $ip$prefix tcp/$DENY_PORT inside '$c'"
      fi
    else
      if container_iptables "$c" -D OUTPUT -d "$ip$prefix" -p tcp --dport "$DENY_PORT" -m comment --comment "$token" -j REJECT >/dev/null 2>&1; then
        removed=$((removed+1)); log "restored  $ip$prefix tcp/$DENY_PORT inside '$c'"
      fi
    fi
  done < "$sf"

  # Belt-and-braces: purge any residual marked rule in either family.
  sweep_marked_rules "$c" || { err "cannot prove cleanup in '$c' (rule listing/deletion failed); state retained"; return 1; }

  # Cleanup enforcement: prove both families are marker-free before dropping state.
  local residual4 residual6
  residual4="$(list_marked_rules "$c" 4)" || { err "cannot verify IPv4 cleanup in '$c'; state retained"; return 1; }
  if [ -n "$residual4" ]; then
    err "residual IPv4 deny rule still present in '$c'; state retained"
    return 1
  fi
  residual6="$(list_marked_rules "$c" 6)" || { err "cannot verify IPv6 cleanup in '$c'; state retained"; return 1; }
  if [ -n "$residual6" ]; then
    err "residual IPv6 deny rule still present in '$c'; state retained"
    return 1
  fi

  rm -f "$sf"
  log "CLEAN: $removed rule(s) removed from '$c'; marker '$token' absent"
}

cmd_status() {
  local c="${1:-}"
  if [ -z "$c" ]; then
    if [ ! -d "$STATE_DIR" ]; then log "no active deny sessions"; return 0; fi
    local f
    for f in "$STATE_DIR"/*.state; do
      [ -e "$f" ] || continue
      log "active: $(basename "$f" .state)  $(grep -cE '^IP[46]=' "$f") ip(s)  ($(grep '^FQDN=' "$f" | cut -d= -f2))"
    done
    return 0
  fi
  require_container "$c"
  local token
  token="$(session_token "$c")"
  log "rules in '$c' carrying marker (IPv4):"
  container_iptables "$c" -S OUTPUT 2>/dev/null | grep -F -- "$token" || log "  (none)"
  if have_ip6tables "$c"; then
    log "rules in '$c' carrying marker (IPv6):"
    container_ip6tables "$c" -S OUTPUT 2>/dev/null | grep -F -- "$token" || log "  (none)"
  fi
}

cmd_verify_clean() {
  if [ ! -d "$STATE_DIR" ] || [ -z "$(ls -A "$STATE_DIR" 2>/dev/null)" ]; then
    log "CLEAN — no recorded deny sessions"
    return 0
  fi
  err "DIRTY — residual deny state:"
  ls -1 "$STATE_DIR"/*.state 2>/dev/null || true
  return 1
}

case "${1:-}" in
  on)          shift; [ $# -ge 1 ] || die "usage: $0 on <container> [fqdn]"; cmd_on "$@" ;;
  off)         shift; [ $# -ge 1 ] || die "usage: $0 off <container|--all>"; cmd_off "$@" ;;
  status)      shift; cmd_status "${1:-}" ;;
  verify-clean) cmd_verify_clean ;;
  *) die "usage: $0 {on <container> [fqdn]|off <container|--all>|status [container]|verify-clean}" ;;
esac
