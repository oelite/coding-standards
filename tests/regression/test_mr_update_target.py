#!/usr/bin/env python3
"""Exercise mr-update payload compatibility, literal encoding, and the
fail-closed protection + branch-existence guard.

Fully offline: the wrapper functions are extracted from
scripts/oelite-gitlab.sh and executed against transport doubles, so no
credentials and no network calls are used. Protected-branch evidence and the
exact-branch lookup are served from fixture files so pagination, error,
ambiguity, and non-existent-branch paths are covered deterministically.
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
api_put() { printf '%s\\n' "$3"; printf '%s\\n' "$3" > "$TEST_PAGEDIR/put.calls"; _API_STATUS=200; }
api_error_hint() { :; }
api_get() {
  case "$1" in
    */repository/branches/*)
      _PROT_BRANCH_ENC="${1##*/repository/branches/}"
      if [[ -f "$TEST_PAGEDIR/branch_status" ]]; then
        _API_STATUS=$(<"$TEST_PAGEDIR/branch_status")
      else
        _API_STATUS=200
      fi
      if [[ -f "$TEST_PAGEDIR/branch_body" ]]; then
        _API_RESPONSE=$(<"$TEST_PAGEDIR/branch_body")
      else
        _API_RESPONSE=$(python3 -c 'import json,urllib.parse,sys; print(json.dumps({"name": urllib.parse.unquote(sys.argv[1])}))' "$_PROT_BRANCH_ENC")
      fi
      _API_HEADERS=''
      ;;
    */merge_requests/*)
      if [[ -f "$TEST_PAGEDIR/mr_status" ]]; then
        _API_STATUS=$(<"$TEST_PAGEDIR/mr_status")
      else
        _API_STATUS=200
      fi
      if [[ -f "$TEST_PAGEDIR/mr_body" ]]; then
        _API_RESPONSE=$(<"$TEST_PAGEDIR/mr_body")
      else
        _API_RESPONSE='{"target_project_id": 42, "source_project_id": 42}'
      fi
      _API_HEADERS=''
      ;;
    */protected_branches*)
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
      ;;
    *)
      if [[ -f "$TEST_PAGEDIR/project_status" ]]; then
        _API_STATUS=$(<"$TEST_PAGEDIR/project_status")
      else
        _API_STATUS=200
      fi
      if [[ -f "$TEST_PAGEDIR/project_body" ]]; then
        _API_RESPONSE=$(<"$TEST_PAGEDIR/project_body")
      else
        _API_RESPONSE='{"id": 42}'
      fi
      _API_HEADERS=''
      ;;
  esac
}
"""


def build_harness():
    parts = [PRELUDE]
    for name in ("api_header", "api_header_count", "mr_update_link_rel",
                 "mr_update_branch_is_protected",
                 "mr_update_protected_branches_json", "mr_update_branch_exists",
                 "mr_update_guard_project_scope", "mr_update_guard_target", "cmd_mr_update"):
        parts.append(f"{name}() {{\n{_function(name)}\n}}\n")
    parts.append('cmd_mr_update "$@"\n')
    return "".join(parts)


HARNESS = build_harness()

TERMINAL_HEADER = "x-next-page:\nx-total-pages: 1\n"
SECOND_PAGE_TERMINAL_HEADER = "x-next-page:\nx-total-pages: 2\n"

# Realistic GitLab offset-pagination header sets, including Link and the
# non-authoritative X-Prev-Page/X-Per-Page/X-Total fields.
_LINK_BASE = "https://gitlab.test/api/v4/projects/42/protected_branches?per_page=100&page="
PAGE1_FULL_HEADER = (
    "x-next-page: 2\nx-page: 1\nx-per-page: 100\nx-total: 2\nx-total-pages: 2\n"
    "x-prev-page: \n"
    f'link: <{_LINK_BASE}2>; rel="next", <{_LINK_BASE}2>; rel="last"\n'
)
PAGE2_FULL_HEADER = (
    "x-next-page:\nx-page: 2\nx-per-page: 100\nx-total: 2\nx-total-pages: 2\n"
    "x-prev-page: 1\n"
    f'link: <{_LINK_BASE}1>; rel="prev", <{_LINK_BASE}1>; rel="first"\n'
)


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

    def _stage_branch(self, status=None, body=None):
        if status is not None:
            Path(self.tmp, "branch_status").write_text(str(status))
        if body is not None:
            Path(self.tmp, "branch_body").write_text(body)

    def run_wrapper(self, title="", description="", target=None, extra=(),
                    pages=None, branch_status=None, branch_body=None,
                    project_status=None, project_body=None, mr_status=None, mr_body=None):
        self._stage_pages(pages)
        self._stage_branch(branch_status, branch_body)
        for name, value in (("project_status", project_status), ("project_body", project_body),
                            ("mr_status", mr_status), ("mr_body", mr_body)):
            if value is not None:
                Path(self.tmp, name).write_text(str(value))
        args = ["zsh", "-c", HARNESS, "test", "oelite/uranus/orion", "124", "ethan", title, description]
        if target is not None:
            args.append(target)
        args.extend(extra)
        env = dict(os.environ, TEST_PAGEDIR=self.tmp)
        return subprocess.run(args, text=True, capture_output=True, env=env)

    def _put_payloads(self):
        path = Path(self.tmp, "put.calls")
        if not path.exists():
            return []
        return [line for line in path.read_text().splitlines() if line]

    def payload(self, title="", description="", target=None, pages=None, branch_status=None, branch_body=None,
                project_status=None, project_body=None, mr_status=None, mr_body=None):
        result = self.run_wrapper(title=title, description=description, target=target,
                                  pages=pages, branch_status=branch_status, branch_body=branch_body,
                                  project_status=project_status, project_body=project_body,
                                  mr_status=mr_status, mr_body=mr_body)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(len(self._put_payloads()), 1, "expected exactly one api_put")
        return json.loads(result.stdout.splitlines()[0])

    def assertRefused(self, result, fragment):
        self.assertNotEqual(result.returncode, 0)
        self.assertIn(fragment, result.stderr)
        self.assertEqual(result.stdout, "")
        self.assertEqual(self._put_payloads(), [], "no api_put may occur on refusal")

    # -- allowed: non-protected, existing retargeting -----------------------
    def test_existing_title_description_call(self):
        self.assertEqual(self.payload("title", "description"), {"title": "title", "description": "description"})

    def test_empty_arguments_are_omitted(self):
        self.assertEqual(self.payload(), {})

    def test_non_protected_existing_target_only_changes_target(self):
        pages = [{"body": json.dumps([{"name": "release/*"}])}]
        self.assertEqual(self.payload(target="feature/retarget", pages=pages), {"target_branch": "feature/retarget"})

    def test_literal_refs_feature_is_verified_and_sent_unchanged(self):
        self.assertEqual(self.payload(target="refs/feature", branch_body=json.dumps({"name": "refs/feature"})),
                         {"target_branch": "refs/feature"})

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
            {"body": json.dumps([{"name": "hotfix/*"}]), "header": SECOND_PAGE_TERMINAL_HEADER},
        ]
        self.assertEqual(self.payload(target="feature/retarget", pages=pages), {"target_branch": "feature/retarget"})

    def test_full_first_page_with_next_page_is_followed(self):
        first = [{"name": f"release/branch-{i}"} for i in range(100)]
        pages = [
            {"body": json.dumps(first), "header": "x-next-page: 2\nx-total-pages: 2\n"},
            {"body": "[]", "header": SECOND_PAGE_TERMINAL_HEADER},
        ]
        self.assertEqual(self.payload(target="feature/retarget", pages=pages), {"target_branch": "feature/retarget"})

    # -- refused: protected exact / wildcard / core -------------------------
    def test_core_branches_are_refused(self):
        for branch in ("main", "master", "develop", "uat"):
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
            {"body": json.dumps([{"name": "feature/retarget"}]), "header": SECOND_PAGE_TERMINAL_HEADER},
        ]
        self.assertRefused(self.run_wrapper(target="feature/retarget", pages=pages), "no override is authorized")

    def test_inherited_protected_rule_is_refused(self):
        pages = [{"body": json.dumps([{"name": "release/*", "inherited": True}])}]
        self.assertRefused(self.run_wrapper(target="release/1.0", pages=pages), "no override is authorized")

    # -- refused: qualified ref inputs --------------------------------------
    def test_qualified_ref_targets_are_rejected(self):
        for branch in ("refs/heads/feature/x", "refs/heads/main", "refs/tags/v1",
                       "refs/remotes/origin/main", "refs/notes/commits"):
            with self.subTest(branch=branch):
                self.assertRefused(self.run_wrapper(target=branch), "refusing qualified ref")

    # -- refused: branch existence verification -----------------------------
    def test_missing_branch_is_refused(self):
        self.assertRefused(self.run_wrapper(target="feature/gone", branch_status=404), "does not resolve to an existing branch")

    def test_inaccessible_branch_is_refused(self):
        self.assertRefused(self.run_wrapper(target="feature/secret", branch_status=403), "does not resolve to an existing branch")

    def test_transport_error_branch_is_refused(self):
        self.assertRefused(self.run_wrapper(target="feature/x", branch_status=""), "does not resolve to an existing branch")

    def test_malformed_branch_response_is_refused(self):
        self.assertRefused(self.run_wrapper(target="feature/x", branch_body="this is not json"), "did not identify the exact branch")

    def test_branch_name_mismatch_is_refused(self):
        self.assertRefused(self.run_wrapper(target="feature/x", branch_body=json.dumps({"name": "other"})), "did not identify the exact branch")

    def test_branch_list_response_is_refused(self):
        self.assertRefused(self.run_wrapper(target="feature/x", branch_body=json.dumps([{"name": "feature/x"}])), "did not identify the exact branch")

    # -- refused: unknown / unverifiable protection evidence ----------------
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

    def test_skipped_page_number_is_refused(self):
        pages = [{"body": "[]", "header": "x-next-page: 5\n"}]
        self.assertRefused(self.run_wrapper(target="feature/x", pages=pages), "pagination metadata was ambiguous")

    def test_duplicate_x_next_page_header_is_refused(self):
        pages = [{"body": "[]", "header": "x-next-page: 2\nx-next-page: 3\n"}]
        self.assertRefused(self.run_wrapper(target="feature/x", pages=pages), "pagination metadata was conflicting")

    def test_duplicate_x_total_pages_header_is_refused(self):
        pages = [{"body": "[]", "header": "x-next-page:\nx-total-pages: 1\nx-total-pages: 1\n"}]
        self.assertRefused(self.run_wrapper(target="feature/x", pages=pages), "pagination metadata was inconsistent")

    def test_terminal_next_page_with_larger_total_pages_is_refused(self):
        pages = [{"body": "[]", "header": "x-next-page:\nx-total-pages: 2\n"}]
        self.assertRefused(self.run_wrapper(target="feature/x", pages=pages), "pagination metadata was inconsistent")

    def test_next_page_beyond_total_pages_is_refused(self):
        pages = [{"body": "[]", "header": "x-next-page: 2\nx-total-pages: 1\n"}]
        self.assertRefused(self.run_wrapper(target="feature/x", pages=pages), "pagination metadata was inconsistent")

    def test_x_page_mismatch_is_refused(self):
        pages = [{"body": "[]", "header": "x-next-page:\nx-total-pages: 1\nx-page: 2\n"}]
        self.assertRefused(self.run_wrapper(target="feature/x", pages=pages), "pagination X-Page is inconsistent")

    def test_duplicate_x_page_is_refused(self):
        pages = [{"body": "[]", "header": "x-next-page:\nx-total-pages: 1\nx-page: 1\nx-page: 1\n"}]
        self.assertRefused(self.run_wrapper(target="feature/x", pages=pages), "duplicate x-page")

    # -- allowed: ordinary GitLab pagination metadata -----------------------
    def test_realistic_multi_page_link_walk_is_allowed(self):
        pages = [
            {"body": json.dumps([{"name": "release/*"}]), "header": PAGE1_FULL_HEADER},
            {"body": json.dumps([{"name": "hotfix/*"}]), "header": PAGE2_FULL_HEADER},
        ]
        self.assertEqual(self.payload(target="feature/retarget", pages=pages), {"target_branch": "feature/retarget"})

    def test_link_extension_parameters_are_allowed(self):
        header = (
            "x-next-page: 2\nx-page: 1\nx-per-page: 100\nx-total: 2\nx-total-pages: 2\n"
            "x-prev-page: \n"
            f'link: <{_LINK_BASE}2>; rel="next"; title="next page", '
            f'<{_LINK_BASE}2>; rel="last"; foo=bar\n'
        )
        pages = [
            {"body": json.dumps([{"name": "release/*"}]), "header": header},
            {"body": json.dumps([{"name": "hotfix/*"}]), "header": PAGE2_FULL_HEADER},
        ]
        self.assertEqual(self.payload(target="feature/retarget", pages=pages), {"target_branch": "feature/retarget"})

    def test_terminal_link_with_matching_total_pages_is_allowed(self):
        header = (
            "x-next-page:\nx-page: 1\nx-per-page: 100\nx-total: 1\nx-total-pages: 1\n"
            f'link: <{_LINK_BASE}1>; rel="first", <{_LINK_BASE}1>; rel="last"\n'
        )
        pages = [{"body": "[]", "header": header}]
        self.assertEqual(self.payload(target="feature/retarget", pages=pages), {"target_branch": "feature/retarget"})

    def test_prev_page_pointing_to_previous_page_is_allowed(self):
        pages = [
            {"body": "[]", "header": "x-next-page: 2\nx-total-pages: 2\n"},
            {"body": "[]", "header": "x-next-page:\nx-total-pages: 2\nx-prev-page: 1\n"},
        ]
        self.assertEqual(self.payload(target="feature/retarget", pages=pages), {"target_branch": "feature/retarget"})

    # -- refused: malformed / contradictory Link metadata -------------------
    def test_malformed_link_on_nonterminal_page_is_refused(self):
        pages = [
            {"body": "[]", "header": "x-next-page: 2\nx-total-pages: 2\nlink: not-a-link\n"},
            {"body": "[]", "header": SECOND_PAGE_TERMINAL_HEADER},
        ]
        self.assertRefused(self.run_wrapper(target="feature/x", pages=pages), "pagination Link header was malformed")

    def test_unparseable_link_at_terminal_is_refused(self):
        pages = [{"body": "[]", "header": "x-next-page:\nx-total-pages: 1\nlink: <oops\n"}]
        self.assertRefused(self.run_wrapper(target="feature/x", pages=pages), "pagination Link header was malformed")

    def test_link_next_conflicting_with_x_next_page_is_refused(self):
        pages = [
            {"body": "[]", "header": "x-next-page: 2\nx-total-pages: 3\n"
             f'link: <{_LINK_BASE}3>; rel="next"\n'},
            {"body": "[]", "header": SECOND_PAGE_TERMINAL_HEADER},
        ]
        self.assertRefused(self.run_wrapper(target="feature/x", pages=pages), "pagination Link and X-Next-Page conflict")

    def test_link_next_with_terminal_x_next_page_is_refused(self):
        pages = [{"body": "[]", "header": "x-next-page:\nx-total-pages: 1\n"
                  f'link: <{_LINK_BASE}2>; rel="next"\n'}]
        self.assertRefused(self.run_wrapper(target="feature/x", pages=pages), "pagination Link and X-Next-Page conflict")

    def test_link_and_total_pages_conflict_is_refused(self):
        pages = [{"body": "[]", "header": "x-next-page:\nx-total-pages: 3\n"
                  f'link: <{_LINK_BASE}2>; rel="last"\n'}]
        self.assertRefused(self.run_wrapper(target="feature/x", pages=pages), "pagination Link and X-Total-Pages conflict")

    def test_duplicate_link_header_is_refused(self):
        pages = [{"body": "[]", "header": "x-next-page:\nx-total-pages: 1\n"
                  f'link: <{_LINK_BASE}1>; rel="first"\n'
                  f'link: <{_LINK_BASE}1>; rel="first"\n'}]
        self.assertRefused(self.run_wrapper(target="feature/x", pages=pages), "duplicate link")

    def test_link_duplicate_next_relation_is_refused(self):
        pages = [{"body": "[]", "header": "x-next-page: 2\nx-total-pages: 2\n"
                  f'link: <{_LINK_BASE}2>; rel="next", <{_LINK_BASE}2>; rel="next"\n'}]
        self.assertRefused(self.run_wrapper(target="feature/x", pages=pages), "pagination Link header was ambiguous")

    def test_link_duplicate_page_parameter_for_matched_relation_is_refused(self):
        pages = [{"body": "[]", "header": "x-next-page: 2\nx-total-pages: 2\n"
                  f'link: <{_LINK_BASE}2&page=3>; rel="next"\n'}]
        self.assertRefused(self.run_wrapper(target="feature/x", pages=pages), "pagination Link header was ambiguous")

    # -- refused: consolidated X-Prev-Page / X-Per-Page / X-Total checks ----
    def test_prev_page_conflict_on_later_page_is_refused(self):
        pages = [
            {"body": "[]", "header": "x-next-page: 2\nx-total-pages: 2\n"},
            {"body": "[]", "header": "x-next-page:\nx-total-pages: 2\nx-prev-page: 5\n"},
        ]
        self.assertRefused(self.run_wrapper(target="feature/x", pages=pages), "pagination X-Prev-Page is inconsistent")

    def test_per_page_changing_across_pages_is_refused(self):
        pages = [
            {"body": "[]", "header": "x-next-page: 2\nx-total-pages: 2\nx-per-page: 100\n"},
            {"body": "[]", "header": "x-next-page:\nx-total-pages: 2\nx-per-page: 50\n"},
        ]
        self.assertRefused(self.run_wrapper(target="feature/x", pages=pages), "pagination X-Per-Page is inconsistent")

    def test_malformed_per_page_is_refused(self):
        pages = [{"body": "[]", "header": "x-next-page:\nx-total-pages: 1\nx-per-page: lots\n"}]
        self.assertRefused(self.run_wrapper(target="feature/x", pages=pages), "pagination X-Per-Page is inconsistent")

    def test_total_items_changing_across_pages_is_refused(self):
        pages = [
            {"body": "[]", "header": "x-next-page: 2\nx-total-pages: 2\nx-total: 105\n"},
            {"body": "[]", "header": "x-next-page:\nx-total-pages: 2\nx-total: 104\n"},
        ]
        self.assertRefused(self.run_wrapper(target="feature/x", pages=pages), "pagination X-Total is inconsistent")

    def test_non_array_body_is_refused(self):
        pages = [{"body": "{}", "header": TERMINAL_HEADER}]
        self.assertRefused(self.run_wrapper(target="feature/x", pages=pages), "empty or malformed")

    def test_duplicate_total_pages_on_later_page_is_refused(self):
        pages = [
            {"body": "[]", "header": "x-next-page: 2\nx-total-pages: 2\n"},
            {"body": "[]", "header": "x-next-page:\nx-total-pages: 2\nx-total-pages: 2\n"},
        ]
        self.assertRefused(self.run_wrapper(target="feature/x", pages=pages), "pagination metadata was inconsistent")

    def test_total_pages_changing_across_pages_is_refused(self):
        pages = [
            {"body": "[]", "header": "x-next-page: 2\nx-total-pages: 3\n"},
            {"body": "[]", "header": "x-next-page:\nx-total-pages: 2\n"},
        ]
        self.assertRefused(self.run_wrapper(target="feature/x", pages=pages), "pagination metadata was inconsistent")

    def test_total_pages_disappearing_on_later_page_is_refused(self):
        pages = [
            {"body": "[]", "header": "x-next-page: 2\nx-total-pages: 2\n"},
            {"body": "[]", "header": "x-next-page:\n"},
        ]
        self.assertRefused(self.run_wrapper(target="feature/x", pages=pages), "pagination metadata was inconsistent")

    def test_consistent_multi_page_totals_are_allowed(self):
        pages = [
            {"body": json.dumps([{"name": "release/*"}]), "header": "x-next-page: 2\nx-total-pages: 3\n"},
            {"body": json.dumps([{"name": "hotfix/*"}]), "header": "x-next-page: 3\nx-total-pages: 3\n"},
            {"body": "[]", "header": "x-next-page:\nx-total-pages: 3\n"},
        ]
        self.assertEqual(self.payload(target="feature/retarget", pages=pages), {"target_branch": "feature/retarget"})

    # -- refused: cross-project / unverifiable MR scope ---------------------
    def test_mr_from_other_project_is_refused(self):
        mr = json.dumps({"target_project_id": 99, "source_project_id": 99})
        self.assertRefused(self.run_wrapper(target="feature/x", mr_body=mr), "unverifiable or cross-project")

    def test_cross_project_fork_mr_is_refused(self):
        mr = json.dumps({"target_project_id": 42, "source_project_id": 7})
        self.assertRefused(self.run_wrapper(target="feature/x", mr_body=mr), "unverifiable or cross-project")

    def test_project_lookup_error_is_refused(self):
        self.assertRefused(self.run_wrapper(target="feature/x", project_status=500), "project lookup failed")

    def test_mr_lookup_error_is_refused(self):
        self.assertRefused(self.run_wrapper(target="feature/x", mr_status=404), "MR lookup failed")

    def test_unverifiable_mr_scope_is_refused(self):
        self.assertRefused(self.run_wrapper(target="feature/x", mr_status=200, mr_body="not json"), "unverifiable or cross-project")

    def test_non_numeric_project_id_is_refused(self):
        self.assertRefused(self.run_wrapper(target="feature/x", project_body='{"id": "not-an-id"}'), "unverifiable or cross-project")

    def test_same_project_mr_is_allowed(self):
        mr = json.dumps({"target_project_id": 42, "source_project_id": 42})
        self.assertEqual(self.payload(target="feature/x", pages=[{"body": "[]"}], mr_body=mr),
                         {"target_branch": "feature/x"})

    def test_malformed_response_is_refused(self):
        pages = [{"body": "this is not json"}]
        self.assertRefused(self.run_wrapper(target="feature/x", pages=pages), "malformed")

    def test_empty_first_page_is_refused(self):
        self.assertRefused(self.run_wrapper(target="feature/x", pages=[{"body": ""}]), "empty or malformed")

    def test_empty_later_page_is_refused(self):
        pages = [{"body": "[]", "header": "x-next-page: 2\n"}, {"body": ""}]
        self.assertRefused(self.run_wrapper(target="feature/x", pages=pages), "empty or malformed")

    def test_unverifiable_pattern_is_refused(self):
        pages = [{"body": json.dumps([{"name": "{main,develop}"}])}]
        self.assertRefused(self.run_wrapper(target="feature/x", pages=pages), "unverifiable")

    def test_malformed_target_is_refused(self):
        for branch in ("bad branch", "feature/../evil", "trailing.", "ends.lock", "has:colon", "a~b"):
            with self.subTest(branch=branch):
                self.assertRefused(self.run_wrapper(target=branch), "not a valid branch name")

    def test_dash_prefixed_target_is_refused(self):
        self.assertRefused(self.run_wrapper(target=None, extra=["--nope"]), "not a valid branch name")

    def test_override_argument_is_rejected(self):
        self.assertRefused(self.run_wrapper(target="develop", extra=["--allow-protected-target"]), "no target override is supported")


class MatcherVerdictTests(unittest.TestCase):
    """The protection matcher must emit an explicit verdict token; only a
    verified non-match ("clear") may allow an update. Unexpected errors must
    never emit "clear"."""

    SCRIPT_TEXT = (
        "mr_update_branch_is_protected() {\n"
        + _function("mr_update_branch_is_protected")
        + "\n}\nmr_update_branch_is_protected \"$1\"\n"
    )

    def verdict(self, branch, payload):
        result = subprocess.run(
            ["zsh", "-c", self.SCRIPT_TEXT, "test", branch],
            input=payload, text=True, capture_output=True,
        )
        return result.stdout.strip()

    def test_clear_only_for_verified_non_match(self):
        self.assertEqual(self.verdict("feature/x", "[]"), "clear")
        self.assertEqual(self.verdict("feature/x", '[{"name": "release/*"}]'), "clear")

    def test_protected_on_exact_and_wildcard_match(self):
        self.assertEqual(self.verdict("release/1.0", '[{"name": "release/*"}]'), "protected")
        self.assertEqual(self.verdict("feature/x", '[{"name": "feature/x"}]'), "protected")

    def test_unknown_on_unverifiable_evidence(self):
        for payload in ("", "   ", "not json", "{}", '"str"', "[1]", '[{"noname": "x"}]', '[{"name": "{a,b}"}]'):
            with self.subTest(payload=payload):
                self.assertEqual(self.verdict("feature/x", payload), "unknown")


if __name__ == "__main__":
    unittest.main()
