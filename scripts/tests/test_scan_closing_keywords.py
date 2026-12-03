#!/usr/bin/env python3
"""Offline tests for the closing-keyword scanner (#224).

Fixture convention: every closing reference below uses the fake issue number
999999 and is marked as a fixture. These literals live in a test FILE; the CI
gate scans commit MESSAGES, so a fixture here can never trip the gate on the
change that introduces it.

Parity contract (Maya review 134385, F1–F3): the detector must be a strict
SUPERSET of GitLab's `lib/gitlab/closing_issue_extractor.rb` default pattern
family, which scans RAW text with no markdown awareness. One test per
GitLab-honoured form; a fenced or inline-code description line must FAIL (F2),
and `-`-adjacent keywords (`auto-fix`, `hot-fix`) must be caught (F3).

Mutation hook: set CLOSING_SCANNER_PATH to point this suite at any other
scanner build (e.g. the pre-fix implementation) — every test below then runs
against that build, which is how the mutation evidence in issue #224 is
produced: old scanner fails these tests, new scanner passes them.
"""

import importlib.util
import json
import os
import subprocess
import sys
import tempfile
import textwrap
import unittest
from pathlib import Path

SCRIPTS = Path(__file__).resolve().parents[1]
SCANNER = Path(os.environ.get("CLOSING_SCANNER_PATH")
               or (SCRIPTS / "scan-mr-closing-keywords.py"))


def _load_scanner():
    spec = importlib.util.spec_from_file_location("closing_scanner", SCANNER)
    module = importlib.util.module_from_spec(spec)
    assert spec.loader is not None
    spec.loader.exec_module(module)
    return module


scanner = _load_scanner()

# Fixture-only closing references (fake issue number, never a real issue).
EN_CLOSE = "Closes #999999"
EN_FIX = "fixes #999999"
EN_RESOLVE = "Resolved #999999"
DE_CLOSE = "schließt #999999"
FR_FIX = "corrige #999999"
CROSS_PROJECT = "Closes group/project#999999"


class GitLabFormParityTests(unittest.TestCase):
    """F1: one test per GitLab-valid closing form (extractor semantics)."""

    def _assert_one(self, text):
        findings = scanner.find_closing_keywords(text)
        self.assertEqual(len(findings), 1, findings)
        self.assertIn("999999", findings[0][2])

    def test_base_forms(self):
        for text in (EN_CLOSE, EN_FIX, EN_RESOLVE, "Closed #999999",
                     "fix #999999", "resolve #999999"):
            with self.subTest(text=text):
                self._assert_one(text)

    def test_optional_colon_form(self):
        self._assert_one("Closes: #999999")

    def test_ing_forms(self):
        for text in ("Closing #999999", "Fixing #999999",
                     "Resolving #999999", "Implementing #999999"):
            with self.subTest(text=text):
                self._assert_one(text)

    def test_implement_forms(self):
        for text in ("Implements #999999", "Implemented #999999",
                     "implement #999999"):
            with self.subTest(text=text):
                self._assert_one(text)

    def test_issues_interlude(self):
        for text in ("Closes issues #999999", "closes issue #999999"):
            with self.subTest(text=text):
                self._assert_one(text)

    def test_full_issue_url(self):
        self._assert_one(
            "Closes https://code.phanes.ltd/oelite/x/y/issues/999999")

    def test_work_item_url(self):
        self._assert_one(
            "Closes https://code.phanes.ltd/oelite/x/y/work_items/999999")

    def test_dash_adjacent_keywords(self):
        # F3: GitLab's `\b` matches a keyword directly after '-'.
        for text in ("auto-fix #999999", "hot-fix #999999"):
            with self.subTest(text=text):
                self._assert_one(text)

    def test_cross_project_reference(self):
        self._assert_one(CROSS_PROJECT)

    def test_jira_style_key(self):
        self._assert_one("Closes FIXIT-999999")

    def test_localized_keywords(self):
        for text in (DE_CLOSE, FR_FIX):
            with self.subTest(text=text):
                self._assert_one(text)

    def test_case_insensitive(self):
        self._assert_one("CLOSES #999999")


class NonClosingReferenceTests(unittest.TestCase):
    """Mentions GitLab does NOT auto-close on must not fail the gate."""

    def test_plain_references_are_not_closing(self):
        for text in (
            "see #999999",
            "refs #999999",
            "part of #999999",
            "addresses #999999",
            "autofixes #999999",   # 'fixes' inside a word: no boundary
            "prefixes #999999",
            "fixes#999999",        # no space: extractor requires ' +'
            "Closes issue without a ref",
            "Closes #X",
        ):
            with self.subTest(text=text):
                self.assertEqual(scanner.find_closing_keywords(text), [])

    def test_non_issue_url_is_not_closing(self):
        # A URL without an issues path cannot resolve to an issue.
        self.assertEqual(scanner.find_closing_keywords(
            "Closes https://code.phanes.ltd/oelite/x/y/-/merge_requests/1"), [])


class RulebookNamespaceExclusionTests(unittest.TestCase):
    """#250 / origin-auth#2035: rulebook IDs are citations, not tracker keys.

    The pre-fix scanner read `BR-10` out of `BR-10-064` and failed the gate on
    commits that cite a business rule after a closing verb — normal prose in
    this workspace, where the rulebook mandates rule citations and issues are
    closed as ``#NNN`` only. The exclusion is shape-based (``BR-NN`` document /
    ``BR-NN-NNN`` rule) and the JIRA branch consumes the whole token, so a
    multi-segment ID can never be reported as its first segment.
    """

    def test_rulebook_rule_id_after_closing_keyword_is_not_a_reference(self):
        for text in (
            "Close BR-21-034 content-store obligation records and gate one-time-page reads",
            "Fixes BR-13-018 classification records",
            "Implements BR-10-064 (first-party-token-transport-mode) for the token-issuing",
            "Closes: BR-24-049 security-review trigger",
        ):
            with self.subTest(text=text):
                self.assertEqual(scanner.find_closing_keywords(text), [])

    def test_rulebook_document_id_after_closing_keyword_is_not_a_reference(self):
        # Document-level cites (`BR-21`, no rule number) are the same namespace.
        for text in ("closes BR-21", "Resolves BR-14", "fix: BR-07"):
            with self.subTest(text=text):
                self.assertEqual(scanner.find_closing_keywords(text), [])

    def test_lowercase_spelling_is_also_excluded(self):
        # `(?i)` covers the whole pattern, so the rule-ID exclusion must hold
        # for the lowercase spelling of the same token.
        self.assertEqual(scanner.find_closing_keywords("closes br-21-034"), [])

    def test_single_segment_br_key_is_still_a_tracker_reference(self):
        # The exclusion is the rulebook SHAPE, not the whole `BR-` prefix: a
        # genuine single-segment key named BR stays caught (fail closed).
        findings = scanner.find_closing_keywords("Closes BR-123")
        self.assertEqual(len(findings), 1, findings)

    def test_whole_token_only_multi_segment_keys_do_not_prefix_match(self):
        # #250 implementation note: the tracker branch must consume the whole
        # token, never report the first segment of a longer ID.
        for text in ("Closes ABC-123-456", "Fixes TASK-1991-002"):
            with self.subTest(text=text):
                self.assertEqual(scanner.find_closing_keywords(text), [])

    def test_genuine_tracker_keys_are_still_closing_references(self):
        # The positive control: no weakening of the real tracker family.
        for text in ("Closes ABC-123", "Fixes #999999",
                     "Resolves grp/proj#999999",
                     "Closes TASK-1991",
                     "Closes https://code.phanes.ltd/oelite/x/y/issues/999999"):
            with self.subTest(text=text):
                findings = scanner.find_closing_keywords(text)
                self.assertEqual(len(findings), 1, findings)


class RequirementNamespaceExclusionTests(unittest.TestCase):
    """#288: the workspace's requirement IDs are citations, not tracker keys.

    A closing verb followed by a requirement ID (`implements US-1005 …`) is
    normal commit prose in this workspace — requirement IDs are cited in commit
    messages and branch names, and GitLab closes issues only on `#NNN`,
    `group/project#NNN` or an issue URL. The pre-fix detector read the ID as a
    JIRA-style tracker key and failed the gate on a legitimate commit message.
    The exclusion pins each namespace's DOCUMENTED arity, so a generic key of a
    different shape still fails closed.
    """

    def test_requirement_ids_after_closing_keyword_are_not_references(self):
        for text in (
            "implements US-1005 onboarding",              # #288 AC
            "implement BR-58 mail routing",               # #288 AC (!283 covers it)
            "resolves BR-29-013 alias count",             # multi-segment rule ID
            "Resolves US-001 auth token refresh",
            "Closes AC-002 acceptance criterion",
        ):
            with self.subTest(text=text):
                self.assertEqual(scanner.find_closing_keywords(text), [])

    def test_documented_requirement_shapes_pass(self):
        for text in (
            "Closes US-511",                              # US-XXX
            "Closes US-1005",                             # US-NNNN
            "Closes AC-002",                              # AC-NNN
            "Closes BUG-366",                             # BUG-XXX
            "Closes BUG-1677",                            # BUG-NNNN
            "Closes TASK-031",                            # TASK-NN
            "Closes TASK-315",                            # TASK-NNN
            "Closes FR-001",                              # FR-NNN
            "Closes NFR-002",                             # NFR-NNN
            "Closes OE-007",                              # OE-XXX
            "closes us-015 checkout payment flow",        # (?i) covers lowercase
        ):
            with self.subTest(text=text):
                self.assertEqual(scanner.find_closing_keywords(text), [])

    def test_requirement_series_ids_are_not_references(self):
        # Multi-series story IDs (`US-A11Y`, `US-44xx`) never match the
        # contiguous `KEY-NNN` shape; pin that so a future widening cannot
        # resurrect the false positive.
        for text in ("Implements US-A11Y-001 keyboard navigation",
                     "close US-44xx series"):
            with self.subTest(text=text):
                self.assertEqual(scanner.find_closing_keywords(text), [])

    def test_generic_keys_of_other_shapes_still_fail_closed(self):
        # The exclusion is arity-pinned: a key that is NOT a documented
        # requirement shape remains a tracker reference.
        for text in ("Closes BUG-12",       # BUG is documented as BUG-XXX
                     "Closes US-12345",     # US is documented as US-XXX/US-NNNN
                     "Closes PROJ-123",     # unknown namespace
                     "Closes FIXIT-999999",  # JIRA-style positive control
                     "Fixes #999999",
                     "Closes group/project#999999",
                     "Resolves https://code.phanes.ltd/oelite/x/y/issues/999999"):
            with self.subTest(text=text):
                findings = scanner.find_closing_keywords(text)
                self.assertEqual(len(findings), 1, findings)


class RawDescriptionParityTests(unittest.TestCase):
    """F2: GitLab scans the RAW description — fences do NOT suppress."""

    def test_fenced_block_still_detected(self):
        description = textwrap.dedent(
            f"""\
            ## Notes
            ```
            {EN_CLOSE}
            ```
            """
        )
        findings = scanner.find_closing_keywords(description)
        self.assertEqual(len(findings), 1, findings)
        self.assertEqual(findings[0][0], 3)

    def test_inline_code_span_still_detected(self):
        description = f"Never write `{EN_CLOSE}` in a description."
        findings = scanner.find_closing_keywords(description)
        self.assertEqual(len(findings), 1, findings)

    def test_real_description_line_still_detected(self):
        description = f"## Summary\nThis work {EN_FIX}.\n"
        findings = scanner.find_closing_keywords(description)
        self.assertEqual(len(findings), 1, findings)
        self.assertEqual(findings[0][0], 2)

    def test_line_numbers_are_one_based(self):
        findings = scanner.find_closing_keywords(f"line one\nclean\n{EN_CLOSE}")
        self.assertEqual(findings[0][0], 3)

    def test_multiple_matches_reported_once_per_line(self):
        findings = scanner.find_closing_keywords(f"{EN_CLOSE}, {EN_FIX}")
        self.assertEqual(len(findings), 1)


class CliTests(unittest.TestCase):
    def _run(self, *args):
        return subprocess.run(
            [sys.executable, str(SCANNER), *args],
            capture_output=True, text=True, check=False,
        )

    def test_description_file_positive_exits_one_and_names_the_line(self):
        with tempfile.NamedTemporaryFile("w", suffix=".md", delete=False) as handle:
            handle.write(f"## Summary\n{EN_CLOSE}\n")
            path = handle.name
        try:
            result = self._run("--description-file", path)
        finally:
            Path(path).unlink()
        self.assertEqual(result.returncode, 1)
        self.assertIn("[CLOSING-KEYWORD] description", result.stderr)
        self.assertIn("line 2", result.stderr)
        self.assertIn("[FAIL]", result.stderr)

    def test_fenced_description_fails_the_gate(self):
        # F2 parity: a fenced closing reference in an MR description DOES
        # auto-close on GitLab, so the scanner must FAIL here, not pass.
        with tempfile.NamedTemporaryFile("w", suffix=".md", delete=False) as handle:
            handle.write(f"## Notes\n```\n{EN_CLOSE}\n```\n")
            path = handle.name
        try:
            result = self._run("--description-file", path)
        finally:
            Path(path).unlink()
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertIn("line 3", result.stderr)

    def test_description_file_negative_exits_zero(self):
        with tempfile.NamedTemporaryFile("w", suffix=".md", delete=False) as handle:
            handle.write("## Summary\nRefs #999999 only.\n")
            path = handle.name
        try:
            result = self._run("--description-file", path)
        finally:
            Path(path).unlink()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("[PASS]", result.stdout)

    def _fixture_repo(self):
        repo = tempfile.mkdtemp()
        _git(repo, "init", "-q", "-b", "main")
        _git(repo, "config", "user.email", "fixture@phanes.ltd")
        _git(repo, "config", "user.name", "Fixture")
        return repo

    def test_git_range_positive_names_the_commit(self):
        repo = self._fixture_repo()
        first = _commit(repo, "clean: start")
        bad = _commit(repo, f"work: {EN_CLOSE}")
        result = self._run("--git-range", f"{first}..{bad}", "--repo", repo)
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertIn(f"[CLOSING-KEYWORD] commit {bad[:10]}", result.stderr)

    def test_git_range_negative_exits_zero(self):
        repo = self._fixture_repo()
        first = _commit(repo, "clean: start")
        _commit(repo, "see #999999, refs #999999")
        result = self._run("--git-range", f"{first}..HEAD", "--repo", repo)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("[PASS]", result.stdout)

    def test_merge_commit_excluded_by_default(self):
        # MR pipelines: DIFF_BASE..HEAD with --no-merges — the MR's own commits
        # are scanned, not the generated merge message.
        repo = self._fixture_repo()
        base = _commit(repo, "clean: base")
        _git(repo, "checkout", "-q", "-b", "side")
        _commit(repo, "side: clean work")
        _git(repo, "checkout", "-q", "main")
        _git(repo, "merge", "-q", "--no-ff", "-m", f"Merge side: {EN_CLOSE}", "side")
        result = self._run("--git-range", f"{base}..main", "--repo", repo)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("[PASS]", result.stdout)

    def test_branch_pipeline_shape_includes_merges(self):
        # F4: on a branch (develop) pipeline the push range must include the
        # merge commit itself, or a closing reference embedded there is missed.
        repo = self._fixture_repo()
        base = _commit(repo, "clean: base")
        _git(repo, "checkout", "-q", "-b", "side")
        _commit(repo, "side: clean work")
        _git(repo, "checkout", "-q", "main")
        _git(repo, "merge", "-q", "--no-ff", "-m", f"Merge side: {EN_CLOSE}", "side")
        head = _git(repo, "rev-parse", "HEAD").strip()
        without = self._run("--git-range", f"{base}..{head}", "--repo", repo)
        with_merges = self._run("--git-range", f"{base}..{head}",
                                "--include-merges", "--repo", repo)
        self.assertEqual(without.returncode, 0, without.stderr)
        self.assertEqual(with_merges.returncode, 1, with_merges.stderr)
        self.assertIn(f"[CLOSING-KEYWORD] commit {head[:10]}", with_merges.stderr)

    def test_single_commit_shape_for_first_push(self):
        # F4 guard: an absent/all-zero before-SHA scans exactly one commit via
        # the <sha>^! range shape.
        repo = self._fixture_repo()
        _commit(repo, "clean: start")
        head = _commit(repo, f"work: {EN_CLOSE}")
        result = self._run("--git-range", f"{head}^!", "--repo", repo)
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertIn(f"commit {head[:10]}", result.stderr)

    def test_mr_mode_uses_the_wrapper_and_detects_description_only(self):
        with tempfile.TemporaryDirectory() as workdir:
            stub = Path(workdir) / "stub-wrapper"
            stub.write_text(_stub_wrapper(
                commits=json.dumps([{"id": "a" * 40, "short_id": "abc1234567",
                                     "title": "clean work", "message": "clean work"}]),
                description=f"## Summary\n{EN_FIX}\n",
            ))
            stub.chmod(0o755)
            result = self._run("--project", "oelite/x/y", "--mr", "1",
                               "--wrapper", str(stub))
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertIn("description", result.stderr)
        self.assertIn("1 closing-keyword", result.stderr)

    def test_mr_mode_clean_commit_and_description_passes(self):
        with tempfile.TemporaryDirectory() as workdir:
            stub = Path(workdir) / "stub-wrapper"
            stub.write_text(_stub_wrapper(
                commits=json.dumps([{"id": "b" * 40, "short_id": "abc1234567",
                                     "title": "clean", "message": "clean"}]),
                description="Refs #999999 only.",
            ))
            stub.chmod(0o755)
            result = self._run("--project", "oelite/x/y", "--mr", "1",
                               "--wrapper", str(stub))
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("[PASS]", result.stdout)

    def test_mr_mode_fetch_failure_fails_closed(self):
        with tempfile.TemporaryDirectory() as workdir:
            stub = Path(workdir) / "stub-wrapper"
            stub.write_text("#!/bin/sh\necho '[ERROR] HTTP 500' >&2\nexit 1\n")
            stub.chmod(0o755)
            result = self._run("--project", "oelite/x/y", "--mr", "1",
                               "--wrapper", str(stub))
        self.assertEqual(result.returncode, 2)
        self.assertIn("[ERROR]", result.stderr)

    def test_missing_mode_is_a_usage_error(self):
        result = self._run()
        self.assertEqual(result.returncode, 2)


def _git(repo, *args):
    return subprocess.run(["git", "-C", repo, *args], check=True,
                          capture_output=True, text=True).stdout


def _commit(repo, message):
    _git(repo, "commit", "-q", "--allow-empty", "-m", message)
    return _git(repo, "rev-parse", "HEAD").strip()


def _stub_wrapper(commits, description):
    """A stand-in for oelite-gitlab.sh: canned reads only, no network."""
    commits_json = json.dumps(json.loads(commits), indent=2)
    mr_json = json.dumps({"iid": 1, "description": description}, indent=2)
    return f"""#!/usr/bin/env python3
import sys
args = sys.argv[1:]
if args[:1] == ["mr-commits"] and args[-1] == "--raw":
    print({commits_json!r})
    sys.exit(0)
if args[:1] == ["mr-show"] and args[-1] == "--raw":
    print({mr_json!r})
    sys.exit(0)
print("[ERROR] unexpected stub invocation", file=sys.stderr)
sys.exit(1)
"""


if __name__ == "__main__":
    unittest.main()