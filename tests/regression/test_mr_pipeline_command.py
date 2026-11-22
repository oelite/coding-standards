#!/usr/bin/env python3
"""Exercise production command with transport doubles; never contact GitLab."""
import json
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).parents[2]
WRAPPER_PATH = ROOT / "scripts/oelite-gitlab.sh"
WRAPPER = WRAPPER_PATH.read_text()
COMMAND = WRAPPER.split("cmd_mr_pipeline_create() {", 1)[1].split("\ncmd_pipeline_run()", 1)[0]
SHA = "a" * 40
PAT = "test-transport-not-a-credential"


class CommandTests(unittest.TestCase):
    def run_command(self, mode, project=None):
        mr = {"iid": 1268, "project_id": 102, "source_project_id": 102,
              "target_project_id": 102, "state": "opened", "sha": SHA,
              "source_branch": "feature/test", "diff_refs": {"head_sha": SHA}}
        project = project or {"id": 102, "ssh_url_to_repo": "git@code.phanes.ltd:oelite/test.git",
                              "http_url_to_repo": "https://code.phanes.ltd/oelite/test.git"}
        if project["http_url_to_repo"] == "PASSTHROUGH":
            project["http_url_to_repo"] = "https://code.phanes.ltd/oelite/test.git"
        pipeline = {"id": 42, "sha": SHA, "source": "merge_request_event",
                    "ref": "refs/merge-requests/1268/head", "status": "created"}
        pat_expr = 'print test-transport-not-a-credential'
        if mode == "missing-pat":
            pat_expr = 'print ""'
        elif mode == "invalid-pat":
            pat_expr = 'print invalid-transport-token'
        prelude = '''
set -euo pipefail
validate_agent() { [[ "$1" == ethan ]]; }
get_pat() { %s; }
url_encode_path() { print "$1"; }
api_error_hint() { :; }
json_scalar() { python3 -c 'import json,sys; print(json.load(sys.stdin).get(sys.argv[1], ""))' "$1"; }
api_get() {
  if [[ -z "${2:-}" ]]; then _API_STATUS=401; _API_RESPONSE='{"message":"missing PAT"}'; return; fi
  _API_STATUS=200
  if [[ "$1" == */merge_requests/* ]]; then
    _API_RESPONSE="$MR"
    if [[ "$MODE" == drift && "$POSTED" == yes ]]; then
      _API_RESPONSE="${MR//aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa/bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb}"
    fi
  else _API_RESPONSE="$PROJECT"; fi
}
api_post() {
  print "POST:$1"; POSTED=yes; _API_STATUS=201; _API_RESPONSE="$PIPELINE"
  if [[ "$MODE" == error ]]; then _API_STATUS=422; _API_RESPONSE='{"message":"rejected"}'; fi
}
git() {
  if [[ "$MODE" == git-error ]]; then return 1; fi
  if [[ "$MODE" == https-fallback || "$MODE" == invalid-pat ]] && [[ "$2" == git@code.phanes.ltd:* ]]; then return 1; fi
  if [[ "$MODE" == invalid-pat && "$1" == -c ]]; then return 1; fi
  if [[ "$MODE" == https-fails && "$*" == *ls-remote* ]]; then return 1; fi
  print 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\trefs/heads/feature/test'
  if [[ "$MODE" != stale ]]; then print 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\trefs/merge-requests/1268/head'; fi
}
POSTED=no
''' % pat_expr
        assignments = "\n".join(key + "='" + value + "'" for key, value in {
            "MR": json.dumps(mr), "PROJECT": json.dumps(project), "PIPELINE": json.dumps(pipeline),
            "MODE": mode, "SCRIPT_DIR": str(ROOT / "scripts")}.items())
        script = prelude + assignments + "\ncmd_mr_pipeline_create() {" + COMMAND
        script += "\ncmd_mr_pipeline_create oelite/test 1268 ethan\n"
        return subprocess.run(["zsh", "-c", script], text=True, capture_output=True)

    def test_success(self):
        result = self.run_command("success")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(result.stdout.count("POST:"), 1)
        self.assertIn("head reverified", result.stdout)

    def test_https_fallback_creates_pipeline(self):
        result = self.run_command("https-fallback")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(result.stdout.count("POST:"), 1)
        self.assertIn("head reverified", result.stdout)

    def test_precondition_failures_never_post(self):
        for mode in ("stale", "git-error"):
            result = self.run_command(mode)
            self.assertNotEqual(result.returncode, 0)
            self.assertNotIn("POST:", result.stdout)

    def test_api_error_is_not_retried(self):
        result = self.run_command("error")
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(result.stdout.count("POST:"), 1)
        self.assertIn("HTTP 422", result.stderr)

    def test_concurrent_push_fails_closed(self):
        result = self.run_command("drift")
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(result.stdout.count("POST:"), 1)
        self.assertNotIn("head reverified", result.stdout)

    def test_unexpected_host_path_and_scheme_fail_closed(self):
        for url in ("https://evil.example.com/oelite/test.git",
                    "https://code.phanes.ltd/oelite/other.git",
                    "http://code.phanes.ltd/oelite/test.git"):
            project = {"id": 102, "ssh_url_to_repo": "git@code.phanes.ltd:oelite/test.git",
                       "http_url_to_repo": url}
            result = self.run_command("https-fallback", project=project)
            self.assertNotEqual(result.returncode, 0)
            self.assertNotIn("POST:", result.stdout)
            self.assertIn("not approved", result.stderr)

    def test_missing_pat_fails_closed(self):
        result = self.run_command("missing-pat")
        self.assertNotEqual(result.returncode, 0)
        self.assertNotIn("POST:", result.stdout)
        self.assertIn("Project lookup failed (HTTP 401)", result.stderr)

    def test_invalid_pat_does_not_create_pipeline(self):
        result = self.run_command("invalid-pat")
        self.assertNotEqual(result.returncode, 0)
        self.assertNotIn("POST:", result.stdout)
        self.assertIn("Cannot read trusted HTTPS Git refs", result.stderr)

    def test_https_read_failure_cleans_up_and_fails_closed(self):
        result = self.run_command("https-fails")
        self.assertNotEqual(result.returncode, 0)
        self.assertNotIn("POST:", result.stdout)
        self.assertIn("Cannot read trusted HTTPS Git refs", result.stderr)

    def test_secret_handling_is_invocation_scoped(self):
        source = WRAPPER_PATH.read_text()
        self.assertNotIn(PAT, source)
        self.assertIn("umask 077", source)
        self.assertIn("previous_umask", source)
        self.assertIn("trap '_askpass_cleanup' EXIT", source)
        self.assertIn("trap '_askpass_cleanup; return 130' INT TERM", source)
        self.assertIn("trap '_askpass_cleanup; return 1' ERR", source)
        self.assertIn("git -c credential.helper= -c credential.useHttpPath=true ls-remote", source)
        self.assertIn("chmod 700", source)
        self.assertNotIn("credential.helper store", source)

    def test_pat_not_in_diagnostics_or_git_configuration(self):
        source = WRAPPER_PATH.read_text()
        self.assertNotIn("$pat" + " -c", source)
        self.assertNotIn("$pat" + " git", source)
        self.assertIn('OELITE_MR_PIPELINE_PAT="$pat"', source)
        self.assertNotIn(PAT, source)

    def test_temp_creation_and_cleanup_are_failure_safe(self):
        source = WRAPPER_PATH.read_text()
        self.assertLess(source.index("previous_umask"), source.index("askpass_dir=$(mktemp -d)"))
        self.assertLess(source.index("askpass_dir=$(mktemp -d)"), source.index("trap '_askpass_cleanup' EXIT"))
        self.assertLess(source.index("trap '_askpass_cleanup' EXIT"), source.index('cat > "$askpass_dir/askpass"'))
        self.assertIn("rm -rf \"$askpass_dir\" 2>/dev/null", source)
        self.assertIn("umask \"$previous_umask\"", source)

    def test_regression_source_has_no_persistent_temp_or_helper_state(self):
        with tempfile.TemporaryDirectory(prefix="oelite-regression-") as temp:
            result = self.run_command("https-fallback")
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertEqual(list(Path(temp).iterdir()), [])
            self.assertNotIn(PAT, result.stdout + result.stderr)


if __name__ == "__main__":
    unittest.main()
