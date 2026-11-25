#!/usr/bin/env python3
"""Offline regression tests for transcript/artifact secret scanning.

Every value used in this suite is synthetic (fixture-only, e.g. the
FAKE_VALUE_DO_NOT_USE canary). The scanner under test must never echo any
matched content: each failure test asserts the secret-like bytes it planted
never appear in the scanner's combined output.
"""

import base64
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

SCANNER = Path(__file__).resolve().parents[1] / "scan-session-secrets.py"

# High-entropy synthetic token (no credential prefix). Entropy must exceed the
# scanner threshold of 4.2 bits/char while staying a fixture-only value.
HIGH_ENTROPY_TOKEN = b"Zk9m2Qp7Lw4Rt8Yb3Vc6Xh1Jn5Gd0As"  # 32 unique-ish chars


class ScannerTests(unittest.TestCase):
    maxDiff = None

    def run_scanner(self, *paths: str) -> subprocess.CompletedProcess[str]:
        return subprocess.run(
            [sys.executable, str(SCANNER), *paths],
            capture_output=True, text=True, check=False,
        )

    def scan(self, payload: bytes) -> subprocess.CompletedProcess[str]:
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "transcript.log"
            path.write_bytes(payload)
            return self.run_scanner(str(path))

    def assert_no_planted_value_in_output(
        self, result: subprocess.CompletedProcess[str], *values: bytes
    ) -> None:
        combined = (result.stdout or "") + (result.stderr or "")
        for value in values:
            self.assertNotIn(value.decode(), combined)
            self.assertNotIn(base64.b64encode(value).decode(), combined)

    # ── pass path ────────────────────────────────────────────────────────

    def test_clean_transcript_passes(self) -> None:
        result = self.scan(b"agent: inspected metadata; no values emitted\n")
        self.assertEqual(result.returncode, 0)
        self.assertIn("[PASS]", result.stdout)

    def test_empty_directory_passes_with_zero_files(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            result = self.run_scanner(directory)
        self.assertEqual(result.returncode, 0)
        self.assertIn("scanned 0 file(s)", result.stdout)

    def test_no_args_is_usage_error(self) -> None:
        result = subprocess.run(
            [sys.executable, str(SCANNER)], capture_output=True, text=True, check=False
        )
        self.assertEqual(result.returncode, 2)
        self.assertIn("paths", result.stderr)

    # ── fail path (exit 1) ───────────────────────────────────────────────

    def test_canary_fails_and_is_not_repeated_in_diagnostic(self) -> None:
        result = self.scan(b"captured output: FAKE_VALUE_DO_NOT_USE\n")
        self.assertEqual(result.returncode, 1)
        self.assertIn("canary detected", result.stderr)
        self.assertNotIn("FAKE_VALUE_DO_NOT_USE", result.stderr)

    def test_secret_shape_fails_without_value_disclosure(self) -> None:
        synthetic_value = b"SYNTHETIC_VALUE_USED_ONLY_IN_TEST_7842"
        result = self.scan(b"client_secret=" + synthetic_value)
        self.assertEqual(result.returncode, 1)
        self.assert_no_planted_value_in_output(result, synthetic_value)

    def test_gitlab_token_shape_fails_without_value_disclosure(self) -> None:
        synthetic_token = b"glpat-SYNTHETIC0000000000000000"
        result = self.scan(b"token: " + synthetic_token + b"\n")
        self.assertEqual(result.returncode, 1)
        self.assertIn("GitLab token", result.stderr)
        self.assert_no_planted_value_in_output(result, synthetic_token)

    def test_aws_key_shape_fails_without_value_disclosure(self) -> None:
        synthetic_key = b"AKIAIOSFODNN7EXAMPLE"  # canonical AWS doc example key id
        result = self.scan(b"aws_access_key_id = " + synthetic_key + b"\n")
        self.assertEqual(result.returncode, 1)
        self.assertIn("AWS access key", result.stderr)
        self.assert_no_planted_value_in_output(result, synthetic_key)

    def test_private_key_header_fails(self) -> None:
        result = self.scan(b"-----BEGIN OPENSSH PRIVATE KEY-----\n")
        self.assertEqual(result.returncode, 1)
        self.assertIn("private key", result.stderr)

    def test_base64_decoded_canary_fails(self) -> None:
        encoded = base64.b64encode(b"FAKE_VALUE_DO_NOT_USE")
        result = self.scan(b"captured=" + encoded)
        self.assertEqual(result.returncode, 1)
        self.assertIn("base64-decoded", result.stderr)
        self.assertNotIn(encoded.decode(), result.stderr)

    def test_high_entropy_token_fails_without_value_disclosure(self) -> None:
        result = self.scan(b"issued " + b"aB3dE6gH9jK2mN5pQ8sT1vW4xZ7cF0hJ" + b" for the session\n")
        self.assertEqual(result.returncode, 1)
        self.assertIn("high-entropy", result.stderr)
        self.assert_no_planted_value_in_output(result, b"aB3dE6gH9jK2mN5pQ8sT1vW4xZ7cF0hJ")

    def test_directory_recursion_and_dedup(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "nested").mkdir()
            (root / "nested" / "a.log").write_bytes(b"see FAKE_VALUE_DO_NOT_USE\n")
            (root / "b.log").write_bytes(b"nothing to see\n")
            result = self.run_scanner(str(root))
        self.assertEqual(result.returncode, 1)
        self.assertIn("a.log", result.stderr)
        self.assertNotIn("b.log", result.stderr)

    def test_scanning_two_files_reports_both(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            first = Path(directory) / "one.log"
            second = Path(directory) / "two.log"
            first.write_bytes(b"client_secret=FIRSTSYNTHETICVALUE0001\n")
            second.write_bytes(b"password: SECONDSYNTHETICVALUE00002\n")
            result = self.run_scanner(str(first), str(second))
        self.assertEqual(result.returncode, 1)
        self.assertIn("one.log", result.stderr)
        self.assertIn("two.log", result.stderr)

    def test_unreadable_file_fails_closed(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "locked.log"
            path.write_bytes(b"harmless\n")
            path.chmod(0o000)
            try:
                # Capability probe: some runners (root, unrestricted ACLs) can
                # still read mode-000 files regardless of ownership, so the
                # denied scenario cannot be produced there. Skip rather than
                # assert runner-specific behavior.
                try:
                    with open(path, "rb"):
                        pass
                except PermissionError:
                    pass
                else:
                    self.skipTest(
                        "runner reads mode-000 files regardless of ownership "
                        "(e.g., root); permission-denied path not testable here"
                    )
                result = self.run_scanner(str(path))
            finally:
                path.chmod(0o644)
        self.assertEqual(result.returncode, 1)
        self.assertIn("unreadable input", result.stderr)

    # ── fail-closed input handling (exit 2, never a silent pass) ─────────

    def test_missing_path_fails_closed(self) -> None:
        result = self.run_scanner("/nonexistent/oelite-transcript-dir-150")
        self.assertEqual(result.returncode, 2)
        self.assertIn("[ERROR]", result.stderr)

    def test_symlink_path_is_refused(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            target = Path(directory) / "real.log"
            target.write_bytes(b"clean\n")
            link = Path(directory) / "link.log"
            link.symlink_to(target)
            result = self.run_scanner(str(link))
        self.assertEqual(result.returncode, 2)
        self.assertIn("symlink", result.stderr)

    def test_symlink_inside_directory_is_skipped(self) -> None:
        with tempfile.TemporaryDirectory() as directory, tempfile.TemporaryDirectory() as outside:
            root = Path(directory)
            (root / "clean.log").write_bytes(b"clean\n")
            outside_file = Path(outside) / "outside.log"
            outside_file.write_bytes(b"FAKE_VALUE_DO_NOT_USE\n")
            (root / "escape.log").symlink_to(outside_file)
            result = self.run_scanner(str(root))
        self.assertEqual(result.returncode, 0)
        self.assertIn("scanned 1 file(s)", result.stdout)

    # ── fail-closed traversal (AC-1a: unreadable directory never silently passes)
    # Runner-agnostic: probe the actual denial instead of testing identity
    # (geteuid), so privileged non-root runners and platforms where mode bits
    # are advisory skip consistently with the file-level twin below.

    def test_unreadable_directory_fails_closed(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            locked = root / "locked"
            locked.mkdir()
            (root / "clean.log").write_bytes(b"clean\n")
            # Plant a canary inside the unreadable directory: if traversal
            # silently skipped it, the run would exit 0 with "scanned 1".
            (locked / "hidden.log").write_bytes(b"FAKE_VALUE_DO_NOT_USE\n")
            locked.chmod(0o000)
            try:
                # Same capability probe as the file-level twin: if the runner
                # can still list the mode-000 directory, the denied scenario
                # is not testable here.
                try:
                    os.listdir(locked)
                except PermissionError:
                    pass
                else:
                    self.skipTest(
                        "runner traverses mode-000 directories regardless of "
                        "ownership (e.g., root); permission-denied path not "
                        "testable here"
                    )
                result = self.run_scanner(str(root))
            finally:
                locked.chmod(0o755)
        self.assertEqual(result.returncode, 2)
        self.assertIn("cannot traverse directory", result.stderr)
        self.assertIn("locked", result.stderr)
        self.assertNotIn("FAKE_VALUE_DO_NOT_USE", result.stderr)

    # ── base64 minimum (AC-1b: short encoded canaries are caught) ─────────

    def test_short_base64_encoded_canary_fails(self) -> None:
        # b64 of the 21-byte canary is 28 chars: below the 32-char token
        # threshold, so it must be caught by the base64-specific minimum.
        encoded = base64.b64encode(b"FAKE_VALUE_DO_NOT_USE")
        self.assertEqual(len(encoded), 28)
        result = self.scan(b"captured=" + encoded)
        self.assertEqual(result.returncode, 1)
        self.assertIn("base64-decoded", result.stderr)
        self.assertNotIn(encoded.decode(), result.stderr)

    def test_plain_long_word_is_not_flagged_as_base64(self) -> None:
        # Lowering the decode threshold must not flag ordinary prose.
        result = self.scan(b"agent re-evaluated the plan internationalization-wise\n")
        self.assertEqual(result.returncode, 0)
        self.assertIn("[PASS]", result.stdout)

    # ── CI job wiring contract (#173 scan remediation, Grace !211 125842) ──

    def _ci_job_block(self) -> str:
        ci_yml = Path(__file__).resolve().parents[2] / ".gitlab-ci.yml"
        text = ci_yml.read_text(encoding="utf-8")
        start = text.index("scan-session-secrets:")
        end = text.index("\n.uat-integration-auth:", start)
        return text[start:end]

    def test_ci_job_supplies_real_inputs_and_is_blocking(self) -> None:
        # The job must construct both input directories itself (no external
        # producer required in CI), invoke the scanner over them, and carry NO
        # allow_failure: a scanner failure (exit 1) blocks the pipeline.
        block = self._ci_job_block()
        self.assertIn('mkdir -p "$transcripts_dir" "$artifacts_dir"', block)
        self.assertIn("OELITE_SESSION_TRANSCRIPTS_DIR=\"$transcripts_dir\"", block)
        self.assertIn("OELITE_MR_ARTIFACTS_DIR=\"$artifacts_dir\"", block)
        self.assertIn("scripts/scan-session-secrets.py", block)
        self.assertNotIn("allow_failure", block)
        # MR-introduced files are the artifact surface the scan runs on.
        self.assertIn("--diff-filter=d", block)
        # The only fixture exclusion is the scanner's own source and the
        # offline suites that intentionally embed synthetic canary/pattern
        # values (wrapper harness included). The exclusion must stay exact —
        # no wildcard that could silently exempt broader content.
        self.assertIn(
            "scripts/scan-session-secrets.py|scripts/tests/test_scan_session_secrets.py|scripts/tests/run-wrapper-tests.sh) continue",
            block,
        )
        self.assertNotIn("scripts/*", block)
        # The scanner is invoked fail-closed on missing inputs elsewhere; the
        # job-level guards were replaced by the job supplying real directories.

    def test_variable_reference_rhs_is_not_a_credential_finding(self) -> None:
        # A pure shell variable reference cannot be a leaked literal secret.
        result = self.scan(b'client_secret="$OELITE_UAT_IAM_CLIENT_SECRET"\n')
        self.assertEqual(result.returncode, 0)
        self.assertIn("[PASS]", result.stdout)
        result = self.scan(b"password: ${SESSION_TOKEN_VAR}\n")
        self.assertEqual(result.returncode, 0)

    def test_literal_credential_assignment_still_fails(self) -> None:
        # The precision fix must not excuse literal values, including ones that
        # merely *mention* a variable name elsewhere on the line.
        synthetic_value = b"SYNTHETIC_LITERAL_VALUE_9876"
        result = self.scan(b'client_secret="' + synthetic_value + b'"\n')
        self.assertEqual(result.returncode, 1)
        self.assert_no_planted_value_in_output(result, synthetic_value)
        # Mixed reference + literal suffix is still a candidate literal.
        result = self.scan(b"password=$BASE_VAR-lit3ralSuffix0123\n")
        self.assertEqual(result.returncode, 1)


if __name__ == "__main__":
    unittest.main()
