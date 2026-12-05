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


def _approval_name(entry):
    user = entry.get("user") if isinstance(entry, dict) else None
    username = user.get("username") if isinstance(user, dict) else None
    return username if isinstance(username, str) and username else "unknown"


def approval_evidence(approvals, mr=None):
    """Return (state, recorded, exact_head, required, exclusions) for #271.

    `state` distinguishes the RAW recorded count from the EXACT-HEAD count so a
    reader never mistakes the two (the old "N recorded, exact-head" wording did).
    `exclusions` names each approval that does not count, with the reason
    (author self-approval, no timestamp, or recorded before the head pipeline),
    so the summary cannot silently drop an approval from the total.

    #165: the `approved` boolean and `approvals_required` carry no evidence of a
    recorded approval (GitLab reports approved=true when no rules apply).
    Evidence is the approved_by list, exact-head-verified.
    """
    if not isinstance(approvals, dict):
        return "unknown", "n/a", "n/a", "n/a", []
    approved_by = approvals.get("approved_by")
    if approved_by is None:
        approved_by = []
    required = approvals.get("approvals_required")
    required_text = "n/a" if required is None else str(required)
    if not isinstance(approved_by, list):
        return "unknown", "unknown", "unknown", required_text, []
    count = len(approved_by)
    if count == 0:
        return "none (0 recorded)", "0", "0", required_text, []
    author = None
    pipeline_created = None
    if isinstance(mr, dict):
        author_block = mr.get("author")
        if isinstance(author_block, dict) and isinstance(author_block.get("username"), str):
            author = author_block["username"]
        pipeline = mr.get("head_pipeline")
        if isinstance(pipeline, dict):
            pipeline_created = parse_ts(pipeline.get("created_at"))
    if pipeline_created is None:
        exclusions = [(_approval_name(entry), "head pipeline created_at unavailable")
                      for entry in approved_by]
        return (f"unknown ({count} recorded, exact-head unverifiable)",
                str(count), "unknown", required_text, exclusions)
    fresh = 0
    exclusions = []
    for entry in approved_by:
        name = _approval_name(entry)
        if author is not None and name == author:
            exclusions.append((name, "author (cannot self-approve)"))
            continue
        ts = parse_ts(entry.get("approved_at") if isinstance(entry, dict) else None)
        if ts is None:
            exclusions.append((name, "no approved_at recorded"))
            continue
        if ts < pipeline_created:
            exclusions.append(
                (name, f"recorded before head pipeline {pipeline_created.isoformat()}"))
            continue
        fresh += 1
    if fresh == 0:
        state = f"pending ({count} recorded, 0 exact-head)"
    elif fresh < count:
        # #271: raw and exact-head counts are different numbers and must never
        # be conflated (the DEFICIT line reports the exact-head count).
        state = f"{count} recorded, {fresh} exact-head"
    else:
        state = f"recorded ({count} recorded, {fresh} exact-head)"
    return state, str(count), str(fresh), required_text, exclusions


def approval_axis(approvals, mr=None):
    """Back-compat 3-tuple view of approval_evidence (#165 callers/tests)."""
    state, recorded, _exact_head, required, _exclusions = approval_evidence(approvals, mr)
    return state, recorded, required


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


def self_verdict_axis(evidence):
    """#196 Condition C (Emma 130446): pre-merge visibility of author
    self-verdicts. `evidence` is the classifier's SELF_VERDICT lines (one per
    author self-verdict note) or a sentinel when the notes read could not be
    performed. Missing evidence never renders as 'no self-verdict'."""
    if evidence is None:
        return None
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


def status_report(mr, approvals, self_verdict_evidence=None):
    merge, merge_raw = merge_axis(mr)
    pipeline, pipeline_raw = pipeline_axis(mr)
    approval, approved_by, _exact_head, approvals_required, approval_exclusions = approval_evidence(approvals, mr)
    deficits = self_verdict_axis(self_verdict_evidence)
    iid = mr.get("iid", "")
    state = mr.get("state", "unknown")
    print("=== MR Status ===")
    print("  Endpoint:        GET /merge_requests/:iid + GET /merge_requests/:iid/approvals"
          + (" + GET /merge_requests/:iid/notes (self-verdict disclosure)" if self_verdict_evidence is not None else ""))
    print(f"  IID:             !{iid}")
    print(f"  Title:           {mr.get('title', '')}")
    print(f"  State:           {state}")
    print(f"  Merge Readiness: {merge} (detailed_merge_status/merge_status={merge_raw})")
    print(f"  CI Pipeline:     {pipeline} (head_pipeline.status={pipeline_raw})")
    print(f"  Approvals:       {approval} (approved_by={approved_by}, approvals_required={approvals_required})")
    if approval_exclusions:
        named = "; ".join(f"{name} ({reason})" for name, reason in approval_exclusions)
        print(f"  Excluded:        {len(approval_exclusions)} approval(s) not counted: {named}")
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
        self_verdict_evidence = None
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
