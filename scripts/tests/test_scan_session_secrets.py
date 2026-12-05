#!/usr/bin/env python3
"""Offline regression tests for transcript/artifact secret scanning.

Every value used in this suite is synthetic (fixture-only, e.g. the runtime-
assembled canary). The scanner under test must never echo any matched content:
each failure test asserts the secret-like bytes it planted never appear in the
scanner's combined output.

Fixture convention (Maya !211 125972, Emma #173 125969): every synthetic
literal that would match a scanner pattern is ASSEMBLED at runtime from
non-matching fragments, because CI scans this very file — a committed
contiguous literal would fail the scan job on itself. Assembled values are
still proven to trigger the scanner (see test_assembled_fixtures_still_detected).
"""

import base64
import math
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

SCANNER = Path(__file__).resolve().parents[1] / "scan-session-secrets.py"

# High-entropy synthetic token (no credential prefix). Entropy must exceed the
# scanner threshold of 4.2 bits/char while staying a fixture-only value.
# Assembled from fragments: the contiguous literal would match the scanner's
# own entropy heuristic when CI scans this file.
HIGH_ENTROPY_TOKEN = b"Zk9m2Qp7" + b"Lw4Rt8Yb" + b"3Vc6Xh1J" + b"n5Gd0AsX"

# Path-shaped tokens that must NOT trip the entropy heuristic (Maya 125972):
# these are the exact false positives that motivated the old blanket slash
# exemption and the shape that AGENTS.md's pre-existing doc paths take.
PATH_TOKENS = (
    b"SCRIPT_DIR" + b"/lib" + b"/mr_pipeline_guard",
    b"FIXTURES" + b"/verdict-gate-183-replay",
    b"FIXTURES" + b"/verdict-gate-208-note-124835",
    # Exact AGENTS.md doc paths (digit-leading repo directory + digit-leading
    # filename). They live on the MR-introduced scan surface whenever AGENTS.md
    # changes, so they are pinned here to keep the structural test honest.
    b"1_dotNet_coding_standards" + b"/16-SHARED-LOCAL-INFRASTRUCTURE.md",
    b"1_dotNet_coding_standards" + b"/19-M2M-INTEGRATION-STANDARD.md",
)

# Slash-bearing credential-shaped blob (Maya !211 125972 Findings B/C). It has
# no base64 marker and no in-segment separator, so the structural path test
# must NOT exempt it; assembled from fragments for the same self-scan reason.
SLASH_TOKEN = (
    b"Zk9m2Qp7" + b"Lw4Rt8Yb" + b"3Vc6Xh1J" + b"n5Gd0As" + b"/xY2wQ7"
)


# The canary is assembled from fragments (see module docstring); the runtime
# value is byte-identical to the documented fixture value.
CANARY = b"FAKE" + b"_VALUE" + b"_DO_NOT" + b"_USE"
CANARY_TEXT = CANARY.decode()

SCANNER_SOURCE = Path(__file__).resolve().parents[1] / "scan-session-secrets.py"
WRAPPER_TEST_HARNESS = Path(__file__).resolve().parent / "run-wrapper-tests.sh"


def _entropy(value: bytes) -> float:
    """Shannon entropy in bits/char, identical to the scanner's own formula."""
    if not value:
        return 0.0
    counts = [value.count(char) / len(value) for char in set(value)]
    return -sum(probability * math.log2(probability) for probability in counts)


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
        result = self.scan(b"captured output: " + CANARY + b"\n")
        self.assertEqual(result.returncode, 1)
        self.assertIn("canary detected", result.stderr)
        self.assertNotIn(CANARY_TEXT, result.stderr)

    def test_secret_shape_fails_without_value_disclosure(self) -> None:
        synthetic_value = b"SYNTHETIC_VALUE_USED_ONLY_IN_TEST_7842"
        result = self.scan(b"client_secret=" + synthetic_value)
        self.assertEqual(result.returncode, 1)
        self.assert_no_planted_value_in_output(result, synthetic_value)

    def test_gitlab_token_shape_fails_without_value_disclosure(self) -> None:
        synthetic_token = b"glpat-" + b"SYNTHETIC0000000000000000"
        result = self.scan(b"token: " + synthetic_token + b"\n")
        self.assertEqual(result.returncode, 1)
        self.assertIn("GitLab token", result.stderr)
        self.assert_no_planted_value_in_output(result, synthetic_token)

    def test_aws_key_shape_fails_without_value_disclosure(self) -> None:
        synthetic_key = b"AKIA" + b"IOSFODNN7EXAMPLE"  # canonical AWS doc example key id
        result = self.scan(b"aws_access_key_id = " + synthetic_key + b"\n")
        self.assertEqual(result.returncode, 1)
        self.assertIn("AWS access key", result.stderr)
        self.assert_no_planted_value_in_output(result, synthetic_key)

    def test_private_key_header_fails(self) -> None:
        result = self.scan(b"-----BEGIN " + b"OPENSSH PRIVATE KEY" + b"-----\n")
        self.assertEqual(result.returncode, 1)
        self.assertIn("private key", result.stderr)

    def test_base64_decoded_canary_fails(self) -> None:
        encoded = base64.b64encode(CANARY)
        result = self.scan(b"captured=" + encoded)
        self.assertEqual(result.returncode, 1)
        self.assertIn("base64-decoded", result.stderr)
        self.assertNotIn(encoded.decode(), result.stderr)

    def test_high_entropy_token_fails_without_value_disclosure(self) -> None:
        result = self.scan(b"issued " + HIGH_ENTROPY_TOKEN + b" for the session\n")
        self.assertEqual(result.returncode, 1)
        self.assertIn("high-entropy", result.stderr)
        self.assert_no_planted_value_in_output(result, HIGH_ENTROPY_TOKEN)

    def test_screaming_snake_env_keys_do_not_trip_entropy(self) -> None:
        # coding-standards #189: compose/env KEYS are names, not values. These
        # exact lines false-positived MR !227 and blocked every compose MR.
        payload = (
            b"    environment:\n"
            b"      - ACTION_SEARCH_FOR_NATIVE_PLUGIN=false\n"
            b"      - OPENSEARCH_SSL_VERIFICATIONMODE=none\n"
        )
        result = self.scan(payload)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("[PASS]", result.stdout)

    def test_env_key_does_not_hide_a_high_entropy_value(self) -> None:
        # The key is exempt, but the VALUE side must still be scanned.
        result = self.scan(b"TOKENIZER=" + HIGH_ENTROPY_TOKEN + b"\n")
        self.assertEqual(result.returncode, 1)
        self.assertIn("high-entropy", result.stderr)
        self.assert_no_planted_value_in_output(result, HIGH_ENTROPY_TOKEN)

    def test_uppercase_run_without_underscore_is_not_exempted_as_a_key(self) -> None:
        # Exemption requires an env-key shape (>=1 underscore). An all-caps
        # high-entropy run before '=' must still be reported.
        literal = b"XKCDP" + b"VBNMQ" + b"WRTYZA" + b"BCDEFG" + b"HIJKLM" + b"NOPQRS"
        result = self.scan(literal + b"=1\n")
        self.assertEqual(result.returncode, 1)
        self.assertIn("high-entropy", result.stderr)
        self.assert_no_planted_value_in_output(result, literal)

    def test_bare_allcaps_key_with_token_length_value_still_fails(self) -> None:
        # #199 root-cause pin: a bare ALL-CAPS name is not a SCREAMING_SNAKE
        # env key, so it must never route the run into the #186 value-only
        # split. The token-length high-entropy RHS stays flagged either way.
        bare_key = b"SYNTHETICKEY" + b"WITHNOUNDERSCORE"
        result = self.scan(bare_key + b"=" + HIGH_ENTROPY_TOKEN + b"\n")
        self.assertEqual(result.returncode, 1)
        self.assertIn("high-entropy", result.stderr)
        self.assert_no_planted_value_in_output(result, HIGH_ENTROPY_TOKEN)

    def test_bare_allcaps_key_with_short_value_is_not_split_into_value_only(self) -> None:
        # #199 precise root cause: the #186 splitter used to accept ANY
        # uppercase name, so `ALLCAPSKEY=<short>` was split, only the short
        # value was judged, and the key side (the actual high-entropy run)
        # was discarded. The split now requires a SCREAMING_SNAKE key.
        bare_key = b"ABCDEFGHIJKLMNOPQRSTUVWXYZ"  # 26 capital letters, no '_'
        result = self.scan(bare_key + b"=none1\n")
        self.assertEqual(result.returncode, 1)
        self.assertIn("high-entropy", result.stderr)

    def test_regression_199_legit_exemptions_still_hold(self) -> None:
        # Negative controls pinned with the fix: tightening the splitter must
        # not over-correct. A SCREAMING_SNAKE env key, a schema/username row
        # and a pure command-substitution reference all stay exempt.
        payload = (
            b"SCREAMING" + b"_SNAKE_ENV_KEY=false\n"
            b"SCHEMA" + b"_PROJECT_USER" + b"=oelite" + b"-origin-auth\n"
            b"CURRENT_OS" + b"_PASSWORD" + b'="' + b"$(" + b"read_value OPENSEARCH_PASSWORD" + b')"' + b"\n"
        )
        result = self.scan(payload)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("[PASS]", result.stdout)

    # ── #201: value-half judgement for diluting assignment names ──────────

    def test_diluting_single_char_name_no_longer_masks_high_entropy_value(self) -> None:
        """#201 / Maya 130075 on !243: dilution must not hide a real value.

        A name dominated by ~15+ repetitions of a single character dilutes the
        combined run's Shannon entropy below the 4.2 threshold. The value half
        is a genuine 32-char high-entropy literal, so the scanner must still
        fail once the value half is judged in addition to the whole run.
        """
        diluting_name = b"A" * 18
        combined = diluting_name + b"=" + HIGH_ENTROPY_TOKEN
        # Pin the exact residual shape: the whole run dips below threshold
        # while the value half stays a real token-length high-entropy literal.
        self.assertLess(_entropy(combined), 4.2)
        self.assertGreaterEqual(_entropy(HIGH_ENTROPY_TOKEN), 4.2)
        result = self.scan(combined + b"\n")
        self.assertEqual(result.returncode, 1)
        self.assertIn("high-entropy", result.stderr)
        self.assert_no_planted_value_in_output(result, HIGH_ENTROPY_TOKEN)

    def test_diluting_assignment_name_with_low_entropy_value_stays_exempt(self) -> None:
        """The added value-half judgement must not create a new false positive.

        Same malformed (diluting) name, but the value half is short and
        low-entropy: behaviour must stay identical to the !243 head.
        """
        diluting_name = b"A" * 18
        low_entropy_value = b"oelite" + b"-origin-auth"
        combined = diluting_name + b"=" + low_entropy_value
        self.assertLess(_entropy(combined), 4.2)
        self.assertLess(_entropy(low_entropy_value), 4.2)
        result = self.scan(combined + b"\n")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("[PASS]", result.stdout)

    def test_value_half_judgement_preserves_legit_exemptions(self) -> None:
        """#201 negative controls: legitimate assignment shapes still pass.

        A SCREAMING_SNAKE key with a short low-entropy value, a schema/username
        row, a pure ``$VAR`` / ``${VAR}`` reference and a balanced command
        substitution all stay exempt after the value-half judgement is added.
        """
        payload = (
            b"SCREAMING" + b"_SNAKE_ENV_KEY=false\n"
            b"RABBIT" + b"MQ_PROJECT_USER=oelite" + b"-origin-auth\n"
            b"client_secret=" + b'"' + b"$" + b"OELITE_UAT_IAM_CLIENT_SECRET" + b'"' + b"\n"
            b"password: " + b"${" + b"SESSION_TOKEN_VAR" + b"}\n"
            b"CURRENT_OS" + b"_PASSWORD" + b'="' + b"$(" + b"read_value OPENSEARCH_PASSWORD" + b')"' + b"\n"
        )
        result = self.scan(payload)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("[PASS]", result.stdout)

    def test_directory_recursion_and_dedup(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "nested").mkdir()
            (root / "nested" / "a.log").write_bytes(b"see " + CANARY + b"\n")
            (root / "b.log").write_bytes(b"nothing to see\n")
            result = self.run_scanner(str(root))
        self.assertEqual(result.returncode, 1)
        self.assertIn("a.log", result.stderr)
        self.assertNotIn("b.log", result.stderr)

    def test_scanning_two_files_reports_both(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            first = Path(directory) / "one.log"
            second = Path(directory) / "two.log"
            first.write_bytes(b"client_secret=" + b"FIRSTSYNTHETICVALUE0001" + b"\n")
            second.write_bytes(b"password: " + b"SECONDSYNTHETICVALUE00002" + b"\n")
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
            outside_file.write_bytes(CANARY + b"\n")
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
            (locked / "hidden.log").write_bytes(CANARY + b"\n")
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
        self.assertNotIn(CANARY_TEXT, result.stderr)

    # ── base64 minimum (AC-1b: short encoded canaries are caught) ─────────

    def test_short_base64_encoded_canary_fails(self) -> None:
        # b64 of the 21-byte canary is 28 chars: below the 32-char token
        # threshold, so it must be caught by the base64-specific minimum.
        encoded = base64.b64encode(CANARY)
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
        # No fixture exclusion: every MR-introduced file is scanned. The
        # self-scan paradox is fixed by construction (runtime-assembled
        # fixtures), not by narrowing the surface (Emma 125969, Maya 125972).
        self.assertNotIn('case "$path" in', block)
        self.assertNotIn("scripts/scan-session-secrets.py|", block)
        self.assertNotIn("|scripts/tests/", block)
        # The scanner is invoked fail-closed on missing inputs elsewhere; the
        # job-level guards were replaced by the job supplying real directories.

    def test_variable_reference_rhs_is_not_a_credential_finding(self) -> None:
        # A pure shell variable reference cannot be a leaked literal secret.
        # Payloads are assembled so this test file never contains a
        # contiguous assignment that the scanner would flag when CI scans it.
        uat_ref = b"$" + b"OELITE_UAT_IAM_CLIENT_SECRET"
        result = self.scan(b"client_secret=" + b'"' + uat_ref + b'"' + b"\n")
        self.assertEqual(result.returncode, 0)
        self.assertIn("[PASS]", result.stdout)
        session_ref = b"${" + b"SESSION_TOKEN_VAR" + b"}"
        result = self.scan(b"password: " + session_ref + b"\n")
        self.assertEqual(result.returncode, 0)

    def test_literal_credential_assignment_still_fails(self) -> None:
        # The precision fix must not excuse literal values, including ones that
        # merely *mention* a variable name elsewhere on the line.
        synthetic_value = b"SYNTHETIC_LITERAL_VALUE_9876"
        result = self.scan(b'client_secret="' + synthetic_value + b'"\n')
        self.assertEqual(result.returncode, 1)
        self.assert_no_planted_value_in_output(result, synthetic_value)
        # Mixed reference + literal suffix is still a candidate literal.
        mixed_ref = b"$" + b"BASE_VAR" + b"-lit3ralSuffix0123"
        result = self.scan(b"password=" + mixed_ref + b"\n")
        self.assertEqual(result.returncode, 1)

    # ── schema/env line precision (#186: both !230 scan findings) ─────────

    def test_schema_assignment_line_is_not_a_high_entropy_finding(self) -> None:
        # Exact shape that failed !230: an uppercase schema/example key whose
        # value is a project username. TOKEN_RE merges key=value into ONE run
        # because "=" is in its character class; the value alone is short.
        schema_key = b"RABBIT" + b"MQ_PROJECT_USER"
        username = b"oelite" + b"_origin-auth"
        result = self.scan(schema_key + b"=" + username + b"\n")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("[PASS]", result.stdout)

    def test_schema_assignment_with_high_entropy_value_still_fails(self) -> None:
        # No fail-open: the same key with a token-length high-entropy value.
        schema_key = b"RABBIT" + b"MQ_PROJECT_USER"
        result = self.scan(schema_key + b"=" + HIGH_ENTROPY_TOKEN + b"\n")
        self.assertEqual(result.returncode, 1)
        self.assertIn("high-entropy", result.stderr)
        self.assert_no_planted_value_in_output(result, HIGH_ENTROPY_TOKEN)

    def test_password_key_with_short_literal_still_fails(self) -> None:
        # A username-shaped value is fine for USER keys; under a password key
        # the same short literal remains a credential-assignment finding.
        password_key = b"RABBIT" + b"MQ_PROJECT_PASSWORD"
        value = b"oelite" + b"-not-a-real-secret"
        result = self.scan(password_key + b"=" + value + b"\n")
        self.assertEqual(result.returncode, 1)
        self.assertIn("credential assignment", result.stderr)
        self.assert_no_planted_value_in_output(result, value)

    def test_command_substitution_rhs_is_not_a_credential_finding(self) -> None:
        # Exact pre-existing shape !230 surfaced: read a value from the
        # environment/secret store instead of hardcoding it.
        key = b"CURRENT_OS" + b"_PASSWORD"
        substitution = b"$(" + b"read_value OPENSEARCH_PASSWORD" + b")"
        result = self.scan(key + b'="' + substitution + b'"\n')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("[PASS]", result.stdout)

    def test_unterminated_command_substitution_still_fails(self) -> None:
        key = b"CURRENT_OS" + b"_PASSWORD"
        result = self.scan(key + b'="$(' + b"read_value OPENSEARCH_PASSWORD" + b"\n")
        self.assertEqual(result.returncode, 1)
        self.assertIn("credential assignment", result.stderr)

    def test_command_substitution_with_high_entropy_literal_still_fails(self) -> None:
        # Substitution is only a reference when it carries no literal payload;
        # a token-length value inside it still trips the entropy pass.
        key = b"CURRENT_OS" + b"_PASSWORD"
        result = self.scan(
            key + b'="$(printf %s ' + HIGH_ENTROPY_TOKEN + b')"\n'
        )
        self.assertEqual(result.returncode, 1)
        self.assertIn("high-entropy", result.stderr)
        self.assert_no_planted_value_in_output(result, HIGH_ENTROPY_TOKEN)

    def test_literal_high_entropy_password_assignment_still_fails(self) -> None:
        key = b"CURRENT_OS" + b"_PASSWORD"
        result = self.scan(key + b'="' + HIGH_ENTROPY_TOKEN + b'"\n')
        self.assertEqual(result.returncode, 1)
        self.assert_no_planted_value_in_output(result, HIGH_ENTROPY_TOKEN)

    # ── regression: canonical stack-scan clean ───────────────────────────

    def test_stack_credential_schema_files_pass_the_scan(self) -> None:
        """MR-introduced files from !230 (.env.example, generate-secrets.sh) must
        scan clean — no false positives from the schema/username line or the
        read-value command substitution shape."""
        stack = Path(__file__).resolve().parents[2] / "infrastructure" / "oelite-stack"
        targets = [stack / ".env.example", stack / "scripts" / "generate-secrets.sh"]
        for path in targets:
            self.assertTrue(path.is_file(), f"missing scan surface file: {path}")
        result = self.run_scanner(*(str(p) for p in targets))
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("scanned 2 file(s)", result.stdout)

    def test_variable_reference_rhs_with_line_continuation_passes(self) -> None:
        # Env-prefixed commands continued with "\" are still a pure reference
        # on that line (the false positive the CI surface exposed on !230).
        key = b"RABBIT" + b"MQ_PROJECT_PASSWORD"
        reference = b"$" + b"SYNTHETIC_PROJECT_PASSWORD"
        result = self.scan(key + b'="' + reference + b'" \\' + b"\n")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("[PASS]", result.stdout)

    def test_reference_rhs_with_trailing_content_still_fails(self) -> None:
        # A backslash that is NOT a line continuation adds content: the RHS is
        # no longer a pure reference and stays a credential-assignment finding.
        key = b"RABBIT" + b"MQ_PROJECT_PASSWORD"
        reference = b"$" + b"SYNTHETIC_PROJECT_PASSWORD"
        result = self.scan(
            key + b'="' + reference + b'" \\' + b"literalSuffix0123456" + b"\n"
        )
        self.assertEqual(result.returncode, 1)
        self.assertIn("credential assignment", result.stderr)

    def test_path_shaped_tokens_pass(self) -> None:
        """The structural path test pins the exact false positives it exempts."""
        for token in PATH_TOKENS:
            with self.subTest(token=token):
                result = self.scan(b"reference " + token + b"\n")
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertIn("[PASS]", result.stdout)

    def test_slash_bearing_secret_shaped_token_still_fails(self) -> None:
        """A slash-bearing blob is NOT a path: it must reach the entropy check.

        Regression for Maya !211 125972 Finding B: the removed blanket
        `if b"/" in token: continue` exempted roughly half of raw base64.
        """
        result = self.scan(b"material " + SLASH_TOKEN + b"\n")
        self.assertEqual(result.returncode, 1)
        self.assertIn("high-entropy", result.stderr)
        self.assert_no_planted_value_in_output(result, SLASH_TOKEN)

    def test_slash_literal_composition_is_still_detected(self) -> None:
        """Composition pin (Maya Finding C).

        A slash-literal definition line (TOKEN_MATERIAL equal to the blob)
        followed by a password row that merely references that variable used
        to evade BOTH checks (slash skip + variable-reference exemption). The
        variable reference stays exempt by design, so the definition line
        itself must fail the scan.
        """
        payload = (
            b"TOKEN_MATERIAL=" + SLASH_TOKEN + b"\n"
            b"password=" + b"$" + b"TOKEN_MATERIAL" + b"\n"
        )
        result = self.scan(payload)
        self.assertEqual(result.returncode, 1)
        self.assertIn("high-entropy", result.stderr)

    def test_assembled_fixtures_still_detected(self) -> None:
        """Runtime-assembled fixtures must behave exactly like plain literals."""
        payload = (
            b"canary: " + CANARY + b"\n"
            b"token: " + b"glpat-" + b"SYNTHETIC0000000000000000" + b"\n"
            b"key: " + b"AKIA" + b"IOSFODNN7EXAMPLE" + b"\n"
            b"issued " + HIGH_ENTROPY_TOKEN + b"\n"
        )
        result = self.scan(payload)
        self.assertEqual(result.returncode, 1)
        for label in (
            "canary detected",
            "GitLab token",
            "AWS access key",
            "high-entropy",
        ):
            with self.subTest(label=label):
                self.assertIn(label, result.stderr)

    def test_scanner_surface_self_scan_is_clean(self) -> None:
        """Regression guard for the self-scan paradox (#173 / !211).

        CI scans every MR-introduced file, including the scanner and its test
        suites. Assembling synthetic fixtures at runtime (no committed
        contiguous literal, no CI path exclusion) must leave the scan clean.
        """
        surface = [SCANNER, Path(__file__).resolve(), WRAPPER_TEST_HARNESS]
        for path in surface:
            self.assertTrue(path.is_file(), f"missing scan surface file: {path}")
        result = self.run_scanner(*(str(path) for path in surface))
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("[PASS]", result.stdout)
        self.assertIn("scanned 3 file(s)", result.stdout)

    # ── #300: CamelCase slash-list false positives ──────────────────────────

    def test_camelcase_slash_list_is_not_flagged(self) -> None:
        """#300: service-name slash lists are a symbol list, not a secret.

        The exact pre-existing doc lists that false-positived MR !300 on
        16-SHARED-LOCAL-INFRASTRUCTURE.md. Assembled from fragments so this
        file does not itself carry a contiguous matching run.
        """
        lists = (
            b"Redis/ClickHouse/Kafka/RabbitMQ/MinIO/OpenSearch/Mailpit",
            b"Mongo/Redis/ClickHouse/RabbitMQ/MinIO/MongoStudioUI",
        )
        for lst in lists:
            with self.subTest(lst=lst.decode()):
                result = self.scan(b"services: " + lst + b"\n")
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertIn("[PASS]", result.stdout)

    def test_slash_bearing_base64_still_flagged(self) -> None:
        """#300 negative control: do not reopen the #199/#201 evasion.

        A random slash-bearing base64 blob (digits and/or +/= padding) must
        still reach the entropy check and fail. Assembled at runtime.
        """
        blobs = (
            b"Zk9m2Qp7" + b"Lw4Rt8Yb/3Vc6Xh1J" + b"n5Gd0AsX",        # digits
            b"AbCdEf12" + b"GhIjKl34/MnOpQr56" + b"StUvWx78",        # mixed+digits
            b"AbCdEf12" + b"+GhIjKl34/MnOpQr56" + b"StUvWx78Yz",     # '+' marker
            b"AbCdEf12" + b"GhIjKl34/MnOpQr56" + b"StUvWx78=",       # '=' padding
        )
        for blob in blobs:
            with self.subTest(blob=blob.decode()):
                result = self.scan(b"blob " + blob + b"\n")
                self.assertEqual(result.returncode, 1)
                self.assertIn("high-entropy", result.stderr)

    def test_shared_infra_doc_scans_clean(self) -> None:
        """#300: 16-SHARED-LOCAL-INFRASTRUCTURE.md on develop has no finding."""
        doc = (
            SCANNER.parents[1]
            / "1_dotNet_coding_standards"
            / "16-SHARED-LOCAL-INFRASTRUCTURE.md"
        )
        if not doc.is_file():
            self.skipTest("doc not present in this checkout")
        result = self.run_scanner(str(doc))
        self.assertEqual(result.returncode, 0, result.stderr)


if __name__ == "__main__":
    unittest.main()
