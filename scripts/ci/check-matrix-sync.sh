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
#   2  the invariant is unproven: the workspace could not be resolved, a copy
#      could not be read, a repository was not cloned, or a deployable ref did
#      not resolve and is not on the known-absent allow-list below
#
# Read-only: it never writes a copy, never rewrites a pin, never touches a
# branch. Re-syncing is a reviewed change (see MATRIX-SYNC.md).
set -u -o pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CANON="$HERE/deploy-gating-matrix.py"
FILE="scripts/ci/deploy-gating-matrix.py"
REFS=(main uat develop)
WORKSPACE="${OELITE_WORKSPACE:-}"

while [ $# -gt 0 ]; do
  case "$1" in
    --workspace) WORKSPACE="$2"; shift 2 ;;
    --canonical) CANON="$2"; shift 2 ;;
    -h|--help) awk 'NR >= 2 && /^set / { exit } NR >= 2 { print }' "${BASH_SOURCE[0]}"; exit 0 ;;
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

# Repo:ref combinations that are legitimately absent, i.e. the branch does not
# exist ON THE REMOTE. From inside a clone, "this repository never had the
# branch" and "this clone never fetched it" look identical, so a bare `continue`
# used to drop the ref out of the denominator with no trace: 27 measured copies
# were reported as "all compared copies match" with three refs silently gone.
# Only combinations listed here may be skipped. Anything else that does not
# resolve is counted, printed as UNRESOLVED, and makes the census exit 2.
#
# Verified 2026-12-04 with `git ls-remote --heads origin` per repository (the
# remote, not the local clone — a local gap is not evidence of absence):
#
#   uranus/orion       heads: develop, uat          (no main)
#   helios/core        heads: develop, main         (no uat)
#   helios/oesterling  heads: develop, main         (no uat)
#   venus/stela        heads: develop, main         (no uat)
#   uranus/stella      heads: develop, main         (no uat)
#   uranus/restme      heads: develop, main         (no uat)
#
# This list is a dated assertion, not a live probe: re-verify it with the same
# `ls-remote` command when the promotion topology changes. If a listed branch is
# created and fetched, the entry simply stops matching and the ref is measured.
KNOWN_ABSENT_REF=(
  uranus/orion:main
  helios/core:uat
  helios/oesterling:uat
  venus/stela:uat
  uranus/stella:uat
  uranus/restme:uat
)

ref_is_known_absent() {   # $1 = repo, $2 = ref
  local key="$1:$2" entry
  for entry in "${KNOWN_ABSENT_REF[@]}"; do
    [ "$entry" = "$key" ] && return 0
  done
  return 1
}

# The summary prints the allow-list itself, not just a count, so a reader can see
# the policy and which entries were exempted this run. Without it "known-absent"
# is a label with no visible scope — the same untraceable number, one level up.
print_known_absent_allowlist() {
  local entry
  echo "        known-absent allow-list (repo:ref; a dated assertion — re-verify when"
  echo "        the promotion topology changes):"
  for entry in "${KNOWN_ABSENT_REF[@]}"; do
    case " $exempted_refs " in
      *" $entry "*) echo "          $entry   [exempted this run]" ;;
      *)            echo "          $entry" ;;
    esac
  done
}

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
if ! canon_digest="$(sha256sum "$CANON" | cut -d' ' -f1)" || [ -z "$canon_digest" ]; then
  echo "[FAIL] canonical copy could not be read: $CANON" >&2
  echo "       An unreadable canonical would make every copy look like drift." >&2
  exit 2
fi
echo "workspace: $WORKSPACE"
echo "canonical: $CANON"
echo "digest:    $canon_digest"
echo
printf '%-24s %-14s %-12s %-14s %s\n' REPOSITORY REF HEAD DIGEST STATUS

drift=0; compared=0; matched=0; absent=0; uncloned=0; notfound=0
refs_known_absent=0; refs_unresolved=0; unreadable=0
exempted_refs=""    # space-delimited repo:ref pairs skipped this run, for the summary
for repo in "${REPOS[@]}"; do
  dir="$WORKSPACE/$repo"
  if ! git -C "$dir" rev-parse --git-dir >/dev/null 2>&1; then
    printf '%-24s %-14s %-12s %-14s %s\n' "$repo" - - - "NOT CLONED"
    uncloned=$((uncloned + 1)); continue
  fi
  repo_present=0
  for ref in "${REFS[@]}"; do
    if ! head="$(git -C "$dir" rev-parse --short "origin/$ref" 2>/dev/null)"; then
      # The ref does not resolve. Only a ref asserted absent on the remote may be
      # skipped; every other one is an unproven measurement and is counted here.
      if ref_is_known_absent "$repo" "$ref"; then
        printf '%-24s %-14s %-12s %-14s %s\n' "$repo" "origin/$ref" - - "known-absent"
        refs_known_absent=$((refs_known_absent + 1))
        exempted_refs="$exempted_refs $repo:$ref"
      else
        printf '%-24s %-14s %-12s %-14s %s\n' "$repo" "origin/$ref" - - "UNRESOLVED"
        # A deployable ref that neither resolves nor appears on the allow-list
        # is an unproven measurement: name the repo:ref pair, then count it so
        # the rest of the census is still reported before the exit-2 verdict.
        echo "[FAIL] $repo: origin/$ref does not resolve and is not on the" >&2
        echo "       known-absent allow-list; the invariant is unproven." >&2
        refs_unresolved=$((refs_unresolved + 1))
      fi
      continue
    fi
    if ! git -C "$dir" cat-file -e "origin/$ref:$FILE" 2>/dev/null; then
      printf '%-24s %-14s %-12s %-14s %s\n' "$repo" "origin/$ref" "$head" - "absent"
      absent=$((absent + 1)); continue
    fi
    repo_present=$((repo_present + 1))
    # Hash the blob through a pipeline whose failure is visible (pipefail above).
    # Without it a failed `git show` hashes empty input and the empty-input
    # digest is then reported as DRIFT — a read failure sent to someone who would
    # go looking for a re-sync that was never needed.
    if ! blob_sha="$(git -C "$dir" show "origin/$ref:$FILE" 2>/dev/null | sha256sum)"; then
      printf '%-24s %-14s %-12s %-14s %s\n' "$repo" "origin/$ref" "$head" - "READ FAILED"
      unreadable=$((unreadable + 1)); continue
    fi
    digest="${blob_sha%% *}"
    compared=$((compared + 1))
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
     "$refs_known_absent known-absent-by-policy, $refs_unresolved unresolved-ref," \
     "$unreadable unreadable, $uncloned not cloned, $notfound cloned-but-carrying-nothing"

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
if [ "$refs_unresolved" -ne 0 ] || [ "$unreadable" -ne 0 ] || [ "$uncloned" -ne 0 ] || [ "$notfound" -ne 0 ] || [ "$absent" -ne 0 ]; then
  echo "RESULT [PARTIAL]: $matched of $compared compared copies match, but the census is incomplete:"
  if [ "$refs_unresolved" -ne 0 ]; then
    echo "        $refs_unresolved ref(s) did not resolve and are not on the known-absent"
    echo "        allow-list; a ref that does not resolve is not a measurement."
  fi
  if [ "$unreadable" -ne 0 ]; then
    echo "        $unreadable copy(ies) exist but could not be read."
  fi
  if [ "$uncloned" -ne 0 ]; then
    echo "        $uncloned repository(ies) are not cloned."
  fi
  if [ "$notfound" -ne 0 ]; then
    echo "        $notfound repository(ies) carry no checker at all."
  fi
  if [ "$absent" -ne 0 ]; then
    echo "        $absent copy(ies) are absent on a resolving ref where others carry the"
    echo "        file; a snapshot cannot tell 'not yet promoted' from 'deleted', so the"
    echo "        invariant is unproven here, not satisfied."
  fi
  if [ "$refs_known_absent" -ne 0 ]; then
    echo "        $refs_known_absent ref(s) were skipped as known-absent by policy:"
    print_known_absent_allowlist
  fi
  echo "        exit 2 means 'cannot prove', never 'true'."
  exit 2
fi
echo "RESULT: all $compared compared copies are byte-identical to the canonical digest."
if [ "$refs_known_absent" -ne 0 ]; then
  echo "        ($refs_known_absent ref(s) skipped as known-absent by policy.)"
  print_known_absent_allowlist
fi
exit 0
