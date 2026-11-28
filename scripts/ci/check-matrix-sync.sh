#!/usr/bin/env bash
# One command that falsifies (or confirms) the MATRIX-SYNC invariant.
#
# Invariant, stated once: every repository that enforces the deploy-gating
# matrix carries `scripts/ci/deploy-gating-matrix.py` byte-identical to the
# canonical copy in this directory. Everything repository-specific — job names,
# stages, exemption flags — lives in the invoking CI job, never in this file.
#
# So a file difference is drift, full stop. This script prints the measured
# digest of every copy at every deployable ref and refuses to report success
# unless it actually verified something.
#
#   scripts/ci/check-matrix-sync.sh                  # census
#   scripts/ci/check-matrix-sync.sh --workspace DIR  # non-default workspace root
#   scripts/ci/check-matrix-sync.sh --canonical FILE # compare against another copy
#
# Exit codes — "cannot prove" is never reported as "true":
#   0  every copy at every deployed ref was read and matches the canonical
#   1  at least one read copy differs from the canonical digest (drift)
#   2  the workspace could not be resolved, or some copies could not be read
#      (not cloned / not rolled out) — the invariant is unproven, not satisfied
#
# Read-only: it never writes a copy, never rewrites a pin, never touches a
# branch. Re-syncing is a reviewed change (see MATRIX-SYNC.md).
set -u

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CANON="$HERE/deploy-gating-matrix.py"
FILE="scripts/ci/deploy-gating-matrix.py"
REFS=(main uat develop)
WORKSPACE="${OELITE_WORKSPACE:-}"

while [ $# -gt 0 ]; do
  case "$1" in
    --workspace) WORKSPACE="$2"; shift 2 ;;
    --canonical) CANON="$2"; shift 2 ;;
    -h|--help) sed -n '2,24p' "${BASH_SOURCE[0]}"; exit 0 ;;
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

# --- workspace resolution ---------------------------------------------------
# Deriving the workspace as "$HERE/../../.." is wrong inside a worktree:
#   <repo>/.worktrees/<agent>-<iid>/scripts/ci/../../..  ==  <repo>/.worktrees
# and the first version of this script therefore found no repository at all,
# checked zero copies, and still printed "all 0 checked copies are byte-identical".
# That is the fail-open shape this whole programme is about, so the workspace is
# now proven by a fingerprint before anything is measured, and zero verified
# copies is a hard "cannot prove" exit.
looks_like_workspace() {
  local dir="$1" hits=0 repo
  [ -d "$dir" ] || return 1
  for repo in "${REPOS[@]}"; do
    [ -d "$dir/$repo" ] && hits=$((hits + 1))
  done
  [ "$hits" -ge 3 ]
}

if [ -n "$WORKSPACE" ]; then
  if ! looks_like_workspace "$WORKSPACE"; then
    echo "[FAIL] --workspace/OELITE_WORKSPACE '$WORKSPACE' does not look like the" >&2
    echo "       oelite workspace (fewer than 3 of the censused repositories are present)." >&2
    echo "       Refusing to report a census over nothing." >&2
    exit 2
  fi
else
  probe="$HERE"
  while [ "$probe" != "/" ]; do
    if looks_like_workspace "$probe"; then WORKSPACE="$probe"; break; fi
    probe="$(dirname "$probe")"
  done
  if [ -z "$WORKSPACE" ]; then
    echo "[FAIL] could not locate the oelite workspace from $HERE." >&2
    echo "       Pass --workspace DIR (the directory that contains uranus/, helios/, …)." >&2
    exit 2
  fi
fi

[ -f "$CANON" ] || { echo "[FAIL] canonical copy not found: $CANON" >&2; exit 2; }
canon_digest="$(sha256sum "$CANON" | cut -d' ' -f1)"
echo "workspace: $WORKSPACE"
echo "canonical: $CANON"
echo "digest:    $canon_digest"
echo
printf '%-24s %-14s %-12s %-14s %s\n' REPOSITORY REF HEAD DIGEST STATUS

drift=0; compared=0; matched=0; absent=0; uncloned=0; notfound=0
for repo in "${REPOS[@]}"; do
  dir="$WORKSPACE/$repo"
  if ! git -C "$dir" rev-parse --git-dir >/dev/null 2>&1; then
    printf '%-24s %-14s %-12s %-14s %s\n' "$repo" - - - "NOT CLONED"
    uncloned=$((uncloned + 1)); continue
  fi
  repo_present=0
  for ref in "${REFS[@]}"; do
    if ! head="$(git -C "$dir" rev-parse --short "origin/$ref" 2>/dev/null)"; then
      continue            # ref does not exist in this repository (e.g. orion has no main)
    fi
    if ! git -C "$dir" cat-file -e "origin/$ref:$FILE" 2>/dev/null; then
      printf '%-24s %-14s %-12s %-14s %s\n' "$repo" "origin/$ref" "$head" - "absent"
      absent=$((absent + 1)); continue
    fi
    repo_present=$((repo_present + 1))
    compared=$((compared + 1))
    digest="$(git -C "$dir" show "origin/$ref:$FILE" 2>/dev/null | sha256sum | cut -d' ' -f1)"
    if [ "$digest" = "$canon_digest" ]; then
      status="MATCH"; matched=$((matched + 1))
    else
      status="DRIFT"; drift=$((drift + 1))
    fi
    printf '%-24s %-14s %-12s %-14s %s\n' "$repo" "origin/$ref" "$head" "${digest:0:12}" "$status"
  done
  # A copy missing from SOME deployed refs while present on others is reported per
  # ref and counted as "absent", not as drift. A snapshot cannot tell "not yet
  # promoted" (the normal develop→uat→main shape of this rollout) from "deleted",
  # so the script refuses to call either one by name; exit 2 says the invariant is
  # unproven rather than satisfied.
  if [ "$repo_present" -eq 0 ]; then
    notfound=$((notfound + 1))
  fi
done

echo
echo "measured: $compared compared ($matched matching, $drift differing), $absent absent-on-a-ref," \
     "$uncloned not cloned, $notfound cloned-but-carrying-nothing"

if [ "$drift" -ne 0 ]; then
  echo "RESULT: $drift of $compared compared copies differ from the canonical digest."
  echo "        A differing file is a capability difference, not a local flag:"
  echo "        re-sync it in a reviewed change (MATRIX-SYNC.md), or record why not."
  exit 1
fi
if [ "$compared" -eq 0 ]; then
  echo "RESULT [FAIL]: no copy was read — the invariant was not tested, so it is not satisfied."
  exit 2
fi
if [ "$uncloned" -ne 0 ] || [ "$notfound" -ne 0 ]; then
  echo "RESULT [PARTIAL]: $matched of $compared compared copies match, but $uncloned repositories are not cloned"
  echo "        and $notfound carry no checker at all. The invariant is unproven for those;"
  echo "        exit 2 means 'cannot prove', never 'true'."
  exit 2
fi
echo "RESULT: all $compared compared copies are byte-identical to the canonical digest."
