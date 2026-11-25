#!/usr/bin/env python3
"""Fail-closed validation for dedicated detached MR pipeline creation (#107)."""
import json
import re
import sys

# GitLab pipeline statuses accepted as evidence. Case-sensitive by design: the
# API returns lowercase values, so "Success"/"SUCCESS" are rejected (#132 B3).
PIPELINE_STATUSES = frozenset({
    "created", "waiting_for_resource", "preparing", "pending", "running",
    "success", "failed", "canceled", "skipped",
})

# Only URLs on this base are safe to print as pipeline evidence (#132 B3).
TRUSTED_BASE_URL = "https://code.phanes.ltd/"
_UNSAFE_URL_CHARS = re.compile(r"[\x00-\x20\x7f]")


def require(condition, message):
    if not condition:
        raise ValueError(message)


def _is_pos_int(value):
    """True only for a genuine int (bool is an int subclass) greater than zero."""
    return isinstance(value, int) and not isinstance(value, bool) and value > 0


def _trusted_web_url(value):
    """Return the URL only when it is a trusted-host GitLab URL safe to print.

    Anything else (non-string, other host, embedded whitespace/control bytes that
    could spoof log lines) is redacted instead of echoed (#132 B3).
    """
    if isinstance(value, str) and value.startswith(TRUSTED_BASE_URL) \
            and not _UNSAFE_URL_CHARS.search(value):
        return value
    return "[redacted]"


def validate_heads(mr, project, iid, refs):
    project_id = project.get("id")
    require(_is_pos_int(project_id), "Missing/invalid project ID")
    require(mr.get("iid") == int(iid), "MR IID mismatch")
    require(mr.get("state") == "opened", "MR must be open")
    require(mr.get("source_project_id") == project_id
            and mr.get("target_project_id") == project_id
            and mr.get("project_id") == project_id,
            "Cross-project/fork MR unsupported; no pipeline created")
    sha = mr.get("sha")
    require(isinstance(sha, str) and re.fullmatch(r"[0-9a-f]{40}", sha), "Missing/invalid API SHA")
    branch = mr.get("source_branch")
    require(isinstance(branch, str) and branch, "Missing source branch")
    required = ["refs/heads/" + branch, "refs/merge-requests/" + str(iid) + "/head"]
    for ref in required:
        values = [line.split()[0] for line in refs.splitlines()
                  if len(line.split()) == 2 and line.split()[1] == ref]
        require(values == [sha], "Remote ref disagreement: " + ref + " vs API " + sha)
    require(isinstance(mr.get("diff_refs"), dict)
            and mr["diff_refs"].get("head_sha") == sha, "Diff head disagrees with API SHA")
    return sha


def validate_pipeline(pipeline, sha, iid):
    # Merged-results commits differ from source SHA and need a separate evidence policy.
    require(_is_pos_int(pipeline.get("id")), "Missing/invalid pipeline ID")
    require(pipeline.get("sha") == sha,
            "Created pipeline SHA differs; do not rely on this evidence")
    require(pipeline.get("source") == "merge_request_event", "Unexpected/missing pipeline source")
    require(pipeline.get("ref") == "refs/merge-requests/" + str(iid) + "/head",
            "Only detached MR pipeline refs supported")
    status = pipeline.get("status")
    require(isinstance(status, str) and status in PIPELINE_STATUSES,
            "Unknown or missing pipeline status")
    # Print only after validation so untrusted values never reach stdout unredacted.
    for key in ("id", "status", "ref", "sha", "source", "web_url"):
        value = pipeline.get(key, "unknown")
        if key == "web_url":
            value = _trusted_web_url(value)
        print("  {}: {}".format(key, value))


def main():
    try:
        if sys.argv[1] == "--pipeline":
            validate_pipeline(json.load(sys.stdin), sys.argv[2], sys.argv[3])
        else:
            print(validate_heads(json.loads(sys.argv[1]), json.loads(sys.argv[2]),
                                 sys.argv[3], sys.stdin.read()))
    except (ValueError, TypeError, KeyError, IndexError) as error:
        print("[ERROR] " + str(error), file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
