#!/usr/bin/env python3
"""Exercise production command with subprocess transport doubles; never contact GitLab."""
import json
import os
from pathlib import Path
import shlex
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).parents[2]
WRAPPER_PATH = ROOT / "scripts/oelite-gitlab.sh"
WRAPPER = WRAPPER_PATH.read_text()
COMMAND = WRAPPER.split("cmd_mr_pipeline_create() {", 1)[1].split("\ncmd_pipeline_run()", 1)[0]
SHA = "a" * 40
PAT = "test-transport-not-a-credential"


GIT_DOUBLE = r'''#!/bin/sh
set -eu
python3 - "$OELITE_MOCK_DIR/argv.json" "$@" <<'PY'
import json
import sys
from pathlib import Path
Path(sys.argv[1]).write_text(json.dumps(sys.argv[2:]))
PY
python3 - "$OELITE_MOCK_DIR/env-meta.json" <<'PY'
import json
import os
import sys
from pathlib import Path
pat = os.environ.get("OELITE_EXPECTED_PAT", "")
Path(sys.argv[1]).write_text(json.dumps({
    "askpass_present": bool(os.environ.get("GIT_ASKPASS")),
    "pat_variable_present": os.environ.get("OELITE_MR_PIPELINE_PAT") == pat,
    "pat_in_other_environment_value": any(
        key not in ("OELITE_MR_PIPELINE_PAT", "OELITE_EXPECTED_PAT") and pat and pat in value
        for key, value in os.environ.items()
    ),
}))
PY
printf '%s\n' "${GIT_ASKPASS:-}" > "$OELITE_MOCK_DIR/askpass-path"
if [ "$OELITE_TEST_MODE" = git-error ]; then
  exit 1
fi
case " $* " in
  *" git@code.phanes.ltd:"*)
    if [ "$OELITE_TEST_MODE" = https-fallback ] || [ "$OELITE_TEST_MODE" = https-fails ] || [ "$OELITE_TEST_MODE" = invalid-pat ] || [ "$OELITE_TEST_MODE" = signal ]; then
      exit 1
    fi
    ;;
esac
case " $* " in
  *" https://code.phanes.ltd/"*)
    if [ "$OELITE_TEST_MODE" = https-fails ] || [ "$OELITE_TEST_MODE" = invalid-pat ]; then
      exit 1
    fi
    user="$($GIT_ASKPASS 'Username for https://code.phanes.ltd' 2>/dev/null)"
    mode_before=$(python3 - "$GIT_ASKPASS" <<'PY'
import os
import stat
import sys
print(oct(stat.S_IMODE(os.stat(sys.argv[1]).st_mode)))
PY
)
    password="$($GIT_ASKPASS 'Password for https://code.phanes.ltd' 2>/dev/null)"
    python3 - "$OELITE_MOCK_DIR/askpass-meta.json" "$user" "$password" "$mode_before" <<'PY'
import json
import sys
from pathlib import Path
Path(sys.argv[1]).write_text(json.dumps({
    "username": sys.argv[2],
    "password_matches": sys.argv[3] == "test-transport-not-a-credential",
    "mode": sys.argv[4],
}))
PY
    helper_value=$(GIT_CONFIG_GLOBAL="$OELITE_GLOBAL_CONFIG" GIT_CONFIG_SYSTEM=/dev/null \
      "$OELITE_REAL_GIT" -c credential.helper= -c credential.useHttpPath=true \
      config --get credential.helper || true)
    use_http_path=$(GIT_CONFIG_GLOBAL="$OELITE_GLOBAL_CONFIG" GIT_CONFIG_SYSTEM=/dev/null \
      "$OELITE_REAL_GIT" -c credential.helper= -c credential.useHttpPath=true \
      config --get credential.useHttpPath || true)
    config_view=$(GIT_CONFIG_GLOBAL="$OELITE_GLOBAL_CONFIG" GIT_CONFIG_SYSTEM=/dev/null \
      "$OELITE_REAL_GIT" -c credential.helper= -c credential.useHttpPath=true \
      config --list --show-origin)
    printf '%s\n' "$config_view" > "$OELITE_MOCK_DIR/config-view"
    python3 - "$OELITE_MOCK_DIR/config-meta.json" "$helper_value" "$use_http_path" <<'PY'
import json
import sys
from pathlib import Path
Path(sys.argv[1]).write_text(json.dumps({
    "helper_empty": sys.argv[2] == "",
    "use_http_path": sys.argv[3] == "true",
}))
PY
    ;;
esac
printf 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\trefs/heads/feature/test\n'
if [ "$OELITE_TEST_MODE" != stale ]; then
  printf 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\trefs/merge-requests/1268/head\n'
fi
'''


class CommandTests(unittest.TestCase):
    def setUp(self):
        self.real_git = shutil.which("git")
        self.real_mktemp = shutil.which("mktemp")
        self.assertIsNotNone(self.real_git)
        self.assertIsNotNone(self.real_mktemp)

    def _write_executable(self, path, content):
        path.write_text(content)
        path.chmod(0o755)

    def run_command(self, mode, project=None, fault=None):
        mr = {"iid": 1268, "project_id": 102, "source_project_id": 102,
              "target_project_id": 102, "state": "opened", "sha": SHA,
              "source_branch": "feature/test", "diff_refs": {"head_sha": SHA}}
        project = project or {"id": 102, "ssh_url_to_repo": "git@code.phanes.ltd:oelite/test.git",
                              "http_url_to_repo": "https://code.phanes.ltd/oelite/test.git"}
        pipeline = {"id": 42, "sha": SHA, "source": "merge_request_event",
                    "ref": "refs/merge-requests/1268/head", "status": "created"}
        temp_object = tempfile.TemporaryDirectory(prefix="oelite-mr-pipeline-")
        self.addCleanup(temp_object.cleanup)
        temp = Path(temp_object.name)
        mock_dir = temp / "mock"
        mock_dir.mkdir()
        bin_dir = temp / "bin"
        bin_dir.mkdir()
        self._write_executable(bin_dir / "git", GIT_DOUBLE)
        if fault == "chmod":
            self._write_executable(bin_dir / "chmod", "#!/bin/sh\nexit 77\n")
        elif mode == "signal":
            self._write_executable(bin_dir / "chmod", "#!/bin/sh\nkill -TERM \"$PPID\"\nsleep 1\nexit 77\n")
        global_config = temp / "global.gitconfig"
        global_config.write_text("[credential]\n\thelper = store\n")
        env = os.environ.copy()
        env.update({
            "PATH": str(bin_dir) + os.pathsep + env["PATH"],
            "TMPDIR": str(temp / "tmp") + os.sep,
            "OELITE_MOCK_DIR": str(mock_dir),
            "OELITE_TEST_MODE": mode,
            "OELITE_EXPECTED_PAT": PAT,
            "OELITE_REAL_GIT": self.real_git,
            "OELITE_REAL_MKTEMP": self.real_mktemp,
            "OELITE_GLOBAL_CONFIG": str(global_config),
        })
        (temp / "tmp").mkdir()
        pat_expr = 'print test-transport-not-a-credential'
        if mode == "missing-pat":
            pat_expr = 'print ""'
        elif mode == "invalid-pat":
            pat_expr = 'print invalid-transport-token'
        prelude = '''
set -euo pipefail
rehash
umask() {
  if [[ "$#" -eq 1 ]]; then print -r -- "$1" > "$OELITE_MOCK_DIR/last-umask"; fi
  builtin umask "$@"
}
umask 027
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
POSTED=no
''' % pat_expr
        assignments = "\n".join("typeset -gx " + key + "=" + shlex.quote(value) for key, value in {
            "MR": json.dumps(mr), "PROJECT": json.dumps(project), "PIPELINE": json.dumps(pipeline),
            "MODE": mode, "SCRIPT_DIR": str(ROOT / "scripts")}.items())
        mktemp_override = """
mktemp() {
  path=$("$OELITE_REAL_MKTEMP" -d "$TMPDIR/oelite.XXXXXX")
  print -r -- "$path" > "$OELITE_MOCK_DIR/mktemp-path"
  print -r -- "$path"
}
"""
        if fault == "write":
            mktemp_override += '\ncat() { return 77; }\n'
        script = prelude + assignments + "\n" + mktemp_override
        script += "\nrehash\ncmd_mr_pipeline_create() {" + COMMAND
        script += "\ncmd_mr_pipeline_create oelite/test 1268 ethan\n"
        result = subprocess.run(["zsh", "-c", script], text=True, capture_output=True, env=env)
        result._test_temp = temp
        result._test_mock_dir = mock_dir
        return result

    def _json(self, result, name):
        return json.loads((result._test_mock_dir / name).read_text())

    def _assert_behavioral_cleanup(self, result):
        path_file = result._test_mock_dir / "askpass-path"
        if not path_file.exists() or not path_file.read_text().strip():
            path_file = result._test_mock_dir / "mktemp-path"
        self.assertTrue(path_file.exists(), result.stdout + result.stderr)
        temp_path = Path(path_file.read_text().strip())
        askpass_path = temp_path if temp_path.name == "askpass" else temp_path / "askpass"
        self.assertFalse(askpass_path.exists(), "askpass helper survived invocation")
        self.assertFalse(temp_path.exists(), "askpass directory survived invocation")
        self.assertNotIn(PAT, result.stdout + result.stderr)
        for path in result._test_mock_dir.iterdir():
            if path.is_file():
                self.assertNotIn(PAT, path.read_text(errors="replace"))

    def test_success(self):
        result = self.run_command("success")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(result.stdout.count("POST:"), 1)
        self.assertIn("head reverified", result.stdout)

    def test_https_fallback_creates_pipeline_and_observes_real_askpass(self):
        result = self.run_command("https-fallback")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(result.stdout.count("POST:"), 1)
        self.assertIn("head reverified", result.stdout)
        self._assert_behavioral_cleanup(result)
        self.assertEqual((result._test_mock_dir / "last-umask").read_text().strip(), "027")
        askpass = self._json(result, "askpass-meta.json")
        self.assertEqual(askpass, {"username": "oauth2", "password_matches": True, "mode": "0o700"})
        self.assertTrue(self._json(result, "env-meta.json")["pat_variable_present"])
        self.assertFalse(self._json(result, "env-meta.json")["pat_in_other_environment_value"])
        self.assertTrue(self._json(result, "config-meta.json")["helper_empty"])
        self.assertTrue(self._json(result, "config-meta.json")["use_http_path"])
        argv = json.loads((result._test_mock_dir / "argv.json").read_text())
        self.assertIn("credential.helper=", argv)
        self.assertIn("credential.useHttpPath=true", argv)
        self.assertNotIn(PAT, argv)
        # The real Git config view must show the configured helper is overridden,
        # and must never contain the PAT.
        config_view = (result._test_mock_dir / "config-view").read_text()
        self.assertIn("helper=store", config_view)
        self.assertIn("credential.helper=", config_view)
        self.assertNotIn(PAT, config_view)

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

    def test_write_failure_cleans_up_and_restores_umask(self):
        result = self.run_command("https-fallback", fault="write")
        self.assertNotIn("POST:", result.stdout)
        self._assert_behavioral_cleanup(result)
        self.assertEqual((result._test_mock_dir / "last-umask").read_text().strip(), "027")

    def test_chmod_failure_cleans_up_and_restores_umask(self):
        result = self.run_command("https-fallback", fault="chmod")
        self.assertNotIn("POST:", result.stdout)
        self._assert_behavioral_cleanup(result)
        self.assertEqual((result._test_mock_dir / "last-umask").read_text().strip(), "027")

    def test_https_read_failure_cleans_up_and_restores_umask(self):
        result = self.run_command("https-fails")
        self.assertNotIn("POST:", result.stdout)
        self.assertIn("Cannot read trusted HTTPS Git refs", result.stderr)
        self._assert_behavioral_cleanup(result)
        self.assertEqual((result._test_mock_dir / "last-umask").read_text().strip(), "027")

    def test_signal_after_temp_creation_cleans_up_and_restores_umask(self):
        result = self.run_command("signal")
        self.assertNotIn("POST:", result.stdout)
        self.assertNotIn(PAT, result.stdout + result.stderr)
        self._assert_behavioral_cleanup(result)
        self.assertEqual((result._test_mock_dir / "last-umask").read_text().strip(), "027")

    def test_secret_handling_source_guards_remain_present(self):
        source = WRAPPER_PATH.read_text()
        self.assertIn("credential.helper=", source)
        self.assertIn("credential.useHttpPath=true", source)
        self.assertIn("umask 077", source)
        self.assertIn("trap '_askpass_cleanup' EXIT", source)
        self.assertIn("trap '_askpass_cleanup; return 130' INT TERM", source)
        self.assertIn("trap '_askpass_cleanup; return 1' ERR", source)
        self.assertNotIn("credential.helper store", source)


if __name__ == "__main__":
    unittest.main()
