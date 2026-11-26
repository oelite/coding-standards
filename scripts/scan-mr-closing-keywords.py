#!/usr/bin/env python3
"""Fail when an MR's commits or description carry issue-closing keywords.

Issue #224: a GitLab merge auto-closes an issue when a commit message or the MR
description contains a closing reference (``Closes #123``, ``Fixes #123``,
``Resolves #123``, or a localized equivalent). That state flip is a side
effect of the merge, not the explicit evidence-backed
``oelite-gitlab.sh issue-status <project> <iid> <agent> closed`` step the
workflow requires (GIT-WORKFLOW-STANDARDS issue-closure section, AGENTS.md
HARD GATES). This scanner makes the side effect impossible to land silently.

Modes (exactly one):

  MR mode (agents / reviewers; fetches through the wrapper, never raw curl):
      scan-mr-closing-keywords.py --project oelite/uranus/orion --mr 371
    Reads the MR description via ``oelite-gitlab.sh mr-show <project> <iid>
    --raw`` and the commit messages via ``oelite-gitlab.sh mr-commits
    <project> <iid> --raw``. The wrapper owns PAT retrieval; this scanner
    never sees a credential.

  Git-range mode (CI; offline, no token):
      scan-mr-closing-keywords.py --git-range <base>..<head>
    Scans every non-merge commit introduced by the range. CI derives the range
    from ``CI_MERGE_REQUEST_DIFF_BASE_SHA..CI_COMMIT_SHA``, which is exactly
    the commit set the merge pushes to the target branch. No network access.

  Description-file mode (hermetic tests / pre-flight):
      scan-mr-closing-keywords.py --description-file <path>

Detection follows GitLab's own closing-reference grammar: a closing keyword
(English, or a documented localized equivalent) followed by whitespace and a
``#<digits>`` reference, optionally project-qualified
(``group/project#123``). Plain mentions such as ``see #123`` or ``refs #123``
are not closing references and do not fail. References inside fenced code
blocks and inline code spans of the description are documentation and are
ignored, matching GitLab's markdown reference parsing.

Findings print the source (commit short id or description line number) and the
offending line. Commit messages and descriptions are non-secret governance
text; the scanner prints no environment, credential, or API material.

Exit codes: 0 clean, 1 findings, 2 usage/fetch failure (fail closed).
"""

from __future__ import annotations

import argparse
import json
import re
import subprocess
import sys
from pathlib import Path

# English keywords GitLab's default closing pattern recognises.
_ENGLISH = ("close", "closes", "closed", "fix", "fixes", "fixed",
            "resolve", "resolves", "resolved")
# Documented localized equivalents (GitLab instances configure localized
# closing patterns; these are the common ones for the languages this workspace
# writes in). Keep this list explicit and short: every added word widens the
# gate, and an unreviewed widening is how a control quietly stops controlling.
_LOCALIZED = (
    "schließt", "schliesst", "behebt", "behoben", "erledigt",   # de
    "ferme", "corrige", "résout", "resout",                     # fr
    "cierra", "resuelve", "fecha", "corrige",                   # es / pt
    "sluit", "fixt", "lost op",                                 # nl
    "chiude", "risolve", "corregge",                            # it
)
_KEYWORDS = tuple(dict.fromkeys(_ENGLISH + _LOCALIZED))

# keyword + whitespace + optional group/project path + #digits.
# The lookbehind stops "autofixes #1" / "prefixed #1" from matching: GitLab
# itself requires the keyword as a standalone token.
_CLOSING_RE = re.compile(
    r"(?i)(?<![0-9A-Za-z_-])(?:"
    + "|".join(re.escape(word) for word in sorted(_KEYWORDS, key=len, reverse=True))
    + r")\s+(?:[A-Za-z0-9_.\-]+(?:/[A-Za-z0-9_.\-]+)*)?#\d+"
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
    """Blank fenced blocks and inline code spans, preserving line numbers.

    GitLab does not resolve references inside code blocks or spans, so a
    documentation example such as a fenced ``Closes #123`` sample is not a
    closing reference. Lines are replaced by empty strings (never deleted) so
    reported line numbers stay accurate.
    """
    out: list[str] = []
    fence: str | None = None
    for line in text.splitlines():
        stripped = line.lstrip()
        marker = stripped[:3]
        if fence is None and marker in ("```", "~~~"):
            fence = marker
            out.append("")
            continue
        if fence is not None:
            if stripped.startswith(fence):
                fence = None
            out.append("")
            continue
        out.append(line)
    joined = "\n".join(out)
    return re.sub(r"`[^`\n]*`", "", joined)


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
    return _report(label, find_closing_keywords(strip_markdown_code(description)))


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


def _git_log_range(repo: Path, git_range: str) -> list[tuple[str, str]]:
    if ".." not in git_range:
        raise FetchError(f"--git-range must be <base>..<head>, got '{git_range}'")
    completed = subprocess.run(
        ["git", "-C", str(repo), "log", "--no-merges", "--format=%H%x1f%B%x1e", git_range],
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


def scan_git_range(repo: Path, git_range: str) -> int:
    commits = _git_log_range(repo, git_range)
    total = 0
    offending_commits = 0
    for sha, message in commits:
        found = scan_commit(sha, message)
        total += found
        offending_commits += 1 if found else 0
    print(f"[INFO] scanned {len(commits)} non-merge commit message(s) in {git_range}")
    return _summarize(total, offending_commits,
                      f"{len(commits)} non-merge commit(s)", description_flagged=False)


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
    parser.add_argument("--git-range", help="<base>..<head> commit range (CI mode)")
    parser.add_argument("--repo", default=".", help="repository for --git-range (default: .)")
    parser.add_argument("--description-file", help="scan one description file")
    args = parser.parse_args()

    try:
        if args.description_file:
            path = Path(args.description_file)
            if not path.is_file():
                print(f"[ERROR] description file not found: {path}", file=sys.stderr)
                return 2
            label = f"description {path.name}"
            count = scan_description(path.read_text(encoding="utf-8"), label=label)
            return _summarize(count, 0, "the description",
                              description_flagged=count > 0)
        if args.git_range:
            return scan_git_range(Path(args.repo), args.git_range)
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
