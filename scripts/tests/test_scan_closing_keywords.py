#!/usr/bin/env python3
"""Offline tests for the closing-keyword scanner (#224).

Fixture convention: every closing reference below uses the fake issue number
999999 and is marked as a fixture. These literals live in a test FILE; the CI
gate scans commit MESSAGES, so a fixture here can never trip the gate on the
change that introduces it (and a future reader can see the fake number at a
glance).
"""

import importlib.util
import subprocess
import sys
import tempfile
import textwrap
import unittest
from pathlib import Path

SCRIPTS = Path(__file__).resolve().parents[1]
SCANNER = SCRIPTS / "scan-mr-closing-keywords.py"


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


class DetectionTests(unittest.TestCase):
    def test_english_keywords_detected(self):
        for text in (EN_CLOSE, EN_FIX, EN_RESOLVE):
            with self.subTest(text=text):
                findings = scanner.find_closing_keywords(f"work: {text}")
                self.assertEqual(len(findings), 1)
                self.assertIn("999999", findings[0][2])

    def test_localized_keywords_detected(self):
        for text in (DE_CLOSE, FR_FIX):
            with self.subTest(text=text):
                self.assertEqual(len(scanner.find_closing_keywords(text)), 1)

    def test_cross_project_reference_detected(self):
        self.assertEqual(len(scanner.find_closing_keywords(CROSS_PROJECT)), 1)

    def test_plain_references_are_not_closing(self):
        for text in (
            "see #999999",
            "refs #999999",
            "part of #999999",
            "addresses #999999",
            "autofixes #999999",
            "closing #999999",
            "fixes#999999",
            "Closes issue #999999",
            "Closes #X",
        ):
            with self.subTest(text=text):
                self.assertEqual(scanner.find_closing_keywords(text), [])

    def test_multiple_matches_reported_once_per_line(self):
        findings = scanner.find_closing_keywords(f"{EN_CLOSE}, {EN_FIX}")
        self.assertEqual(len(findings), 1)

    def test_line_numbers_are_one_based(self):
        findings = scanner.find_closing_keywords(f"line one\nclean\n{EN_CLOSE}")
        self.assertEqual(findings[0][0], 3)


class DescriptionCodeExemptionTests(unittest.TestCase):
    def test_fenced_block_is_documentation(self):
        description = textwrap.dedent(
            f"""\
            ## Notes
            ```
            {EN_CLOSE}
            ```
            """
        )
        self.assertEqual(scanner.find_closing_keywords(
            scanner.strip_markdown_code(description)), [])

    def test_inline_code_span_is_documentation(self):
        description = f"Never write `{EN_CLOSE}` in a description."
        self.assertEqual(scanner.find_closing_keywords(
            scanner.strip_markdown_code(description)), [])

    def test_real_description_line_still_detected(self):
        description = textwrap.dedent(
            f"""\
            ## Summary
            This work {EN_FIX}.
            """
        )
        findings = scanner.find_closing_keywords(scanner.strip_markdown_code(description))
        self.assertEqual(len(findings), 1)
        self.assertEqual(findings[0][0], 2)

    def test_code_stripping_preserves_line_numbers(self):
        description = textwrap.dedent(
            f"""\
            intro
            ```
            {EN_CLOSE}
            ```
            {EN_FIX}
            """
        )
        findings = scanner.find_closing_keywords(scanner.strip_markdown_code(description))
        self.assertEqual(findings[0][0], 5)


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

    def test_git_range_positive_names_the_commit(self):
        with tempfile.TemporaryDirectory() as repo:
            _git(repo, "init", "-q", "-b", "main")
            _git(repo, "config", "user.email", "fixture@phanes.ltd")
            _git(repo, "config", "user.name", "Fixture")
            first = _commit(repo, "clean: start")
            bad = _commit(repo, f"work: {EN_CLOSE}")
            result = self._run("--git-range", f"{first}..{bad}", "--repo", repo)
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertIn(f"[CLOSING-KEYWORD] commit {bad[:10]}", result.stderr)

    def test_git_range_negative_exits_zero(self):
        with tempfile.TemporaryDirectory() as repo:
            _git(repo, "init", "-q", "-b", "main")
            _git(repo, "config", "user.email", "fixture@phanes.ltd")
            _git(repo, "config", "user.name", "Fixture")
            first = _commit(repo, "clean: start")
            _commit(repo, "see #999999, refs #999999")
            result = self._run("--git-range", f"{first}..HEAD", "--repo", repo)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("[PASS]", result.stdout)

    def test_git_range_excludes_merge_commits(self):
        with tempfile.TemporaryDirectory() as repo:
            _git(repo, "init", "-q", "-b", "main")
            _git(repo, "config", "user.email", "fixture@phanes.ltd")
            _git(repo, "config", "user.name", "Fixture")
            base = _commit(repo, "clean: base")
            _git(repo, "checkout", "-q", "-b", "side")
            _commit(repo, "side: clean work")
            _git(repo, "checkout", "-q", "main")
            # The merge commit itself carries the keyword; --no-merges means the
            # MR's own commits are scanned, not the generated merge message.
            _git(repo, "merge", "-q", "--no-ff", "-m", f"Merge side: {EN_CLOSE}", "side")
            result = self._run("--git-range", f"{base}..main", "--repo", repo)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("[PASS]", result.stdout)

    def test_mr_mode_uses_the_wrapper_and_detects_description_only(self):
        with tempfile.TemporaryDirectory() as workdir:
            stub = Path(workdir) / "stub-wrapper"
            stub.write_text(_stub_wrapper(
                commits='[{"id":"%s","short_id":"abc1234567","title":"clean work","message":"clean work"}]'
                % ("a" * 40),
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
                commits='[{"id":"%s","short_id":"abc1234567","title":"clean","message":"clean"}]'
                % ("b" * 40),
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
    subprocess.run(["git", "-C", repo, *args], check=True,
                   capture_output=True, text=True)


def _commit(repo, message):
    _git(repo, "commit", "-q", "--allow-empty", "-m", message)
    return subprocess.run(["git", "-C", repo, "rev-parse", "HEAD"],
                          check=True, capture_output=True, text=True).stdout.strip()


def _stub_wrapper(commits, description):
    """A stand-in for oelite-gitlab.sh: canned reads only, no network."""
    import json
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