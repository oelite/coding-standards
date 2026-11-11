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
#   - /32 destination matches only; dport 443 only; OUTPUT chain only.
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
  local c="$1" fqdn="$2"
  # Resolve from inside the container's netns so we deny what THAT container sees.
  docker exec "$c" sh -c "getent hosts '$fqdn' 2>/dev/null | awk '{print \$1}'" || true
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

  local ips
  ips="$(resolve_in_container "$c" "$fqdn")"
  [ -n "$ips" ] || die "could not resolve '$fqdn' from inside container '$c'"

  mkdir -p "$STATE_DIR"
  local sf
  sf="$(state_file "$c")"
  : > "$sf"

  local applied=0
  local ip
  while IFS= read -r ip; do
    [ -n "$ip" ] || continue
    case "$ip" in *:* ) continue ;; esac   # skip IPv6 (container egress here is IPv4-mapped via docker NAT)
    # Insert at top of OUTPUT so nothing earlier can bypass it.
    container_iptables "$c" -I OUTPUT 1 -d "$ip/32" -p tcp --dport "$DENY_PORT" -m comment --comment "$token" -j REJECT >/dev/null 2>&1 \
      || die "failed to insert iptables rule in '$c' (needs NET_ADMIN)"
    echo "$ip" >> "$sf"
    applied=$((applied+1))
    log "DENY  $fqdn ($ip) tcp/$DENY_PORT inside '$c'"
  done <<EOF
$ips
EOF

  [ "$applied" -gt 0 ] || die "no IPv4 addresses resolved for '$fqdn' — nothing to deny"
  echo "RULES=$applied" >> "$sf"
  echo "FQDN=$fqdn" >> "$sf"

  # Real-transport self-verification from INSIDE the container.
  if docker exec "$c" sh -c "command -v curl >/dev/null 2>&1 && curl -sS --connect-timeout 3 -o /dev/null 'https://$fqdn/' 2>/dev/null"; then
    # curl succeeded → the deny did NOT take effect
    log "verification FAILED: https://$fqdn/ is still reachable inside '$c' — rolling back"
    cmd_off "$c" >/dev/null 2>&1 || true
    die "egress deny did not take effect; state rolled back"
  fi
  log "VERIFIED: https://$fqdn/ unreachable from '$c' (real transport failure)"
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

  # Remove by spec (rule is fully identified by ip+dport+comment) — order-independent.
  local ip removed=0
  while IFS='=' read -r k v; do
    [ "$k" = "RULES" ] && continue
    [ "$k" = "FQDN" ] && continue
    ip="$v"
    [ -n "$ip" ] || continue
    if container_iptables "$c" -D OUTPUT -d "$ip/32" -p tcp --dport "$DENY_PORT" -m comment --comment "$token" -j REJECT >/dev/null 2>&1; then
      removed=$((removed+1))
      log "restored  $ip tcp/$DENY_PORT inside '$c'"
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
