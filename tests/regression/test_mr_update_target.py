#!/usr/bin/env python3
"""Exercise mr-update payload compatibility, literal encoding, and the
fail-closed protected-target guard.

Fully offline: the wrapper functions are extracted from
scripts/oelite-gitlab.sh and executed against transport doubles, so no
credentials and no network calls are used. Protected-branch evidence is served
from per-page fixture files so pagination, error, and ambiguity paths are
covered deterministically.
"""
import json
import os
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path


SCRIPT = Path(__file__).resolve().parents[2] / "scripts/oelite-gitlab.sh"


def _function(name):
    source = SCRIPT.read_text()
    return source.split(f"{name}() {{", 1)[1].split("\n}\n", 1)[0]


PRELUDE = """
validate_agent() { return 0; }
url_encode_path() { printf '%s' "$1"; }
get_pat() { printf 'unused'; }
api_put() { printf '%s\\n' "$3"; _API_STATUS=200; }
api_error_hint() { :; }
api_get() {
  _PROT_PAGE=$(( ${_PROT_PAGE:-0} + 1 ))
  if [[ -f "$TEST_PAGEDIR/status.$_PROT_PAGE" ]]; then
    _API_STATUS=$(<"$TEST_PAGEDIR/status.$_PROT_PAGE")
  else
    _API_STATUS=200
  fi
  if [[ -f "$TEST_PAGEDIR/page.$_PROT_PAGE" ]]; then
    _API_RESPONSE=$(<"$TEST_PAGEDIR/page.$_PROT_PAGE")
  else
    _API_RESPONSE='[]'
  fi
  if [[ -f "$TEST_PAGEDIR/hdr.$_PROT_PAGE" ]]; then
    _API_HEADERS=$(<"$TEST_PAGEDIR/hdr.$_PROT_PAGE")
  else
    _API_HEADERS=''
  fi
}
"""


def build_harness():
    parts = [PRELUDE]
    for name in ("api_header", "mr_update_branch_is_protected",
                 "mr_update_protected_branches_json", "mr_update_guard_target",
                 "cmd_mr_update"):
        parts.append(f"{name}() {{\n{_function(name)}\n}}\n")
    parts.append('cmd_mr_update "$@"\n')
    return "".join(parts)


HARNESS = build_harness()

TERMINAL_HEADER = "x-next-page:\nx-total-pages: 1\n"


class MrUpdateTargetTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.mkdtemp(prefix="mr-update-target.")

    def tearDown(self):
        shutil.rmtree(self.tmp, ignore_errors=True)

    def _stage_pages(self, pages):
        if pages is None:
            pages = [{"body": "[]", "header": TERMINAL_HEADER}]
        for index, page in enumerate(pages, start=1):
            Path(self.tmp, f"page.{index}").write_text(page.get("body", "[]"))
            Path(self.tmp, f"hdr.{index}").write_text(page.get("header", TERMINAL_HEADER))
            if "status" in page:
                Path(self.tmp, f"status.{index}").write_text(str(page["status"]))

    def run_wrapper(self, title="", description="", target=None, extra=(), pages=None):
        self._stage_pages(pages)
        args = ["zsh", "-c", HARNESS, "test", "oelite/uranus/orion", "124", "ethan", title, description]
        if target is not None:
            args.append(target)
        args.extend(extra)
        env = dict(os.environ, TEST_PAGEDIR=self.tmp)
        return subprocess.run(args, text=True, capture_output=True, env=env)

    def payload(self, title="", description="", target=None, pages=None):
        result = self.run_wrapper(title=title, description=description, target=target, pages=pages)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        return json.loads(result.stdout.splitlines()[0])

    def assertRefused(self, result, fragment):
        self.assertNotEqual(result.returncode, 0)
        self.assertIn(fragment, result.stderr)
        self.assertEqual(result.stdout, "")

    # -- allowed: non-protected retargeting ---------------------------------
    def test_existing_title_description_call(self):
        self.assertEqual(self.payload("title", "description"), {"title": "title", "description": "description"})

    def test_empty_arguments_are_omitted(self):
        self.assertEqual(self.payload(), {})

    def test_non_protected_target_only_changes_target(self):
        pages = [{"body": json.dumps([{"name": "release/*"}])}]
        self.assertEqual(self.payload(target="feature/retarget", pages=pages), {"target_branch": "feature/retarget"})

    def test_combined_update_sends_only_requested_fields(self):
        pages = [{"body": "[]"}]
        self.assertEqual(
            self.payload("new title", "new description", "feature/x", pages=pages),
            {"title": "new title", "description": "new description", "target_branch": "feature/x"},
        )

    def test_special_values_remain_literal(self):
        title = "don't expand $HOME or `id`"
        description = "first line\nsecond 'quoted' line\\n"
        target = "feature/triple'''quote-$HOME-`id`"
        self.assertEqual(
            self.payload(title, description, target, pages=[{"body": "[]"}]),
            {"title": title, "description": description, "target_branch": target},
        )

    def test_multiline_description_round_trips(self):
        description = "line one\nline two\nline three"
        self.assertEqual(
            self.payload("", description, "feature/x", pages=[{"body": "[]"}]),
            {"description": description, "target_branch": "feature/x"},
        )

    def test_non_protected_target_across_pages_is_allowed(self):
        pages = [
            {"body": json.dumps([{"name": "release/*"}]), "header": "x-next-page: 2\nx-total-pages: 2\n"},
            {"body": json.dumps([{"name": "hotfix/*"}]), "header": TERMINAL_HEADER},
        ]
        self.assertEqual(self.payload(target="feature/retarget", pages=pages), {"target_branch": "feature/retarget"})

    def test_full_first_page_with_next_page_is_followed(self):
        first = [{"name": f"release/branch-{i}"} for i in range(100)]
        pages = [
            {"body": json.dumps(first), "header": "x-next-page: 2\nx-total-pages: 2\n"},
            {"body": "[]", "header": TERMINAL_HEADER},
        ]
        self.assertEqual(self.payload(target="feature/retarget", pages=pages), {"target_branch": "feature/retarget"})

    # -- refused: protected exact / wildcard / core -------------------------
    def test_core_branches_are_refused(self):
        for branch in ("main", "master", "develop", "uat", "refs/heads/main"):
            with self.subTest(branch=branch):
                self.assertRefused(self.run_wrapper(target=branch), "no override is authorized")

    def test_exact_project_protected_target_is_refused(self):
        pages = [{"body": json.dumps([{"name": "feature/retarget"}])}]
        self.assertRefused(self.run_wrapper(target="feature/retarget", pages=pages), "no override is authorized")

    def test_wildcard_project_protected_target_is_refused(self):
        pages = [{"body": json.dumps([{"name": "release/*"}])}]
        self.assertRefused(self.run_wrapper(target="release/1.0", pages=pages), "no override is authorized")

    def test_protected_target_on_later_page_is_refused(self):
        pages = [
            {"body": json.dumps([{"name": "release/*"}]), "header": "x-next-page: 2\nx-total-pages: 2\n"},
            {"body": json.dumps([{"name": "feature/retarget"}]), "header": TERMINAL_HEADER},
        ]
        self.assertRefused(self.run_wrapper(target="feature/retarget", pages=pages), "no override is authorized")

    def test_inherited_protected_rule_is_refused(self):
        pages = [{"body": json.dumps([{"name": "release/*", "inherited": True}])}]
        self.assertRefused(self.run_wrapper(target="release/1.0", pages=pages), "no override is authorized")

    # -- refused: unknown / unverifiable evidence ---------------------------
    def test_lookup_error_is_refused(self):
        pages = [{"body": "[]", "status": 500}]
        self.assertRefused(self.run_wrapper(target="feature/x", pages=pages), "lookup failed")

    def test_missing_pagination_metadata_is_refused(self):
        pages = [{"body": "[]", "header": ""}]
        self.assertRefused(self.run_wrapper(target="feature/x", pages=pages), "pagination metadata unavailable")

    def test_unrelated_headers_do_not_prove_pagination_complete(self):
        pages = [{"body": "[]", "header": "content-type: application/json\n"}]
        self.assertRefused(self.run_wrapper(target="feature/x", pages=pages), "pagination metadata unavailable")

    def test_ambiguous_pagination_metadata_is_refused(self):
        pages = [{"body": "[]", "header": "x-next-page: not-a-number\n"}]
        self.assertRefused(self.run_wrapper(target="feature/x", pages=pages), "pagination metadata was ambiguous")

    def test_malformed_response_is_refused(self):
        pages = [{"body": "this is not json"}]
        self.assertRefused(self.run_wrapper(target="feature/x", pages=pages), "malformed")

    def test_unverifiable_pattern_is_refused(self):
        pages = [{"body": json.dumps([{"name": "{main,develop}"}])}]
        self.assertRefused(self.run_wrapper(target="feature/x", pages=pages), "unverifiable")

    def test_malformed_target_is_refused(self):
        for branch in ("bad branch", "feature/../evil", "refs/heads/", "trailing.", "ends.lock", "has:colon", "a~b"):
            with self.subTest(branch=branch):
                self.assertRefused(self.run_wrapper(target=branch), "not a valid branch name")

    def test_dash_prefixed_target_is_refused(self):
        self.assertRefused(self.run_wrapper(target=None, extra=["--nope"]), "not a valid branch name")

    def test_override_argument_is_rejected(self):
        result = self.run_wrapper(target="develop", extra=["--allow-protected-target"])
        self.assertRefused(result, "no target override is supported")


if __name__ == "__main__":
    unittest.main()
