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
PATTERNS = (
    ("GitLab token", re.compile(rb"glpat-[A-Za-z0-9_-]{20,}")),
    ("AWS access key", re.compile(rb"AKIA[0-9A-Z]{16}")),
    ("private key", re.compile(rb"-----BEGIN (?:RSA |EC |OPENSSH )?PRIVATE KEY-----")),
    # Precision (#173 scan wiring): a right-hand side that is EXACTLY one
    # shell variable reference — "$VAR", "${VAR}", optionally quoted — is a
    # reference, never a literal value, so it cannot be a leaked credential.
    # Any other shape (literal, mixed reference+suffix, command substitution)
    # still matches.
    ("credential assignment", re.compile(rb"(?i)(?:password|client_secret|access_token)\s*[:=]\s*[\"']?(?!\$\{?[A-Za-z_][A-Za-z0-9_]*\}?[\"']?(?:\s|$))[^\s\"']{12,}")),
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
# Leading path markers that are not identifier segments themselves.
_PATH_PREFIXES = (b"../", b"./", b"~/", b"/")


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


def has_high_entropy_token(data: bytes) -> bool:
    # Config/env KEYS are names, not values: drop a SCREAMING_SNAKE key that is
    # immediately followed by '=' before tokenising, so declarations such as
    # `ACTION_SEARCH_FOR_NATIVE_PLUGIN=false` no longer false-positive (#189).
    # Only the key is removed; the value stays in the scanned corpus.
    data = _ENV_KEY_RE.sub(b"", data)
    for token in TOKEN_RE.findall(data):
        # Structural path test (Maya !211 125972). The earlier blanket skip of
        # any token containing a slash let a slash-bearing base64 secret evade
        # the entropy pass entirely (~half of raw base64 contains a slash), and
        # composed with the variable-reference RHS exemption into a full
        # evasion (Finding B/C). A slash-bearing run is treated as a
        # path/symbol reference only when it is structurally a path: at least
        # two identifier-shaped segments, no base64 marker, and at least one
        # in-segment word separator. Anything else — including random
        # slash-bearing literals — still reaches the entropy check below.
        if _is_path_like_token(token):
            continue
        if len(set(token)) < 12:
            continue
        counts = [token.count(char) / len(token) for char in set(token)]
        entropy = -sum(p * math.log2(p) for p in counts)
        if entropy >= 4.2:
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
