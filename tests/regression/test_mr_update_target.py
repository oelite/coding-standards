#!/usr/bin/env python3
"""Exercise mr-update compatibility, literal encoding, and fail-closed targeting."""
import json
import subprocess
import unittest
from pathlib import Path


SCRIPT = Path(__file__).resolve().parents[2] / "scripts/oelite-gitlab.sh"


def command_body():
    source = SCRIPT.read_text()
    return source.split("cmd_mr_update() {", 1)[1].split("\n}\n", 1)[0]


HARNESS = """
validate_agent() { return 0; }
url_encode_path() { printf '%s' "$1"; }
get_pat() { printf 'unused'; }
api_put() { printf '%s\\n' "$3"; _API_STATUS=200; }
cmd_mr_update() {
""" + command_body() + """
}
cmd_mr_update "$@"
"""


class MrUpdateTargetTests(unittest.TestCase):
    def run_wrapper(self, title="", description="", target=None):
        args = ["zsh", "-c", HARNESS, "test", "oelite/uranus/orion", "124", "ethan", title, description]
        if target is not None:
            args.append(target)
        return subprocess.run(args, text=True, capture_output=True)

    def payload(self, title="", description=""):
        result = self.run_wrapper(title, description)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        return json.loads(result.stdout.splitlines()[0])

    def test_existing_title_description_call(self):
        self.assertEqual(self.payload("title", "description"), {"title": "title", "description": "description"})

    def test_empty_target_is_omitted(self):
        self.assertEqual(self.payload(), {})

    def test_values_are_literal(self):
        title = "don't expand $HOME or `id`"
        description = "first line\nsecond 'quoted' line\\n"
        self.assertEqual(self.payload(title, description), {"title": title, "description": description})

    def test_any_non_empty_target_fails_closed_without_api_call(self):
        for branch in ("main", "master", "develop", "uat", "feature/retarget", "refs/heads/main", "bad branch"):
            with self.subTest(branch=branch):
                result = self.run_wrapper(target=branch)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("protection status cannot be verified safely", result.stderr)
                self.assertEqual(result.stdout, "")

    def test_extra_override_argument_is_rejected(self):
        result = subprocess.run(
            ["zsh", "-c", HARNESS, "test", "oelite/uranus/orion", "124", "ethan", "", "", "develop", "--allow-protected-target"],
            text=True,
            capture_output=True,
        )
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("no target override is supported", result.stderr)
        self.assertEqual(result.stdout, "")


if __name__ == "__main__":
    unittest.main()
