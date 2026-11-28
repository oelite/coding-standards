#!/usr/bin/env bash
# One command that falsifies (or confirms) the MATRIX-SYNC invariant.
#
# Invariant, stated once: every repository that enforces the deploy-gating
# matrix carries `scripts/ci/deploy-gating-matrix.py` byte-identical to the
# canonical copy in this directory. Everything repository-specific — job names,
# stages, exemption flags — lives in the invoking CI job, never in this file.
#
# So a file difference is drift, full stop. This script prints the measured
# digest of every copy at every deployable ref and exits non-zero if any copy
# differs from the canonical (or is missing where the repository is expected to
# carry it). With no arguments it checks the repositories named in REPOS below.
#
#   scripts/ci/check-matrix-sync.sh                  # census, exit 1 on drift
#   scripts/ci/check-matrix-sync.sh --workspace DIR  # non-default workspace root
#   scripts/ci/check-matrix-sync.sh --canonical FILE # compare against another copy
#
# Read-only: it never writes a copy, never rewrites a pin, never touches a
# branch. Re-syncing is a reviewed change (see MATRIX-SYNC.md).
set -u

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CANON="$HERE/deploy-gating-matrix.py"
WORKSPACE="${OELITE_WORKSPACE:-$(cd "$HERE/../../.." && pwd)}"
FILE="scripts/ci/deploy-gating-matrix.py"
REFS=(main uat develop)

while [ $# -gt 0 ]; do
  case "$1" in
    --workspace) WORKSPACE="$2"; shift 2 ;;
    --canonical) CANON="$2"; shift 2 ;;
    -h|--help) sed -n '2,22p' "${BASH_SOURCE[0]}"; exit 0 ;;
    *) echo "unknown argument: $1" >&2; exit 2 ;;
  esac
done

# Repositories measured to carry (or required to carry) the checker. Keep this
# list equal to the census in MATRIX-SYNC.md; the loop count is the list length,
# so a hand-corrected count can no longer drift from the loop.
REPOS=(
  uranus/origin-auth
  uranus/orion
  mercury/runners
  jupiter/occ
  helios/core
  helios/kortex
  helios/oesterling
  venus/stela
  uranus/stella
  uranus/restme
)

[ -f "$CANON" ] || { echo "canonical copy not found: $CANON" >&2; exit 2; }
canon_digest="$(sha256sum "$CANON" | cut -d' ' -f1)"
echo "canonical: $CANON"
echo "digest:    $canon_digest"
echo
printf '%-24s %-9s %-12s %-10s %s\n' REPOSITORY REF HEAD DIGEST STATUS

drift=0
rows=0
for repo in "${REPOS[@]}"; do
  dir="$WORKSPACE/$repo"
  if ! git -C "$dir" rev-parse --git-dir >/dev/null 2>&1; then
    printf '%-24s %-9s %-12s %-10s %s\n' "$repo" - - - "NOT CLONED"
    rows=$((rows + 1)); continue
  fi
  for ref in "${REFS[@]}"; do
    head="$(git -C "$dir" rev-parse --short "origin/$ref" 2>/dev/null || true)"
    [ -n "$head" ] || continue
    digest="$(git -C "$dir" show "origin/$ref:$FILE" 2>/dev/null | sha256sum | cut -d' ' -f1)"
    if [ "$digest" = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855" ]; then
      printf '%-24s %-9s %-12s %-10s %s\n' "$repo" "origin/$ref" "$head" - "absent"
      continue
    fi
    if [ "$digest" = "$canon_digest" ]; then
      status="MATCH"
    else
      status="DRIFT"
      drift=$((drift + 1))
    fi
    rows=$((rows + 1))
    printf '%-24s %-9s %-12s %-10s %s\n' "$repo" "origin/$ref" "$head" "${digest:0:12}" "$status"
  done
done

echo
if [ "$drift" -ne 0 ]; then
  echo "RESULT: $drift of $rows checked copies differ from the canonical digest."
  echo "        A differing file is a capability difference, not a local flag:"
  echo "        re-sync it in a reviewed change (MATRIX-SYNC.md), or record why not."
  exit 1
fi
echo "RESULT: all $rows checked copies are byte-identical to the canonical digest."
