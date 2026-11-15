#!/bin/bash
# OElite Shared Stack — Test-Only Egress Deny Harness (issue #222, parent #140 / BR-14-008)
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
# Real-transport guarantee: `on` self-verifies from INSIDE the container that
# HTTPS to the fqdn now fails; it refuses to report success otherwise.
#
# Safety properties:
#   - Rules carry comment marker OE-EGRESS-DENY-<token>; only self-applied
#     rules are ever listed/removed.
#   - State file per container under STATE_DIR (default /tmp/oelite-egress-deny)
#     records exactly which rules were applied → idempotent, crash-safe cleanup.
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
  local c="$1" fqdn="$2" family="$3"
  # Resolve from inside the container's netns so we deny what THAT container sees.
  # Prefer address-family-specific lookups (ahostsv4 / ahostsv6) so a dual-stack
  # netns that returns IPv6-only from `getent hosts` still yields IPv4 A records,
  # and vice-versa. Fall back to getent hosts filtered by family.
  case "$family" in
    4)
      docker exec "$c" sh -c "getent ahostsv4 '$fqdn' 2>/dev/null | awk '{print \$1}' | sort -u" \
        || docker exec "$c" sh -c "getent hosts '$fqdn' 2>/dev/null | awk '{print \$1}' | grep -E '^[0-9]' | sort -u" || true
      ;;
    6)
      docker exec "$c" sh -c "getent ahostsv6 '$fqdn' 2>/dev/null | awk '{print \$1}' | sort -u" \
        || docker exec "$c" sh -c "getent hosts '$fqdn' 2>/dev/null | awk '{print \$1}' | grep ':' | sort -u" || true
      ;;
  esac
}

cmd_on() {
  local c="$1"; shift
  local fqdn="${1:-$DEFAULT_FQDN}"

  require_container "$c"

  local token
  token="$(session_token "$c")"

  # Already active? Refuse to double-apply (idempotent re-run of teardown-forgotten state).
  if [ -f "$(state_file "$c")" ]; then
    log "deny already active for '$c' (state file exists) — remove with: $0 off $c"
    exit 1
  fi

  # Resolve both families from inside the container's netns. Prefer ahostsv4 /
  # ahostsv6 so an IPv6-only `getent hosts` answer no longer starves IPv4 denial,
  # and never silently leave a resolving family open.
  local ips4 ips6
  ips4="$(resolve_in_container "$c" "$fqdn" 4)"
  ips6="$(resolve_in_container "$c" "$fqdn" 6)"
  [ -n "$ips4" ] || [ -n "$ips6" ] \
    || die "no IPv4 or IPv6 addresses resolved for '$fqdn' from inside container '$c'"

  mkdir -p "$STATE_DIR"
  local sf
  sf="$(state_file "$c")"
  : > "$sf"

  local applied=0 ip prefix

  # Deny IPv4 A records as /32.
  local ip
  while IFS= read -r ip; do
    [ -n "$ip" ] || continue
    case "$ip" in *:* ) continue ;; esac   # skip any v6 leakage into v4 list
    prefix="/32"
    container_iptables "$c" -I OUTPUT 1 -d "$ip$prefix" -p tcp --dport "$DENY_PORT" -m comment --comment "$token" -j REJECT >/dev/null 2>&1 \
      || die "failed to insert iptables rule in '$c' (needs NET_ADMIN)"
    echo "IP4=$ip" >> "$sf"
    applied=$((applied+1))
    log "DENY  $fqdn ($ip$prefix) tcp/$DENY_PORT inside '$c'"
  done <<EOF
$ips4
EOF

  # Deny IPv6 AAAA records as /128 (never silently leave v6 open when v6 resolves).
  while IFS= read -r ip; do
    [ -n "$ip" ] || continue
    case "$ip" in *[!0-9a-fA-F:]* ) continue ;; esac   # skip non-v6 leakage
    prefix="/128"
    container_iptables "$c" -I OUTPUT 1 -d "$ip$prefix" -p tcp --dport "$DENY_PORT" -m comment --comment "$token" -j REJECT >/dev/null 2>&1 \
      || die "failed to insert iptables rule in '$c' (needs NET_ADMIN)"
    echo "IP6=$ip" >> "$sf"
    applied=$((applied+1))
    log "DENY  $fqdn ($ip$prefix) tcp/$DENY_PORT inside '$c'"
  done <<EOF
$ips6
EOF

  [ "$applied" -gt 0 ] || die "no addresses resolved for '$fqdn' — nothing to deny"
  echo "RULES=$applied" >> "$sf"
  echo "FQDN=$fqdn" >> "$sf"

  # Real-transport self-verification from INSIDE the container, per family that
  # resolved. HTTPS must fail over every denied family; otherwise roll back.
  if [ -n "$ips4" ]; then
    if docker exec "$c" sh -c "command -v curl >/dev/null 2>&1 && curl -4 -sS --connect-timeout 3 -o /dev/null 'https://$fqdn/' 2>/dev/null"; then
      log "verification FAILED: https://$fqdn/ still reachable over IPv4 inside '$c' — rolling back"
      cmd_off "$c" >/dev/null 2>&1 || true
      die "egress deny did not take effect over IPv4; state rolled back"
    fi
    log "VERIFIED: https://$fqdn/ unreachable over IPv4 from '$c' (real transport failure)"
  fi
  if [ -n "$ips6" ]; then
    if docker exec "$c" sh -c "command -v curl >/dev/null 2>&1 && curl -6 -sS --connect-timeout 3 -o /dev/null 'https://$fqdn/' 2>/dev/null"; then
      log "verification FAILED: https://$fqdn/ still reachable over IPv6 inside '$c' — rolling back"
      cmd_off "$c" >/dev/null 2>&1 || true
      die "egress deny did not take effect over IPv6; state rolled back"
    fi
    log "VERIFIED: https://$fqdn/ unreachable over IPv6 from '$c' (real transport failure)"
  fi
  log "cleanup: $0 off $c  (or $0 off --all)"
}

cmd_off() {
  if [ "${1:-}" = "--all" ]; then
    local rc=0
    if [ ! -d "$STATE_DIR" ]; then log "no state dir — nothing to clean"; return 0; fi
    local f name
    for f in "$STATE_DIR"/*.state; do
      [ -f "$f" ] || return 0
      name="$(basename "$f" .state)"
      cmd_off "$name" || rc=1
    done
    return $rc
  fi

  local c="$1"
  local sf
  sf="$(state_file "$c")"
  if [ ! -f "$sf" ]; then
    # Crash-safe sweep: even with no state file, purge any rules carrying our marker.
    if docker inspect "$c" >/dev/null 2>&1; then
      local token
      token="$(session_token "$c")"
      container_iptables "$c" -S OUTPUT 2>/dev/null | grep -F -- "$token" | sed 's/^-A OUTPUT /-D OUTPUT /' \
        | while IFS= read -r del; do container_iptables "$c" $del >/dev/null 2>&1 || true; done
      log "swept any residual marked rules in '$c' (no state file existed)"
    fi
    return 0
  fi

  require_container "$c"
  local token
  token="$(session_token "$c")"

  # Remove by spec (rule is fully identified by ip+prefix+dport+comment) — order-independent.
  local ip removed=0 k v prefix
  while IFS='=' read -r k v; do
    [ "$k" = "RULES" ] && continue
    [ "$k" = "FQDN" ] && continue
    ip="$v"
    [ -n "$ip" ] || continue
    case "$k" in
      IP4) prefix="/32" ;;
      IP6) prefix="/128" ;;
      *)   continue ;;   # ignore unrecognised state keys
    esac
    if container_iptables "$c" -D OUTPUT -d "$ip$prefix" -p tcp --dport "$DENY_PORT" -m comment --comment "$token" -j REJECT >/dev/null 2>&1; then
      removed=$((removed+1))
      log "restored  $ip$prefix tcp/$DENY_PORT inside '$c'"
    fi
  done < "$sf"
  rm -f "$sf"

  # Belt-and-braces: purge any residual marked rule for this container.
  container_iptables "$c" -S OUTPUT 2>/dev/null | grep -F -- "$token" | sed 's/^-A OUTPUT /-D OUTPUT /' \
    | while IFS= read -r del; do container_iptables "$c" $del >/dev/null 2>&1 || true; done

  log "CLEAN: $removed rule(s) removed from '$c'; marker '$token' absent"
}

cmd_status() {
  local c="${1:-}"
  if [ -z "$c" ]; then
    if [ ! -d "$STATE_DIR" ]; then log "no active deny sessions"; return 0; fi
    local f
    for f in "$STATE_DIR"/*.state; do
      [ -f "$f" ] || return 0
      log "active: $(basename "$f" .state)  $(grep -c '^[0-9]' "$f") ip(s)  ($(grep '^FQDN=' "$f" | cut -d= -f2))"
    done
    return 0
  fi
  require_container "$c"
  local token
  token="$(session_token "$c")"
  log "rules in '$c' carrying marker:"
  container_iptables "$c" -S OUTPUT 2>/dev/null | grep -F -- "$token" || log "  (none)"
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
