#!/usr/bin/env python3
"""Scan explicitly supplied session transcripts and MR artifact files.

Reports only file names and finding categories, never matched credential values.
"""

from __future__ import annotations

import argparse
import base64
import binascii
import math
import os
import re
import stat
import sys
from pathlib import Path

# The canary value is assembled from fragments so the contiguous literal never
# appears in this file: the scanner scans its own source in CI (the artifact
# surface is every MR-introduced file), so a committed literal would make the
# job fail on itself. The assembled value is byte-identical at runtime
# (Maya !211 125972, Emma #173 125969).
CANARY = b"FAKE" + b"_VALUE" + b"_DO_NOT" + b"_USE"

# RHS shapes that are references to another source, never a literal value.
# Both are anchored to end the value: a reference that is followed by more
# characters is no longer "exactly one reference" and keeps matching below.
# A trailing line continuation ("\" then end of line) still counts as the end
# of the value, because it does not add content — e.g. an env-prefixed command
# continued onto the next line. A backslash followed by anything else does NOT
# qualify (fail-closed).
_ASSIGN_VALUE_END = rb"[ \t]*(?:(?:\r|\n|$|[#;])|\\[ \t]*(?:\r|\n|$))"
_VARIABLE_REFERENCE = rb"\$\{?[A-Za-z_][A-Za-z0-9_]*\}?"
# One balanced command substitution: at most one nesting level, never a
# newline, and never a quoted literal in the body. A quoted literal is exactly
# where a hardcoded value would hide, so such a substitution does NOT qualify
# and stays subject to the credential-assignment finding below. An
# unterminated "$(" also does not qualify (fail-closed).
_COMMAND_SUBSTITUTION = rb"\$\([^()\r\n\"']*(?:\([^()\r\n\"']*\)[^()\r\n\"']*)*\)"
_PURE_RHS_REFERENCE = (
    rb"(?:" + _VARIABLE_REFERENCE + rb"|" + _COMMAND_SUBSTITUTION + rb")[\"']?"
    + _ASSIGN_VALUE_END
)
PATTERNS = (
    ("GitLab token", re.compile(rb"glpat-[A-Za-z0-9_-]{20,}")),
    ("AWS access key", re.compile(rb"AKIA[0-9A-Z]{16}")),
    ("private key", re.compile(rb"-----BEGIN (?:RSA |EC |OPENSSH )?PRIVATE KEY-----")),
    # Precision (#173 scan wiring, extended for #186): a right-hand side that
    # is EXACTLY one shell variable reference — "$VAR", "${VAR}" — or EXACTLY
    # one balanced command substitution — "$(reader NAME)" — is a reference to
    # another source, never a literal value, so it cannot be a leaked
    # credential. Both are anchored to end the value; anything else (literal,
    # mixed reference+suffix, substitution followed by more content, or an
    # unterminated substitution) still matches. Literal material inside a
    # substitution stays covered by the prefix/entropy/base64 passes.
    ("credential assignment", re.compile(rb"(?i)(?:password|client_secret|access_token)\s*[:=]\s*[\"']?(?!" + _PURE_RHS_REFERENCE + rb")[^\s\"']{12,}")),
)
TOKEN_RE = re.compile(rb"(?<![A-Za-z0-9+/=_-])[A-Za-z0-9+/=_-]{32,}(?![A-Za-z0-9+/=_-])")
# Environment/config variable NAMES in SCREAMING_SNAKE_CASE (compose/env files)
# are not secret material, yet a 32+ char key such as
# ACTION_SEARCH_FOR_NATIVE_PLUGIN reaches the entropy pass and false-positives
# (coding-standards #189). Strip the key only when it sits immediately before
# '=' so the VALUE side is still scanned (a high-entropy value must still fail).
_ENV_KEY_RE = re.compile(rb"(?<![A-Za-z0-9_])([A-Z][A-Z0-9_]*_[A-Z0-9_]+)(?==)")
# Encoded credentials start shorter than raw tokens: the canary encodes to 28
# characters, so the base64 decode pass accepts runs from 16 characters while
# the high-entropy pass keeps the 32-character threshold above.
B64_TOKEN_RE = re.compile(rb"(?<![A-Za-z0-9+/=_-])[A-Za-z0-9+/=_-]{16,}(?![A-Za-z0-9+/=_-])")


class DirectoryUnavailable(Exception):
    """A directory could not be traversed; carries the path only, never OS detail."""

    def __init__(self, path: str) -> None:
        super().__init__(path)
        self.path = path


def _walk_error(error: OSError) -> None:
    # Fail closed: abort the whole traversal. OS error text is suppressed —
    # it can embed file content.
    raise DirectoryUnavailable(error.filename or "unknown path") from None


def collect_files(root: Path) -> set[Path]:
    files: set[Path] = set()
    for current, _dirnames, filenames in os.walk(root, followlinks=False, onerror=_walk_error):
        for name in filenames:
            candidate = Path(current) / name
            try:
                info = os.lstat(candidate)
            except OSError:
                raise DirectoryUnavailable(str(candidate)) from None
            if stat.S_ISLNK(info.st_mode):
                continue  # symlinks are never followed
            if stat.S_ISREG(info.st_mode):
                files.add(candidate)
    return files


_PATH_SEGMENT_RE = re.compile(rb"[A-Za-z0-9_][A-Za-z0-9_.\-]*")
# Uppercase SCREAMING_SNAKE environment-variable name (the left side of a
# schema/example row). The name MUST contain an underscore: a bare ALL-CAPS
# run is exactly the high-entropy-secret shape the scanner has to report, and
# #189 narrowed the env-key exemption to require a real SCREAMING_SNAKE key.
# Matching a bare uppercase run here would split ``ALLCAPSKEY=value``, judge
# only the (short) value half and drop the key side — the false negative that
# blocked !242 (maya 129743, coding-standards #199).
_ENV_ASSIGNMENT_NAME_RE = re.compile(rb"[A-Z][A-Z0-9]*_[A-Z0-9_]+")
# Leading path markers that are not identifier segments themselves.
_PATH_PREFIXES = (b"../", b"./", b"~/", b"/")
# #300: a CamelCase/ PascalCase identifier word — letters only, at least one
# uppercase. A slash-separated list of >=3 such segments (for example a list of
# service names Redis/ClickHouse/Kafka/RabbitMQ/MinIO/OpenSearch/Mailpit) is a
# symbol list, not a secret. Letters-only (no digits) and +/= -free by
# construction keeps the base64 evasion #199/#201 closed: a random slash-bearing
# base64 blob carries digits and/or +/= padding and stays subject to the entropy
# check.
_CAMELCASE_SEGMENT_RE = re.compile(rb"[A-Za-z]+")
_UPPER = frozenset(range(0x41, 0x5B))  # A-Z


def _is_camelcase_symbol_list(token: bytes) -> bool:
    """True for a slash list of >=3 CamelCase/PascalCase identifier words (#300).

    Service-name lists such as ``Redis/ClickHouse/Kafka/RabbitMQ/MinIO`` are a
    symbol list, not a high-entropy secret. A run qualifies only when it has a
    slash, carries no base64 marker (``+``/``=``), splits into at least three
    segments, and every segment is letters-only (``[A-Za-z]+``) and contains an
    uppercase letter. A digit anywhere — the base64 tell — or a ``+``/``=``
    marker disqualifies the run, so a random slash-bearing base64 blob still
    reaches the entropy check (keeps #199/#201 closed).
    """
    if b"/" not in token:
        return False
    if b"+" in token or b"=" in token:
        return False
    stripped = token
    for prefix in _PATH_PREFIXES:
        if stripped.startswith(prefix):
            stripped = stripped[len(prefix):]
            break
    segments = [segment for segment in stripped.split(b"/") if segment]
    if len(segments) < 3:
        return False
    for segment in segments:
        if not _CAMELCASE_SEGMENT_RE.fullmatch(segment):
            return False
        if not any(byte in _UPPER for byte in segment):
            return False
    return True


def _is_path_like_token(token: bytes) -> bool:
    """True only for structurally path-shaped slash-bearing runs.

    Exempts repository path/symbol references (for example SCRIPT_DIR/lib/x,
    FIXTURES/name-123, or the repo doc paths
    1_dotNet_coding_standards/16-SHARED-LOCAL-INFRASTRUCTURE.md) from the
    high-entropy heuristic while leaving a random slash-bearing blob — a
    base64 secret — subject to it (Maya !211 125972).

    A run qualifies as a path only when it has a slash, carries no base64
    marker (``+``/``=``), carries an in-segment word separator (``-``/``_``),
    and splits into at least two identifier-shaped segments after stripping a
    leading absolute/relative marker. Segments may start with a digit because
    real repository directories and files do (for example
    ``1_dotNet_coding_standards`` or ``16-SHARED-...md``); a base64 blob
    cannot satisfy the ``-``/``_`` + ``/`` + no-``+``/``=`` combination
    naturally, so digit-leading segments do not reopen Finding B. Everything
    else — including a slash-bearing base64 blob — still reaches the entropy
    check.
    """
    if b"/" not in token:
        return False
    if b"+" in token or b"=" in token:
        # base64 markers: a credential blob, not a path.
        return False
    if b"-" not in token and b"_" not in token:
        # a path/identifier carries a word separator inside a segment; a raw
        # credential run normally does not.
        return False
    stripped = token
    for prefix in _PATH_PREFIXES:
        if stripped.startswith(prefix):
            stripped = stripped[len(prefix):]
            break
    segments = [segment for segment in stripped.split(b"/") if segment]
    if len(segments) < 2:
        return False
    return all(_PATH_SEGMENT_RE.fullmatch(segment) for segment in segments)


def _environment_assignment_value(token: bytes) -> bytes | None:
    """Return the value half of an uppercase ``NAME=value`` line, else None.

    TOKEN_RE includes ``=`` in its character class, so a schema/example line
    such as a project-username row is matched as ONE long run even though the
    value half alone is far below the 32-character token threshold (#186
    false positive). When the left side of the first ``=`` is an uppercase
    environment-variable name, splitting restores the correct unit of
    analysis: the value half is then judged on its own length, entropy and
    path shape.

    This is precision, not an exemption: a real high-entropy value of token
    length on the right side is still flagged because it is evaluated exactly
    like a standalone token. ``=`` cannot occur inside base64 except as
    trailing padding, so no base64 blob is split here. A lowercase key is
    never split, and neither is a bare ALL-CAPS name: the env-key shape
    requires a SCREAMING_SNAKE key (at least one underscore). Loosening that
    to any uppercase name would reopen the #189 exemption for
    ``ALLCAPSKEY=value`` and discard the key side, hiding an all-caps
    high-entropy literal (maya 129743 on !242, coding-standards #199).
    """
    if b"=" not in token:
        return None
    name, _, value = token.partition(b"=")
    if not value or not _ENV_ASSIGNMENT_NAME_RE.fullmatch(name):
        return None
    return value


def _is_high_entropy_candidate(candidate: bytes) -> bool:
    """Judge ONE candidate run: token length, structural path shape, entropy.

    Extracted so the whole assignment run and its value half can be judged by
    exactly the same rule (#201). Structural path test (Maya !211 125972): the
    earlier blanket skip of any token containing a slash let a slash-bearing
    base64 secret evade the entropy pass entirely (~half of raw base64 contains
    a slash), and composed with the variable-reference RHS exemption into a full
    evasion (Finding B/C). A slash-bearing run is treated as a path/symbol
    reference only when it is structurally a path: at least two identifier-shaped
    segments, no base64 marker, and at least one in-segment word separator.
    Anything else — including random slash-bearing literals — still reaches the
    entropy check below. Below token length a run cannot be a token-like literal
    (TOKEN_RE's own threshold), so it is never a candidate.
    """
    if len(candidate) < 32:
        return False
    if _is_path_like_token(candidate) or _is_camelcase_symbol_list(candidate):
        return False
    if len(set(candidate)) < 12:
        return False
    counts = [candidate.count(char) / len(candidate) for char in set(candidate)]
    entropy = -sum(p * math.log2(p) for p in counts)
    return entropy >= 4.2


def has_high_entropy_token(data: bytes) -> bool:
    # Config/env KEYS are names, not values: drop a SCREAMING_SNAKE key that is
    # immediately followed by '=' before tokenising, so declarations such as
    # `ACTION_SEARCH_FOR_NATIVE_PLUGIN=false` no longer false-positive (#189).
    # Only the key is removed; the value stays in the scanned corpus.
    data = _ENV_KEY_RE.sub(b"", data)
    for token in TOKEN_RE.findall(data):
        assignment_value = _environment_assignment_value(token)
        if assignment_value is not None:
            # SCREAMING_SNAKE assignment: the name side is already stripped by
            # `_ENV_KEY_RE` above, so the value half is the correct unit of
            # analysis here (#186 precision split).
            if _is_high_entropy_candidate(assignment_value):
                return True
            continue
        # Whole-run judgement added by #199/!243: a bare ALL-CAPS name is never
        # split, so the combined run is judged.
        if _is_high_entropy_candidate(token):
            return True
        # Value-half judgement IN ADDITION TO — not instead of — the whole run
        # (#201, Maya 130075 on !243). A name dominated by ~15+ repetitions of a
        # single character dilutes whole-run Shannon entropy below the 4.2
        # threshold, masking a genuine 32-char high-entropy value that the
        # pre-!243 value-only scanner caught. Re-applying the judgement to the
        # post-'=' half closes that false negative; an assignment-shaped run is
        # exempted only when BOTH the whole run and its value half are below
        # threshold. '=' is not a base64 interior byte (only trailing padding),
        # so no base64 blob is split here.
        if b"=" in token:
            value_half = token.partition(b"=")[2]
            if _is_high_entropy_candidate(value_half):
                return True
    return False


def inspect(path: Path) -> list[str]:
    try:
        data = path.read_bytes()
    except OSError:
        # Never include OS error text: the message could embed file content.
        return [f"{path}: unreadable input (details suppressed)"]
    findings = [f"{path}: possible {label}" for label, pattern in PATTERNS if pattern.search(data)]
    if CANARY in data:
        findings.append(f"{path}: canary detected")
    for encoded in B64_TOKEN_RE.findall(data):
        try:
            decoded = base64.b64decode(encoded + b"=" * (-len(encoded) % 4), validate=False)
        except (ValueError, binascii.Error):
            continue
        if CANARY in decoded or any(pattern.search(decoded) for _, pattern in PATTERNS):
            findings.append(f"{path}: suspicious base64-decoded content")
            break
    if has_high_entropy_token(data):
        findings.append(f"{path}: high-entropy token-like string")
    return findings


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "paths", nargs="+", type=Path, help="explicit transcript, artifact, or directory"
    )
    args = parser.parse_args()
    files: set[Path] = set()
    for path in args.paths:
        if path.is_symlink():
            print("[ERROR] refusing symlink input", file=sys.stderr)
            return 2
        if path.is_file():
            files.add(path)
        elif path.is_dir():
            try:
                files.update(collect_files(path))
            except DirectoryUnavailable as unavailable:
                print(
                    f"[ERROR] cannot traverse directory {unavailable.path}: "
                    "unreadable or inaccessible (details suppressed); "
                    "fix permissions and rerun",
                    file=sys.stderr,
                )
                return 2
        else:
            print("[ERROR] input path is missing or not a regular file/directory", file=sys.stderr)
            return 2
    findings = [finding for path in sorted(files) for finding in inspect(path)]
    if findings:
        for finding in findings:
            # Findings carry file + category only; matched content is never printed.
            print(f"[SECRET-SCAN] {finding}", file=sys.stderr)
        print(
            f"[FAIL] possible secret emission found ({len(findings)} finding(s)); "
            "values are suppressed by design",
            file=sys.stderr,
        )
        return 1
    print(f"[PASS] scanned {len(files)} file(s); no secret-like values found")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
