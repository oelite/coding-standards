#!/usr/bin/env python3
"""Fail when an MR's commits or description carry issue-closing keywords.

Issue #224: a GitLab merge auto-closes an issue when a commit message or the MR
description contains a closing reference. GitLab's own extractor
(``lib/gitlab/closing_issue_extractor.rb``) scans the **RAW** message with the
configured ``issue_closing_pattern`` — it has no markdown awareness, so a
closing keyword inside a fenced block or inline code span of a description DOES
auto-close the issue. This scanner mirrors that raw-text behaviour (never
strips fences) so a fenced example cannot become a false clean.

The detector is a SUPERSET of GitLab's default pattern family (narrowed only
by the requirement-ID namespace exclusion below):

  (?i)\\b(?:close[sd]?|closing|fix(?:e[sd]|ing)?|resolve[sd]?|resolving|
          implement(?:s|ed|ing)?)\\b:?\\s+(?:issues?\\s+)?
          (?:group/project#?\\d+|#\\d+|URL|JIRA-KEY-\\d+)

- optional colon (``Closes: #1``),
- ``-ing`` forms (``Closing``/``Fixing``/``Resolving``/``Implementing``),
- ``Implement*``, and the ``issues?`` interlude (``Closes issues #1``),
- full issue URLs (``Closes https://…/issues/1``),
- ``\\b`` word boundaries, so ``auto-fix #1`` and ``hot-fix #1`` are caught —
  GitLab's ``\\b`` matches a keyword directly after ``-``.
- the rulebook ID namespace is NOT a tracker key: ``BR-NN`` (document) and
  ``BR-NN-NNN`` (rule) are business-rule citations this workspace requires in
  commit messages, and issues are referenced as ``#NNN`` only
  (coding-standards#250, origin-auth#2035). The JIRA branch also consumes the
  WHOLE token, so ``BR-10-064`` can never match as the prefix ``BR-10``.
Localized equivalents are added on top; over-detection fails closed, which is
the safe direction for a governance gate.

Modes (exactly one):

  MR mode (agents / reviewers; fetches through the wrapper, never raw curl):
      scan-mr-closing-keywords.py --project oelite/uranus/orion --mr 371
    Reads the MR description via ``oelite-gitlab.sh mr-show <project> <iid>
    --raw`` and the commit messages via ``oelite-gitlab.sh mr-commits
    <project> <iid> --raw``. The wrapper owns PAT retrieval; this scanner
    never sees a credential.

  Git-range mode (CI; offline, no token):
      scan-mr-closing-keywords.py --git-range <base>..<head>
    Scans every commit introduced by the range. ``--include-merges`` also
    scans merge commits — required on branch pipelines, where the merge-push
    commit itself is the only evidence of a squashed description.

  Description-file mode (hermetic tests / pre-flight):
      scan-mr-closing-keywords.py --description-file <path>

Plain mentions such as ``see #123`` or ``refs #123`` are not closing references
and do not fail. Findings print the source (commit short id or description line)
and the offending line. Commit messages and descriptions are non-secret
governance text; the scanner prints no environment, credential, or API material.

Exit codes: 0 clean, 1 findings, 2 usage/fetch failure (fail closed).
"""

from __future__ import annotations

import argparse
import json
import re
import subprocess
import sys
from pathlib import Path

# GitLab's default closing-pattern keyword family (config/gitlab.yml.example),
# with the -ing forms and Implement* that the shipped regex also matches.
_ENGLISH_FORMS = (
    "close", "closes", "closed", "closing",
    "fix", "fixes", "fixed", "fixing",
    "resolve", "resolves", "resolved", "resolving",
    "implement", "implements", "implemented", "implementing",
)
# Documented localized equivalents (GitLab instances configure localized
# closing patterns; these are the common ones for the languages this workspace
# writes in). Every added word widens the gate; an unreviewed widening is how a
# control quietly stops controlling, so keep the list explicit and short.
_LOCALIZED = (
    "schließt", "schliesst", "behebt", "behoben", "erledigt",   # de
    "ferme", "corrige", "résout", "resout",                     # fr
    "cierra", "resuelve", "fecha", "corrige",                   # es / pt
    "sluit", "fixt", "lost op",                                 # nl
    "chiude", "risolve", "corregge",                            # it
)
_KEYWORDS = tuple(dict.fromkeys(_ENGLISH_FORMS + _LOCALIZED))

# The workspace's requirement/rule ID namespaces (documented in
# 6_documentation_standards/REQUIREMENTS-AUTHORITY.md, DOC-STANDARDS.md and the
# issue templates). These are CITATIONS, not tracker keys: GitLab only auto-closes
# on `#NNN`, `group/project#NNN` or an issue URL, so a `BR-`/`US-`/`BUG-` ID after
# a closing verb can never close an issue — but the JIRA-key branch of the detector
# read it as one (coding-standards#288). Each entry pins the DOCUMENTED arity so a
# genuine generic key of another shape (e.g. BR-123, TASK-1991, PROJ-123) stays caught.
_REQUIREMENT_ID_SHAPES = (
    r"BR-\d{2}(?:-\d{3})?",   # BR-NN document, BR-NN-NNN rule  (#250)
    r"US-\d{3,4}",            # US-XXX / US-NNNN user story
    r"AC-\d{3}",              # AC-NNN acceptance criterion
    r"BUG-\d{3,4}",           # BUG-XXX bug issue
    r"TASK-\d{2,3}",          # TASK-NN / TASK-NNN task issue
    r"FR-\d{3}",              # FR-NNN functional requirement
    r"NFR-\d{3}",             # NFR-NNN nonfunctional requirement
    r"OE-\d{3}",              # OE-XXX OElite issue reference
)
_REQUIREMENT_ID_EXCLUSION = r"(?!(?:" + "|".join(_REQUIREMENT_ID_SHAPES) + r")\b)"

# keyword + optional colon + spaces + optional "issues?" + reference.
# `\b` (not a lookbehind excluding '-') mirrors the extractor, so "auto-fix"
# and "hot-fix" are caught. Spaces are literal `[ \t]+`, mirroring the
# extractor's ` +`: a keyword separated from its reference by a newline is not
# a closing reference in GitLab either.
_CLOSING_RE = re.compile(
    r"(?i)\b(?:"
    + "|".join(sorted(map(re.escape, _KEYWORDS), key=len, reverse=True))
    + r")\b:?[ \t]+(?:issues?[ \t]+)?(?:"
    + r"https?://[^\s>]+/(?:issues|work_items)/\d+"      # full issue URL
    + r"|(?:[A-Za-z0-9_.\-]+(?:/[A-Za-z0-9_.\-]+)*)?#\d+"  # #123 / grp/proj#123
    # JIRA-style key, with evidence-derived guards (coding-standards#250,
    # origin-auth#2035, coding-standards#288):
    # (1) the workspace's requirement/rule ID namespaces (_REQUIREMENT_ID_SHAPES)
    #     are NOT tracker keys;
    # (2) the match must consume the WHOLE token, so the first segment of a
    #     multi-segment ID can never be reported as a prefix-only key (the
    #     pre-fix under-match) — `US-1005` cannot match as `US-10`.
    # A genuine single-segment key such as BR-123, PROJ-123 or TASK-1991 stays
    # caught (fail closed).
    + r"|" + _REQUIREMENT_ID_EXCLUSION + r"[A-Z][A-Z0-9_]+-\d+(?![-\w])"
    + r")"
)


class FetchError(Exception):
    """Wrapper invocation failed; the message carries the wrapper diagnostic."""


def _wrapper_path(explicit: str | None) -> Path:
    if explicit:
        return Path(explicit)
    return Path(__file__).resolve().parent / "oelite-gitlab.sh"


def _run_wrapper(wrapper: Path, *args: str) -> str:
    if not wrapper.is_file():
        raise FetchError(f"wrapper not found: {wrapper}")
    completed = subprocess.run(
        [str(wrapper), *args], capture_output=True, text=True, check=False
    )
    if completed.returncode != 0:
        detail = (completed.stderr or completed.stdout or "").strip()
        raise FetchError(
            f"wrapper {' '.join(args[:2])} failed (exit {completed.returncode}): {detail}"
        )
    return completed.stdout


def strip_markdown_code(text: str) -> str:
    """Removed: GitLab scans the RAW description for closing references.

    Kept as a deprecated shim so any external caller that imported it still
    runs — it is now an identity transform. Fenced blocks and inline code spans
    are NOT documentation for closing extraction: a keyword inside them still
    auto-closes the issue at merge (F2, Maya review 134385).
    """
    return text


def find_closing_keywords(text: str) -> list[tuple[int, int, str]]:
    """Return ``(line_number, column, line_text)`` for each closing reference.

    ``column`` is the 1-based start of the matched reference. Multiple matches
    on one line are reported once per line (the line is the actionable unit).
    """
    findings: list[tuple[int, int, str]] = []
    seen_lines: set[int] = set()
    for number, line in enumerate(text.splitlines(), start=1):
        match = _CLOSING_RE.search(line)
        if match is None or number in seen_lines:
            continue
        seen_lines.add(number)
        findings.append((number, match.start() + 1, line.strip()))
    return findings


def _report(source: str, findings: list[tuple[int, int, str]]) -> int:
    for line_number, column, line in findings:
        print(
            f"[CLOSING-KEYWORD] {source} line {line_number} col {column}: {line}",
            file=sys.stderr,
        )
    return len(findings)


def scan_description(description: str, label: str = "description") -> int:
    # Raw text, exactly like GitLab's extractor: no fence or code-span stripping.
    return _report(label, find_closing_keywords(description))


def scan_commit(sha: str, message: str) -> int:
    short = sha[:10]
    return _report(f"commit {short}", find_closing_keywords(message))


def scan_mr(project: str, mr_iid: str, wrapper: Path) -> int:
    commits_raw = _run_wrapper(wrapper, "mr-commits", project, mr_iid, "--raw")
    description_raw = _run_wrapper(wrapper, "mr-show", project, mr_iid, "--raw")
    try:
        commits = json.loads(commits_raw)
        mr = json.loads(description_raw)
    except ValueError as error:
        raise FetchError(f"unparseable wrapper output: {error}") from None
    if not isinstance(commits, list) or not isinstance(mr, dict):
        raise FetchError("unexpected wrapper response shape (fail closed)")

    total = 0
    offending_commits = 0
    for commit in commits:
        if not isinstance(commit, dict):
            raise FetchError("unexpected commit entry shape (fail closed)")
        sha = str(commit.get("id") or commit.get("short_id") or "unknown")
        message = str(commit.get("message") or commit.get("title") or "")
        found = scan_commit(sha, message)
        total += found
        offending_commits += 1 if found else 0

    description = mr.get("description") or ""
    description_findings = scan_description(description)
    total += description_findings

    print(
        f"[INFO] scanned {len(commits)} commit message(s) + MR description "
        f"for !{mr_iid} in {project}"
    )
    return _summarize(total, offending_commits,
                      f"{len(commits)} commit(s) + the MR description",
                      description_flagged=description_findings > 0)


def _git_log_range(repo: Path, git_range: str, include_merges: bool) -> list[tuple[str, str]]:
    if ".." not in git_range and "!" not in git_range[-3:]:
        raise FetchError(
            f"--git-range must be <base>..<head> or <sha>^! (single-commit shape), got '{git_range}'"
        )
    log_args = ["--no-merges"] if not include_merges else []
    completed = subprocess.run(
        ["git", "-C", str(repo), "log", *log_args, "--format=%H%x1f%B%x1e", git_range],
        capture_output=True, text=True, check=False,
    )
    if completed.returncode != 0:
        detail = (completed.stderr or completed.stdout or "").strip()
        raise FetchError(f"git log {git_range} failed: {detail}")
    commits: list[tuple[str, str]] = []
    for record in completed.stdout.split("\x1e"):
        record = record.strip("\n")
        if not record.strip():
            continue
        sha, _, message = record.partition("\x1f")
        commits.append((sha.strip(), message.rstrip("\n")))
    return commits


def scan_git_range(repo: Path, git_range: str, include_merges: bool = False) -> int:
    commits = _git_log_range(repo, git_range, include_merges)
    total = 0
    offending_commits = 0
    for sha, message in commits:
        found = scan_commit(sha, message)
        total += found
        offending_commits += 1 if found else 0
    shape = "commit" if include_merges else "non-merge commit"
    print(f"[INFO] scanned {len(commits)} {shape}(s) in {git_range}")
    return _summarize(total, offending_commits,
                      f"{len(commits)} {'commit' if include_merges else 'non-merge commit'}(s)",
                      description_flagged=False)


def _summarize(total: int, offending_commits: int, scanned_label: str,
               description_flagged: bool) -> int:
    if total == 0:
        print(f"[PASS] no closing-keyword references in {scanned_label}")
        return 0
    parts = [f"{total} closing-keyword reference(s)"]
    if offending_commits:
        parts.append(f"{offending_commits} offending commit(s)")
    if description_flagged:
        parts.append("MR description")
    print(
        "[FAIL] " + ", ".join(parts) + " found. Issue closure must be the explicit "
        "`issue-status <project> <iid> <agent> closed` step after merge "
        "verification (GIT-WORKFLOW-STANDARDS; AGENTS.md HARD GATES).",
        file=sys.stderr,
    )
    return 1


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--project", help="GitLab project path (MR mode)")
    parser.add_argument("--mr", help="merge request IID (MR mode)")
    parser.add_argument("--wrapper", help="path to oelite-gitlab.sh (MR mode)")
    parser.add_argument("--git-range", help="<base>..<head> or <sha>^! commit range (CI mode)")
    parser.add_argument("--repo", default=".", help="repository for --git-range (default: .)")
    parser.add_argument("--include-merges", action="store_true",
                        help="also scan merge commits (branch pipelines: merge-push shape)")
    parser.add_argument("--description-file", help="scan one description file")
    args = parser.parse_args()

    try:
        if args.description_file:
            path = Path(args.description_file)
            if not path.is_file():
                print(f"[ERROR] description file not found: {path}", file=sys.stderr)
                return 2
            label = f"description {path.name}"
            # RAW body: GitLab's extractor has no markdown awareness, so fences
            # and inline code spans are scanned like any other text (F2).
            count = scan_description(path.read_text(encoding="utf-8"), label=label)
            return _summarize(count, 0, "the description",
                              description_flagged=count > 0)
        if args.git_range:
            return scan_git_range(Path(args.repo), args.git_range, args.include_merges)
        if args.project or args.mr:
            if not args.project or not args.mr:
                print("[ERROR] MR mode requires both --project and --mr", file=sys.stderr)
                return 2
            return scan_mr(args.project, args.mr, _wrapper_path(args.wrapper))
        print(
            "[ERROR] choose one mode: --project/--mr, --git-range, or "
            "--description-file",
            file=sys.stderr,
        )
        return 2
    except FetchError as error:
        print(f"[ERROR] {error}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    raise SystemExit(main())
