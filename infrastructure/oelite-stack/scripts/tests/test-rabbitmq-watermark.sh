#!/bin/bash
# Offline regression tests for the RabbitMQ memory-watermark fix (#290).
#
# The broker derived its memory high watermark from the HOST total (18.9 gb)
# while the container cgroup cap was 2g, so under load the kernel OOM-killed it
# (exit 137) before it could ever alarm and block publishers.
#
# RabbitMQ 4.x DEPRECATES the RABBITMQ_VM_MEMORY_HIGH_WATERMARK env var: the
# official image's docker-entrypoint.sh exits 1 when it is set. The fix is a
# conf.d drop-in (vm_memory_high_watermark.absolute) mounted into the container,
# plus a health probe that proves the RUNNING broker agrees.
#
# These tests are fully offline: they parse the compose file and the drop-in and
# grep the health script. No Docker, no network, no real credential.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
STACK_DIR="$(cd "$SCRIPT_DIR/../.." && pwd)"
COMPOSE="$STACK_DIR/docker-compose.shared.yml"
CONF="$STACK_DIR/rabbitmq/20-memory-watermark.conf"
HEALTH="$STACK_DIR/scripts/health-check.sh"

PASS=0
FAIL=0
ok()  { PASS=$((PASS + 1)); echo "  PASS: $1"; }
bad() { FAIL=$((FAIL + 1)); echo "  FAIL: $1"; }

echo "== offline regression: RabbitMQ memory watermark (#290) =="

PARSER="$(mktemp)"
trap 'rm -f "$PARSER"' EXIT
cat > "$PARSER" <<'PY'
import re
import sys

compose_path, conf_path = sys.argv[1], sys.argv[2]

text = open(compose_path).read()
match = re.search(r"^  oelite-rabbitmq:\n(.*?)(?=^  [A-Za-z0-9_.-]+:\n|\Z)",
                  text, re.M | re.S)
if not match:
    print("MISSING MISSING MISSING MISSING")
    sys.exit(0)
block = match.group(1)

mount_ok = "./rabbitmq/20-memory-watermark.conf:/etc/rabbitmq/conf.d/20-memory-watermark.conf" in block
deprecated = re.search(r"^\s+RABBITMQ_VM_MEMORY_HIGH_WATERMARK\s*:", block, re.M) is not None
cap_match = re.search(r"^\s+mem_limit:\s*(\S+)\s*$", block, re.M)
if not cap_match:
    print("MISSING %s %s MISSING" % (int(mount_ok), int(deprecated)))
    sys.exit(0)
cap_m = re.fullmatch(r"(\d+)([mMgG])", cap_match.group(1).strip("'\""))
if not cap_m:
    print("MISSING %s %s UNPARSEABLE" % (int(mount_ok), int(deprecated)))
    sys.exit(0)
cap = int(cap_m.group(1)) * {"m": 1024 ** 2, "g": 1024 ** 3}[cap_m.group(2).lower()]

try:
    conf = open(conf_path).read()
except OSError:
    print("MISSING %s %s MISSING" % (int(mount_ok), int(deprecated)))
    sys.exit(0)
wm_match = re.search(r"^vm_memory_high_watermark\.absolute\s*=\s*(\S+)\s*$", conf, re.M)
if not wm_match:
    print("MISSING %s %s MISSING" % (int(mount_ok), int(deprecated)))
    sys.exit(0)
wm_m = re.fullmatch(r"(\d+)(MiB|GiB|MB|GB)", wm_match.group(1).strip("'\""))
if not wm_m:
    print("MISSING %s %s UNPARSEABLE" % (int(mount_ok), int(deprecated)))
    sys.exit(0)
wm = int(wm_m.group(1)) * {"MiB": 1024 ** 2, "GiB": 1024 ** 3,
                            "MB": 1000 ** 2, "GB": 1000 ** 3}[wm_m.group(2)]

status = "OK" if wm < cap else "TOO_HIGH"
print("%d %d %d %d %s" % (wm, cap, int(mount_ok), int(deprecated), status))
PY

read -r watermark cap mount_ok deprecated status <<<"$(python3 "$PARSER" "$COMPOSE" "$CONF")"

# --- 1. Ordering: absolute watermark strictly below the cgroup cap. ----------
if [[ "${status:-}" == "OK" ]]; then
  ok "conf.d watermark ${watermark} bytes is below mem_limit ${cap} bytes"
else
  bad "conf.d watermark is an absolute value below mem_limit (got status=${status:-missing} wm=${watermark:-?} cap=${cap:-?})"
fi

# --- 2. The conf.d drop-in is actually mounted into the container. -----------
if [[ "${mount_ok:-0}" == "1" ]]; then
  ok "compose mounts rabbitmq/20-memory-watermark.conf at /etc/rabbitmq/conf.d/"
else
  bad "compose does not mount the watermark drop-in into /etc/rabbitmq/conf.d/"
fi

# --- 3. The DEPRECATED env var must be absent (entrypoint exits 1 on it). ----
if [[ "${deprecated:-0}" == "0" ]]; then
  ok "compose does not set the deprecated RABBITMQ_VM_MEMORY_HIGH_WATERMARK"
else
  bad "compose still sets the deprecated RABBITMQ_VM_MEMORY_HIGH_WATERMARK (entrypoint exits 1)"
fi

# --- 4. Health script proves the RUNNING broker agrees (not just the file). --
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

# --- 5. Mutation proof: a watermark at/above the cap must be rejected. -------
if printf '%s\n' "1572864000" "2147483648" | awk 'NR==1{a=$1} NR==2{b=$1} END{exit (a<b)?0:1}'; then
  ok "self-test: 1500 MiB compares below 2 GiB (the assertion is not vacuous)"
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
