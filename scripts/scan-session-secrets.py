#!/usr/bin/env python3
"""Scan explicitly supplied session transcripts and MR artifact files.

Reports only file names and finding categories, never matched credential values.
"""

from __future__ import annotations

import argparse
import base64
import binascii
import math
import re
import sys
from pathlib import Path

CANARY = b"FAKE_VALUE_DO_NOT_USE"
PATTERNS = (
    ("GitLab token", re.compile(rb"glpat-[A-Za-z0-9_-]{20,}")),
    ("AWS access key", re.compile(rb"AKIA[0-9A-Z]{16}")),
    ("private key", re.compile(rb"-----BEGIN (?:RSA |EC |OPENSSH )?PRIVATE KEY-----")),
    ("credential assignment", re.compile(rb"(?i)(?:password|client_secret|access_token)\s*[:=]\s*[\"']?[^\s\"']{12,}")),
)
TOKEN_RE = re.compile(rb"(?<![A-Za-z0-9+/=_-])[A-Za-z0-9+/=_-]{32,}(?![A-Za-z0-9+/=_-])")


def has_high_entropy_token(data: bytes) -> bool:
    for token in TOKEN_RE.findall(data):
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
    for encoded in TOKEN_RE.findall(data):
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
            files.update(p for p in path.rglob("*") if p.is_file() and not p.is_symlink())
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
