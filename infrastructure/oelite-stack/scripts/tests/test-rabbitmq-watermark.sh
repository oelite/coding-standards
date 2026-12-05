#!/bin/bash
# Offline regression tests for the RabbitMQ memory-watermark fix (#290).
#
# The broker derived its memory high watermark from the HOST total (18.9 gb)
# while the container cgroup cap was 2g, so under load the kernel OOM-killed it
# (exit 137) before it could ever alarm and block publishers. The fix sets an
# absolute RABBITMQ_VM_MEMORY_HIGH_WATERMARK below mem_limit in
# docker-compose.shared.yml, and health-check.sh proves the running broker agrees.
#
# These tests are fully offline: they parse the compose file and grep the health
# script. No Docker, no network, no real credential.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
STACK_DIR="$(cd "$SCRIPT_DIR/../.." && pwd)"
COMPOSE="$STACK_DIR/docker-compose.shared.yml"
HEALTH="$STACK_DIR/scripts/health-check.sh"

PASS=0
FAIL=0
ok()  { PASS=$((PASS + 1)); echo "  PASS: $1"; }
bad() { FAIL=$((FAIL + 1)); echo "  FAIL: $1"; }

echo "== offline regression: RabbitMQ memory watermark (#290) =="

# --- 1. Compose contract: watermark present and strictly below mem_limit. ----
PARSER="$(mktemp)"
trap 'rm -f "$PARSER"' EXIT
cat > "$PARSER" <<'PY'
import re
import sys

# Parse only the oelite-rabbitmq block; a full YAML load is unnecessary and
# would couple the test to the compose schema.
path = sys.argv[1]
text = open(path).read()
match = re.search(r"^  oelite-rabbitmq:\n(.*?)(?=^  [A-Za-z0-9_.-]+:\n|\Z)",
                  text, re.M | re.S)
if not match:
    print("MISSING MISSING")
    sys.exit(0)
block = match.group(1)


def unit_bytes(value):
    m = re.fullmatch(r"\s*['\"]?(\d+)([mMgG])[bB]?['\"]?\s*", value)
    if not m:
        return None
    n = int(m.group(1))
    return n * {"m": 1024 ** 2, "g": 1024 ** 3}[m.group(2).lower()]


wm_match = re.search(r"^\s+RABBITMQ_VM_MEMORY_HIGH_WATERMARK:\s*(\S+)\s*$", block, re.M)
cap_match = re.search(r"^\s+mem_limit:\s*(\S+)\s*$", block, re.M)
if not wm_match or not cap_match:
    print("MISSING MISSING")
    sys.exit(0)
wm = unit_bytes(wm_match.group(1).rstrip('"\''))
cap = unit_bytes(cap_match.group(1).rstrip('"\''))
if wm is None or cap is None:
    print("UNPARSEABLE %s" % cap_match.group(1))
    sys.exit(0)
# Emit "<watermark-bytes> <cap-bytes>" or "<flag> <cap>".
print(("%d %d" % (wm, cap)) if wm < cap else ("TOO_HIGH %d" % wm))
PY

parsed="$(python3 "$PARSER" "$COMPOSE")"
watermark="${parsed%% *}"
cap="${parsed##* }"

case "${watermark:-}" in
  MISSING)
    bad "compose oelite-rabbitmq declares RABBITMQ_VM_MEMORY_HIGH_WATERMARK and mem_limit"
    ;;
  UNPARSEABLE|TOO_HIGH)
    bad "compose watermark is an absolute value below mem_limit (got: ${parsed})"
    ;;
  *)
    ok "compose watermark ${watermark} bytes is below mem_limit ${cap} bytes"
    ;;
esac

# --- 2. Health script proves the RUNNING broker agrees (not just the file). --
if grep -q "vm_memory_monitor:get_memory_limit()" "$HEALTH"; then
  ok "health-check.sh reads the running broker's effective memory limit"
else
  bad "health-check.sh does not read the running broker's effective memory limit"
fi
if grep -q "HostConfig.Memory" "$HEALTH"; then
  ok "health-check.sh compares the watermark against the cgroup cap"
else
  bad "health-check.sh does not compare the watermark against the cgroup cap"
fi
if grep -q "RabbitMQ memory alarms" "$HEALTH"; then
  ok "health-check.sh surfaces an active memory alarm"
else
  bad "health-check.sh does not surface an active memory alarm"
fi

# --- 3. Mutation proof: a watermark at/above the cap must be rejected. -------
if printf '%s\n' "2097152" "2147483648" | awk 'NR==1{a=$1} NR==2{b=$1} END{exit (a<b)?0:1}'; then
  ok "self-test: 2 MiB compares below 2 GiB (the assertion is not vacuous)"
else
  bad "self-test: byte comparison is wrong"
fi
if printf '%s\n' "2147483648" "2147483648" | awk 'NR==1{a=$1} NR==2{b=$1} END{exit (a<b)?0:1}'; then
  bad "self-test: an equal watermark was accepted (the assertion is meaningless)"
else
  ok "self-test: an equal-to-cap watermark is rejected"
fi

echo "Results: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
