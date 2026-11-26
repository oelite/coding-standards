#!/usr/bin/env python3
import json
import sys
from datetime import datetime, timezone


def merge_axis(mr):
    raw = mr.get("detailed_merge_status") or mr.get("merge_status") or "unknown"
    if mr.get("has_conflicts") or raw in {"conflict", "cannot_be_merged"}:
        return "blocked", raw
    if raw in {"mergeable", "approved", "can_be_merged", "not_approved", "blocked_approval"}:
        return "ready", raw
    if raw in {"draft_status", "discussion_not_resolved", "commit_signature_required", "external_status_checks", "author_not_allowed_to_merge", "not_fork"}:
        return "blocked", raw
    return "unknown", raw


def pipeline_axis(mr):
    pipeline = mr.get("head_pipeline") or mr.get("pipeline")
    if not isinstance(pipeline, dict):
        return "unknown", "none"
    status = pipeline.get("status") or "unknown"
    if status == "success":
        if not pipeline.get("id") or not pipeline.get("sha") or not mr.get("sha"):
            return "unknown", "incomplete"
        if pipeline["sha"] != mr["sha"]:
            return "unknown", "stale"
        return "success", status
    if status in {"failed", "canceled", "canceling"}:
        return "failed", status
    return "unknown", status


def parse_ts(value):
    if not isinstance(value, str) or not value.strip():
        return None
    try:
        ts = datetime.fromisoformat(value.strip().replace("Z", "+00:00"))
    except ValueError:
        return None
    return None if ts.tzinfo is None else ts


def approval_axis(approvals, mr=None):
    # #165: the approved boolean and approvals_required carry no evidence of a
    # recorded approval (GitLab reports approved=true when no rules apply).
    # Evidence is the approved_by list; unknown evidence reports unknown.
    if not isinstance(approvals, dict):
        return "unknown", "n/a", "n/a"
    approved_by = approvals.get("approved_by")
    if approved_by is None:
        approved_by = []
    if not isinstance(approved_by, list):
        return "unknown", "unknown", "n/a"
    required = approvals.get("approvals_required")
    required_text = "n/a" if required is None else str(required)
    count = len(approved_by)
    if count == 0:
        return "none (0 recorded)", "0", required_text
    pipeline_created = None
    if isinstance(mr, dict):
        pipeline = mr.get("head_pipeline")
        if isinstance(pipeline, dict):
            pipeline_created = parse_ts(pipeline.get("created_at"))
    if pipeline_created is None:
        return f"unknown ({count} recorded, exact-head unverifiable)", str(count), required_text
    for entry in approved_by:
        approved_at = entry.get("approved_at") if isinstance(entry, dict) else None
        ts = parse_ts(approved_at)
        if ts is not None and ts >= pipeline_created:
            return f"recorded ({count} recorded, exact-head)", str(count), required_text
    return f"pending ({count} recorded, not exact-head)", str(count), required_text


def age_minutes(mr):
    value = mr.get("created_at")
    if not value:
        return None
    try:
        created = datetime.fromisoformat(value.replace("Z", "+00:00"))
        return (datetime.now(timezone.utc) - created).total_seconds() / 60
    except (TypeError, ValueError):
        return None


def eligibility(mr):
    merge, merge_raw = merge_axis(mr)
    pipeline, pipeline_raw = pipeline_axis(mr)
    reasons = []
    if mr.get("state") != "opened":
        reasons.append(f"state not open ({mr.get('state') or 'unknown'})")
    if merge != "ready":
        reasons.append(f"merge readiness {merge_raw}")
    if pipeline != "success":
        reasons.append("pipeline failed" if pipeline == "failed" else "pipeline evidence unknown")
    if mr.get("draft") or mr.get("work_in_progress") or mr.get("title", "").startswith("WIP:"):
        reasons.append("draft/WIP")
    if "requires-manual-review" in (mr.get("labels") or []):
        reasons.append("manual review flag")
    age = age_minutes(mr)
    if age is not None and age < 10:
        reasons.append(f"age <10m ({age:.0f}m)")
    if age is None:
        reasons.append("creation age unknown")
    return not reasons, reasons, merge_raw, pipeline_raw


SELF_VERDICT_EVIDENCE_MISSING = "EVIDENCE_UNAVAILABLE"


def self_verdict_axis(evidence):
    """#196 Condition C (Emma 130446): pre-merge visibility of author
    self-verdicts. `evidence` is the classifier's SELF_VERDICT lines (one per
    author self-verdict note) or a sentinel when the notes read could not be
    performed. Missing evidence never renders as 'no self-verdict'."""
    if evidence is None:
        # Grace @abd35ee finding 3 (fail-open): None used to mean "no DEFICIT
        # and no notes endpoint line at all", so any caller that forgot the
        # evidence argument silently lost the disclosure. Absence of evidence is
        # now the same fail-closed 'unknown' path as a failed notes read.
        return SELF_VERDICT_EVIDENCE_MISSING
    lines = [line.strip() for line in evidence.splitlines() if line.strip()]
    if not lines:
        return []
    if lines[0] in {"EVIDENCE_UNAVAILABLE", "EVIDENCE_TRUNCATED"}:
        return lines[0]
    records = []
    for line in lines:
        parts = line.split()
        if len(parts) < 4 or parts[0] != "SELF_VERDICT":
            return "EVIDENCE_UNAVAILABLE"
        records.append((parts[1], parts[2], " ".join(parts[3:])))
    return records


def status_report(mr, approvals, self_verdict_evidence=SELF_VERDICT_EVIDENCE_MISSING):
    merge, merge_raw = merge_axis(mr)
    pipeline, pipeline_raw = pipeline_axis(mr)
    approval, approved_by, approvals_required = approval_axis(approvals, mr)
    deficits = self_verdict_axis(self_verdict_evidence)
    iid = mr.get("iid", "")
    state = mr.get("state", "unknown")
    print("=== MR Status ===")
    # The disclosure read is always reported: the caller either supplied
    # evidence or gets the fail-closed 'unavailable' deficit below.
    print("  Endpoint:        GET /merge_requests/:iid + GET /merge_requests/:iid/approvals"
          " + GET /merge_requests/:iid/notes (self-verdict disclosure)")
    print(f"  IID:             !{iid}")
    print(f"  Title:           {mr.get('title', '')}")
    print(f"  State:           {state}")
    print(f"  Merge Readiness: {merge} (detailed_merge_status/merge_status={merge_raw})")
    print(f"  CI Pipeline:     {pipeline} (head_pipeline.status={pipeline_raw})")
    print(f"  Approvals:       {approval} (approved_by={approved_by}, approvals_required={approvals_required})")
    print(f"  Source Branch:   {mr.get('source_branch', '')}")
    print(f"  Target Branch:   {mr.get('target_branch', '')}")
    print(f"  URL:             {mr.get('web_url', '')}")
    if isinstance(deficits, list):
        for note_id, reviewer, token in deficits:
            print(f"  DEFICIT: self-verdict by author {reviewer} ({token}, note {note_id})")
    elif deficits == "EVIDENCE_UNAVAILABLE":
        print("  DEFICIT: self-verdict evidence unavailable — cannot prove absence (fail closed)")
    elif deficits == "EVIDENCE_TRUNCATED":
        print("  DEFICIT: self-verdict evidence truncated at the 1000-note cap — cannot prove absence (fail closed)")
    print()
    if state == "merged":
        print(f"[OK] MR !{iid} is MERGED")
    elif state == "opened":
        print(f"[INFO] MR !{iid} is OPENED; merge readiness={merge}, pipeline={pipeline}, approvals={approval}")
    elif state == "closed":
        print(f"[WARN] MR !{iid} is CLOSED (not merged) — may need a new MR")
    else:
        print(f"[WARN] MR !{iid} state: {state}")


def load_mrs(path):
    with open(path) as handle:
        content = handle.read().strip()
    if not content:
        return []
    if content.startswith("["):
        return json.loads(content)
    return [json.loads(line) for line in content.splitlines() if line.strip()]


def eligible_report(mrs):
    if not mrs:
        print("No open merge requests found.")
        return
    print("Endpoint: GET /merge_requests?state=opened -> per-MR GET /merge_requests/:iid (fields: detailed_merge_status, has_conflicts, draft, head_pipeline.status, labels, created_at)")
    print("Eligibility requires pipeline success on the head SHA; missing evidence fails closed.")
    print("IID    | State   | Merge              | Pipeline | ELIGIBLE | REASONS")
    print("-" * 100)
    for mr in mrs:
        ok, reasons, merge, pipeline = eligibility(mr)
        marker = "OK ELIGIBLE" if ok else "XX INELIGIBLE"
        print(f"{str(mr.get('iid', '')):<6} | {mr.get('state', ''):<7} | {merge:<18} | {pipeline:<8} | {marker:<11} | {', '.join(reasons) if reasons else '-'}")
    print(f"\nTotal: {len(mrs)} open MR(s)")


def main():
    command = sys.argv[1]
    if command == "status":
        with open(sys.argv[2]) as handle:
            mr = json.load(handle)
        approvals = None
        if len(sys.argv) > 3:
            with open(sys.argv[3]) as handle:
                approvals = json.load(handle)
        self_verdict_evidence = SELF_VERDICT_EVIDENCE_MISSING
        if len(sys.argv) > 4:
            with open(sys.argv[4]) as handle:
                self_verdict_evidence = handle.read()
        status_report(mr, approvals, self_verdict_evidence)
    elif command == "eligible":
        eligible_report(load_mrs(sys.argv[2]))
    elif command == "ids":
        for mr in load_mrs(sys.argv[2]):
            if eligibility(mr)[0]:
                print(mr.get("iid"))
    else:
        raise SystemExit(f"unknown command: {command}")


if __name__ == "__main__":
    main()
