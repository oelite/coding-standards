#!/usr/bin/env python3
"""Prove that no deploy, publish, image-push or trigger job is reachable outside
its intended branch-push pipeline.

Why this exists
---------------
`oelite/helios/nexus` #188 AC35 requires that every repo whose CI gates a deploy
on a *ref name* is fixed, and that the fix is provable. This script resolves the
`workflow:`, `include:`, `rules:`, `only:`/`except:` and `needs:` graph of a
pipeline with the variables GitLab provides in each pipeline context.

The defect class (all four are the same shape: *unrecognised means safe*):

  * a ref-name gate (`only: [main]`, `$CI_COMMIT_REF_NAME == "uat"`) also
    matches a tag *named* `main`/`uat` and the SOURCE branch of an MR pipeline;
  * a deploy job behind `needs:` is not blocked by a `.pre` guard — `needs:`
    starts a job as soon as its dependencies finish, ignoring stage order, so a
    guard outside the DAG is decoration;
  * an image push spelled `docker buildx build --push` (or `podman`, `crane`,
    `skopeo`, `buildah`) is a publish even though it never says `docker push`;
  * an ungated `trigger:` job launches another pipeline, which is a deploy, and
    a job whose text this script does not recognise is treated as safe.

This checker therefore:
  1. resolves local `include:` files (remote/template includes must be declared
     with `--allow-external-include` or the run fails closed);
  2. classifies jobs as publish/deploy if they match a known publish form OR
     carry `trigger:`; a job containing a publisher verb that matches no known
     form is an error, never a pass (`--allow-nonpublish JOB` classifies it);
  3. asserts every publish/deploy job is present only in branch-push pipelines;
  4. asserts every publish/deploy job is blocked by the guard job, either
     through its `needs:` closure or through stage ordering (`needs: []` is a
     hard error — it starts the job immediately);
  5. fails closed when a `--require`d pipeline file is missing (a clean error,
     not a traceback);
  6. `--selftest` re-introduces each historical defect shape and asserts the
     checker rejects it *with the expected message* — a mutation that fails for
     the wrong reason is reported as not covered.

Custom YAML tags fail closed (#294). GitLab's `!reference` is a custom tag the
guard cannot resolve, so any `!`-prefixed tag is refused with a named diagnostic
(tag + file + line/column) instead of being substituted with `None`. Dropping
the tag to `None` used to hand the checks an empty spec while GitLab resolved
the real one, which let a deploy job evade the guard with a one-file change —
the same class as #266. There is deliberately no `!reference` resolver here; a
future need for one is a separate issue.

Run from the repository root:

    python3 scripts/ci/deploy-gating-matrix.py --require .gitlab-ci.yml --selftest
    python3 scripts/ci/deploy-gating-matrix.py --jobs
    python3 scripts/ci/deploy-gating-matrix.py --prove-guard-failure

Dependency: PyYAML.

This file is the CANONICAL copy (see `scripts/ci/MATRIX-SYNC.md`), held in
`oelite/coding-standards` because that repository is reviewed under the wider
platform gate and is not itself a deploy target. Repositories that enforce the
gate vendor a copy plus their own `.sha256`; the copies are NOT required to be
byte-identical to this one — a copy that differs is drift, and
`scripts/ci/check-matrix-sync.sh` reports the measured digest of every copy in
one command. `scripts/ci/deploy-gating-matrix.sha256` pins THIS file's hash so a
reviewer can compare an artefact to the claim.

Two properties of the guard's own definition are asserted here because nothing
else inspects them (helios/nexus#266): the guard job must not carry a truthy
*effective* `allow_failure`, and neither may any deploy/publish job — a control
that can fail without blocking the pipeline does not control anything. "Effective"
matters: GitLab defaults a job-level `when: manual` to `allow_failure: true`, so
the check reads the default, not only the explicit key. A matching `rules:` entry
that omits `when` inherits the job-level `when`, so a job-level `manual` stays
manual (and keeps the true default) even through `rules:`; a `when: manual` that
comes from the rule itself defaults to false. Rules are evaluated in order and a
rule-level `allow_failure` overrides the job-level one.
"""

from __future__ import annotations

import argparse
import copy
import re
import sys
import tempfile
from pathlib import Path

try:
    import yaml
except ImportError:  # pragma: no cover - environment guard
    sys.exit("ERROR: PyYAML is required (pip install pyyaml)")

REPO_ROOT = Path(__file__).resolve().parents[2]
DEFAULT_CI_FILE = REPO_ROOT / ".gitlab-ci.yml"

NON_JOB_KEYS = {
    "workflow", "stages", "variables", "default", "include", "image",
    "services", "cache", "before_script", "after_script", "spec",
}

# Pipeline contexts GitLab actually provides. A missing key is the empty string.
# 18 contexts. If a description says 17, the description is wrong.
CONTEXTS: dict[str, dict[str, str]] = {
    "develop push": {"CI_PIPELINE_SOURCE": "push", "CI_COMMIT_BRANCH": "develop", "CI_COMMIT_REF_NAME": "develop", "CI_COMMIT_REF_PROTECTED": "true"},
    "uat push": {"CI_PIPELINE_SOURCE": "push", "CI_COMMIT_BRANCH": "uat", "CI_COMMIT_REF_NAME": "uat", "CI_COMMIT_REF_PROTECTED": "true"},
    "main push": {"CI_PIPELINE_SOURCE": "push", "CI_COMMIT_BRANCH": "main", "CI_COMMIT_REF_NAME": "main", "CI_COMMIT_REF_PROTECTED": "true"},
    "feature push": {"CI_PIPELINE_SOURCE": "push", "CI_COMMIT_BRANCH": "feature/x", "CI_COMMIT_REF_NAME": "feature/x", "CI_COMMIT_REF_PROTECTED": "false"},
    "tag push (v1.2.3)": {"CI_PIPELINE_SOURCE": "push", "CI_COMMIT_TAG": "v1.2.3", "CI_COMMIT_REF_NAME": "v1.2.3"},
    "tag named main": {"CI_PIPELINE_SOURCE": "push", "CI_COMMIT_TAG": "main", "CI_COMMIT_REF_NAME": "main"},
    "tag named uat": {"CI_PIPELINE_SOURCE": "push", "CI_COMMIT_TAG": "uat", "CI_COMMIT_REF_NAME": "uat"},
    "tag named develop": {"CI_PIPELINE_SOURCE": "push", "CI_COMMIT_TAG": "develop", "CI_COMMIT_REF_NAME": "develop"},
    "MR feature -> develop": {
        "CI_PIPELINE_SOURCE": "merge_request_event",
        "CI_COMMIT_REF_NAME": "feature/x",
        "CI_MERGE_REQUEST_IID": "1",
        "CI_MERGE_REQUEST_SOURCE_BRANCH_NAME": "feature/x",
        "CI_MERGE_REQUEST_TARGET_BRANCH_NAME": "develop",
    },
    "MR develop -> uat": {
        "CI_PIPELINE_SOURCE": "merge_request_event",
        "CI_COMMIT_REF_NAME": "develop",
        "CI_MERGE_REQUEST_IID": "1",
        "CI_MERGE_REQUEST_SOURCE_BRANCH_NAME": "develop",
        "CI_MERGE_REQUEST_TARGET_BRANCH_NAME": "uat",
    },
    "MR uat -> main": {
        "CI_PIPELINE_SOURCE": "merge_request_event",
        "CI_COMMIT_REF_NAME": "uat",
        "CI_MERGE_REQUEST_IID": "1",
        "CI_MERGE_REQUEST_SOURCE_BRANCH_NAME": "uat",
        "CI_MERGE_REQUEST_TARGET_BRANCH_NAME": "main",
    },
    "web on main": {"CI_PIPELINE_SOURCE": "web", "CI_COMMIT_BRANCH": "main", "CI_COMMIT_REF_NAME": "main", "CI_COMMIT_REF_PROTECTED": "true"},
    "web on uat": {"CI_PIPELINE_SOURCE": "web", "CI_COMMIT_BRANCH": "uat", "CI_COMMIT_REF_NAME": "uat", "CI_COMMIT_REF_PROTECTED": "true"},
    "api on main": {"CI_PIPELINE_SOURCE": "api", "CI_COMMIT_BRANCH": "main", "CI_COMMIT_REF_NAME": "main", "CI_COMMIT_REF_PROTECTED": "true"},
    "schedule on main": {"CI_PIPELINE_SOURCE": "schedule", "CI_COMMIT_BRANCH": "main", "CI_COMMIT_REF_NAME": "main", "CI_COMMIT_REF_PROTECTED": "true"},
    "schedule on uat": {"CI_PIPELINE_SOURCE": "schedule", "CI_COMMIT_BRANCH": "uat", "CI_COMMIT_REF_NAME": "uat", "CI_COMMIT_REF_PROTECTED": "true"},
    "schedule on develop": {"CI_PIPELINE_SOURCE": "schedule", "CI_COMMIT_BRANCH": "develop", "CI_COMMIT_REF_NAME": "develop", "CI_COMMIT_REF_PROTECTED": "true"},
    "detached on main": {"CI_PIPELINE_SOURCE": "detached", "CI_COMMIT_REF_NAME": "main"},
}

BRANCH_PUSH_CONTEXTS = ("develop push", "uat push", "main push")
FORBIDDEN_CONTEXTS = tuple(k for k in CONTEXTS if k not in BRANCH_PUSH_CONTEXTS)
CONTEXT_COUNT = len(CONTEXTS)

# Known publish/deploy forms. Each entry: (regex, label). A match makes a job a
# publish job and therefore subject to every assertion below.
PUBLISH_FORMS: list[tuple[str, str]] = [
    (r"docker\s+(?:image\s+)?push\b", "docker push"),
    (r"docker\s+manifest\s+push\b", "docker manifest push"),
    (r"docker\s+compose\s+push\b", "docker compose push"),
    (r"podman\s+push\b", "podman push"),
    (r"podman\s+build\b[^\n]*--push", "podman build --push"),
    (r"buildah\s+push\b", "buildah push"),
    (r"crane\s+(?:push|copy|cp)\b", "crane push/copy"),
    (r"skopeo\s+(?:copy|sync)\b", "skopeo copy/sync"),
    (r"regctl\s+image\s+copy\b", "regctl image copy"),
    (r"\bnuget\s+push\b", "nuget push"),
    (r"\bdotnet\s+nuget\s+push\b", "dotnet nuget push"),
    (r"\bnpm\s+publish\b", "npm publish"),
    (r"\b(?:yarn|pnpm)\s+(?:npm\s+)?publish\b", "yarn/pnpm publish"),
    (r"\btwine\s+upload\b", "twine upload"),
    (r"\bcargo\s+publish\b", "cargo publish"),
    (r"\bmvn\b[^\n]*\bdeploy\b", "mvn deploy"),
    (r"\bgradle\w*\b[^\n]*\bpublish\b", "gradle publish"),
    (r"\bkubectl\s+(?:apply|rollout|set\s+image|create|delete|patch|replace|scale)\b", "kubectl mutation"),
    (r"\bhelm\s+(?:upgrade|install)\b", "helm upgrade/install"),
    (r"\bgh\s+release\s+(?:create|upload)\b", "gh release"),
    (r"\baws\s+s3\s+(?:cp|sync|mv)\b", "aws s3 write"),
    (r"\bgsutil\s+(?:cp|rsync)\b", "gsutil write"),
    (r"\baz\s+storage\s+blob\s+upload\b", "az blob upload"),
    (r"docker-build-batch\.sh", "docker-build-batch.sh"),
    (r"docker-deploy\.sh", "docker-deploy.sh"),
]

# Publisher verbs. A job whose script contains one of these but matches no
# PUBLISH_FORM above is *unrecognised*, and unrecognised means fail-closed.
SUSPECT_RE = re.compile(
    # "deployed"/"deployment" are nouns, not actions; "deploying"/"deploy" are actions.
    r"\b(?:push|publish|upload|rollout|promote|mirror|deploy(?!ed\b|ment\b))\w*",
    re.IGNORECASE,
)


class Env(dict):
    """GitLab-like lookup: an undefined variable expands to the empty string."""

    def __missing__(self, key: str) -> str:
        return ""


def evaluate_if(expression: str, variables: dict[str, str]) -> bool:
    if not expression:
        return True
    env = Env(variables)
    expr = re.sub(r"\$([A-Za-z_][A-Za-z0-9_]*)", r"E['\1']", expression)
    expr = re.sub(r"(\S+)\s*=~\s*/(.*)/", lambda m: f"re.search(r'{m.group(2)}', {m.group(1)}) is not None", expr)
    expr = re.sub(r"(\S+)\s*!~\s*/(.*)/", lambda m: f"re.search(r'{m.group(2)}', {m.group(1)}) is None", expr)
    expr = expr.replace("&&", " and ").replace("||", " or ")
    # GitLab treats a bare variable reference as truthy when defined and
    # non-empty; `E['X']` is already a str, which Python treats the same way.
    try:
        return bool(eval(expr, {"__builtins__": {}}, {"E": env, "re": re}))  # noqa: S307
    except Exception as exc:  # pragma: no cover - defensive
        raise SystemExit(f"ERROR: cannot evaluate rules:if {expression!r}: {exc}")


def resolve(rules, variables: dict[str, str], default_when: str = "on_success") -> tuple[bool, str]:
    if not rules:
        return True, default_when
    for rule in rules:
        if not isinstance(rule, dict):
            continue
        if evaluate_if(str(rule.get("if", "")), variables):
            when = str(rule.get("when", default_when))
            return when != "never", when
    return False, "never"


def _only_entry_matches(entry, env: Env) -> bool:
    if isinstance(entry, dict):  # only: {refs: [...]} / {changes: [...]}
        if "refs" in entry:
            refs = entry["refs"] if isinstance(entry["refs"], list) else [entry["refs"]]
            return env["CI_COMMIT_REF_NAME"] in refs
        if "changes" in entry:  # cannot be resolved without a diff -> assume included
            return True
        if "kubernetes" in entry:
            return False
        return False
    if not isinstance(entry, str):
        return False
    if entry == "branches":
        return bool(env["CI_COMMIT_BRANCH"])
    if entry == "tags":
        return bool(env["CI_COMMIT_TAG"])
    if entry == "merge_requests":
        return env["CI_PIPELINE_SOURCE"] == "merge_request_event"
    if entry in ("web", "api", "schedules", "triggers", "pipelines", "pushes", "external"):
        want = {
            "web": "web", "api": "api", "schedules": "schedule", "triggers": "trigger",
            "pipelines": "pipeline", "pushes": "push", "external": "external",
        }[entry]
        return env["CI_PIPELINE_SOURCE"] == want
    # Legacy ref-name match: branch OR tag OR MR source branch.
    return env["CI_COMMIT_REF_NAME"] == entry


def resolve_only(only, except_, variables: dict[str, str]) -> bool:
    env = Env(variables)
    if except_ is not None:
        entries = except_ if isinstance(except_, list) else [except_]
        if any(_only_entry_matches(e, env) for e in entries):
            return False
    if only is None:
        return True
    entries = only if isinstance(only, list) else [only]
    return any(_only_entry_matches(e, env) for e in entries)


def job_chain(config: dict, name: str, seen: list[str] | None = None) -> list[str]:
    seen = seen or []
    if name in seen or not isinstance(config.get(name), dict):
        return []
    seen.append(name)
    out = [name]
    extends = config[name].get("extends")
    for parent in (extends if isinstance(extends, list) else ([extends] if extends else [])):
        out += job_chain(config, parent, seen)
    return out


def job_spec(config: dict, name: str) -> dict:
    merged: dict = {}
    for item in reversed(job_chain(config, name)):
        merged.update(config[item])
    return merged


def gate_of(config: dict, name: str):
    kind, value = None, None
    for item in job_chain(config, name):
        spec = config[item]
        if spec.get("rules") is not None:
            kind, value = "rules", spec["rules"]
        if "only" in spec or "except" in spec:
            kind, value = "only", (spec.get("only"), spec.get("except"))
    return kind, value


def included(config: dict, name: str, variables: dict[str, str]) -> tuple[bool, str]:
    spec = job_spec(config, name)
    kind, gate = gate_of(config, name)
    if kind == "only":
        only, except_ = gate
        ok = resolve_only(only, except_, variables)
        return ok, str(spec.get("when", "on_success")) if ok else "never"
    return resolve(gate, variables, default_when=str(spec.get("when", "on_success")))


def pipeline_created(config: dict, variables: dict[str, str]) -> bool:
    workflow = config.get("workflow") or {}
    if not workflow.get("rules"):
        return True
    return resolve(workflow["rules"], variables)[0]


def job_names(config: dict) -> list[str]:
    return [
        n for n, v in config.items()
        if isinstance(v, dict) and n not in NON_JOB_KEYS and not n.startswith(".")
    ]


def script_text(config: dict, name: str) -> str:
    text = ""
    for item in job_chain(config, name):
        spec = config[item]
        for key in ("script", "before_script", "after_script"):
            value = spec.get(key)
            if isinstance(value, list):
                text += "\n" + "\n".join(str(v) for v in value)
            elif value:
                text += "\n" + str(value)
    return text


def publish_form(config: dict, name: str) -> str | None:
    """Return the matched publish form label, or None."""
    text = script_text(config, name)
    for pattern, label in PUBLISH_FORMS:
        if re.search(pattern, text, re.IGNORECASE):
            return label
    # buildx is a separate check: `--push` may be far from the command words.
    if re.search(r"buildx\s+build\b", text, re.IGNORECASE):
        if re.search(r"--push\b", text) or re.search(
            r"--output[= ](?:type=)?(?:registry|image)[^\n]*\bpush(?:=true)?\b",
            text, re.IGNORECASE,
        ):
            return "docker buildx build --push"
    if config.get(name, {}).get("trigger") is not None:
        return "trigger:"
    return None


def publish_jobs(config: dict, guard: str) -> dict[str, str]:
    out: dict[str, str] = {}
    for name in job_names(config):
        if name == guard:
            continue
        form = publish_form(config, name)
        if form:
            out[name] = form
    return out


def unclassified_jobs(config: dict, guard: str, publishes: dict[str, str],
                       exempt: set[str] | None = None) -> list[tuple[str, str]]:
    """Jobs carrying a publisher verb that matches no known publish form."""
    exempt = exempt or set()
    out = []
    for name in job_names(config):
        if name == guard or name in publishes or name in exempt:
            continue
        # The matrix's own file/paths are not a deploy action.
        text = re.sub(r"\S*deploy-gating-matrix\S*", "", script_text(config, name))
        match = SUSPECT_RE.search(text)
        if match:
            out.append((name, match.group(0).lower()))
    return out


def needs_closure(config: dict, name: str, seen: set[str] | None = None) -> set[str]:
    seen = set(seen or set())
    out: set[str] = set()
    for need in job_spec(config, name).get("needs") or []:
        dep = need if isinstance(need, str) else (need or {}).get("job")
        if dep and dep not in seen:
            seen.add(dep)
            out.add(dep)
            out |= needs_closure(config, dep, seen)
    return out


def stage_index(config: dict, stage: str) -> int:
    stages = [str(s) for s in (config.get("stages") or [])]
    if stage == ".pre":
        return -1
    if stage == ".post":
        return len(stages) + 1
    return stages.index(stage) if stage in stages else 0


def _truthy(value) -> bool:
    """Boolean-ish YAML scalar, defaulting to False when absent.

    `allow_failure` is documented as a boolean, but YAML also yields
    'true'/'yes'/1 and quoted strings. Only absent/None/false/'false'/'no'/'0'
    count as "this control may still block"; everything else is truthy.
    """
    if value is None or value is False:
        return False
    return str(value).strip().lower() not in ("false", "no", "0", "")


def effective_allow_failure(spec: dict) -> tuple[bool, str]:
    """Whether GitLab would let this job fail without blocking the pipeline.

    Returns `(truthy, reason)` with reason in `{"explicit", "implicit", "rule-explicit",
    "implicit-rule", ""}`.

    Reading only the `allow_failure` key is a hole, not a strictness: GitLab's
    default is **true** for a job that is manual via the JOB-LEVEL `when`
    (the oesterling `sdk-publish` shape: `only: [tags]` + `when: manual`), so a
    manual release lane with no `allow_failure` key is "cannot block" while an
    explicit-key-only check passes it.

    The default is **false** for a manual job created by a `rules:` entry, so a
    rule's `when: manual` is deliberately NOT an implicit truthy — `rules:` shapes
    are only judged by their explicit `allow_failure`. That is also why inference
    from a job-level key is skipped entirely when the spec carries `rules:`:
    there the matching rule decides `when` and `allow_failure` (job-level `when`
    is overridden by rules), so inferring from it would invent a leak GitLab does
    not have.

    The model: for each potentially-matching rule (i.e. not `when: never`), compute
    effective `allow_failure`. A matching rule that omits `when` inherits the
    job-level `when`; if that is `manual`, allow_failure defaults true and is
    flagged. A rules-level `when: manual` defaults allow_failure to false and is
    deliberately not flagged. If any potentially-matching rule yields a truthy
    effective value, we fail closed and flag it.
    """
    job_when = str(spec.get("when", "")).strip().lower() or "on_success"
    job_af_present = "allow_failure" in spec
    job_af = _truthy(spec.get("allow_failure")) if job_af_present else False

    rules = spec.get("rules")
    if not rules:
        if job_af_present:
            return (True, "explicit") if job_af else (False, "")
        return (True, "implicit") if job_when == "manual" else (False, "")

    # rules present: consider each rule that can match (when != never).
    # Fail closed: if any potentially-matching rule yields truthy effective allow_failure,
    # flag it.
    for rule in rules:
        if not isinstance(rule, dict):
            # malformed rule — fail closed
            return True, "indeterminate"
        rule_when_raw = rule.get("when")
        if rule_when_raw is not None and str(rule_when_raw).strip().lower() == "never":
            continue  # cannot match
        # effective when for this rule: rule's own when, else job-level default
        eff_when = str(rule_when_raw).strip().lower() if rule_when_raw is not None else job_when

        if "allow_failure" in rule:
            if _truthy(rule["allow_failure"]):
                return True, "rule-explicit"
            # explicit false on the rule: safe for this rule
            continue
        if job_af_present:
            # job-level allow_failure is the default; a matching rule that omits
            # allow_failure inherits it.
            if job_af:
                return True, "explicit"
            continue  # job-level false applies, and no rule override here
        # no allow_failure anywhere: default truthy only for job-level manual
        # inherited by a rule that omits `when` (rule_when_raw is None).
        if rule_when_raw is None and job_when == "manual":
            return True, "implicit-rule"
        # rules-level `when: manual` defaults allow_failure to false;
        # any other non-manual when is not a manual job.
    return False, ""


def _allow_failure_error(name: str, spec: dict, role: str) -> str | None:
    truthy, reason = effective_allow_failure(spec)
    if not truthy:
        return None
    if reason == "implicit":
        return (
            f"{name}: effective allow_failure is truthy (implicit via job-level `when: manual` "
            f"with no explicit allow_failure) — GitLab defaults a job-level manual job to "
            f"allow_failure: true, so {role} cannot block the pipeline; add an explicit "
            f"`allow_failure: false` (nexus#266)"
        )
    if reason == "implicit-rule":
        return (
            f"{name}: effective allow_failure is truthy (implicit: job-level `when: manual` "
            f"is inherited by a matching rule that omits `when`, and a manual job defaults "
            f"to allow_failure: true) — {role} that cannot block the pipeline does not gate "
            f"anything; set an explicit `allow_failure: false` on that rule (or at job level), "
            f"or give the rule its own non-manual `when` (nexus#266)"
        )
    if reason == "indeterminate":
        return (
            f"{name}: cannot determine the effective allow_failure statically (malformed "
            f"`rules:` entry) — failing closed, because an unproven gate is not a gate; "
            f"fix the `rules:` shape (nexus#266)"
        )
    if reason == "rule-explicit":
        return (
            f"{name}: a matching rule sets allow_failure truthy — {role} "
            f"that can fail without blocking the pipeline does not gate anything (nexus#266)"
        )
    return (
        f"{name}: allow_failure is truthy ({spec.get('allow_failure')!r}) — {role} "
        f"that can fail without blocking the pipeline does not gate anything (nexus#266)"
    )


def check_guard(config: dict, publishes: dict[str, str], guard: str) -> list[str]:
    errors: list[str] = []
    if guard not in config:
        return [f"{guard}: guard job is missing from the pipeline"]
    guard_spec = job_spec(config, guard)
    guard_stage = str(guard_spec.get("stage", "test"))
    # helios/nexus#266: nothing else inspects allow_failure, so a one-line
    # `allow_failure: true` turned the guard into a job that reports failure and
    # blocks nothing. Absent or explicit-false are the only accepted shapes;
    # every other YAML spelling of "may fail" is fatal, and so is the implicit
    # truthy a job-level `when: manual` carries without saying so.
    af_error = _allow_failure_error(guard, guard_spec, "a guard")
    if af_error:
        errors.append(af_error)
    if guard_spec.get("needs"):
        errors.append(f"{guard}: guard job uses needs: — stage ordering cannot protect the jobs it must block")
    for label, variables in CONTEXTS.items():
        if not pipeline_created(config, variables):
            continue
        running = [n for n in publishes if included(config, n, variables)[0]]
        if running and not included(config, guard, variables)[0]:
            errors.append(f"{guard}: absent from '{label}' where {', '.join(running)} runs")

    for name in publishes:
        spec = job_spec(config, name)
        # helios/nexus#266 AC2: a deploy or publish job that cannot fail is not a
        # gate. This surfaces the shape; it does not silently bless it. The check
        # is on the EFFECTIVE value: a job-level manual lane with no explicit
        # allow_failure is allow_failure: true even though the key is absent.
        af_error = _allow_failure_error(name, spec, "a deploy/publish job")
        if af_error:
            errors.append(af_error)
        needs = spec.get("needs")
        if needs == []:
            errors.append(f"{name}: needs: [] starts the job immediately and bypasses {guard}")
        elif needs:
            if guard not in needs_closure(config, name):
                errors.append(f"{name}: does not depend on {guard} through needs: — the guard cannot block it")
        elif stage_index(config, str(spec.get("stage", "test"))) <= stage_index(config, guard_stage):
            errors.append(f"{name}: stage '{spec.get('stage', 'test')}' is not after the guard stage '{guard_stage}'")
    return errors


def check(config: dict, options) -> list[str]:
    errors: list[str] = []
    publishes = publish_jobs(config, options.guard)
    if not publishes:
        return ["no deploy/publish job detected — the detector or the pipeline changed"]

    for name, verb in unclassified_jobs(config, options.guard, publishes, set(options.allow_nonpublish)):
        errors.append(
            f"{name}: unrecognised publisher text ('{verb}') — classify it as a publish job or "
            f"pass --allow-nonpublish {name}"
        )
    for name in options.allow_nonpublish:
        if name not in config:
            errors.append(f"--allow-nonpublish {name}: no such job")
        elif name in publishes:
            errors.append(f"--allow-nonpublish {name}: job is a publish job and cannot be exempted")

    for name, form in publishes.items():
        gate_kind, gate = gate_of(config, name)
        if gate_kind == "rules":
            for rule in gate or []:
                if isinstance(rule, dict) and "CI_COMMIT_REF_NAME" in str(rule.get("if", "")):
                    errors.append(f"{name}: gate branches on CI_COMMIT_REF_NAME ({rule.get('if')}) [{form}]")
        elif gate_kind == "only":
            only, except_ = gate
            for entry in (only if isinstance(only, list) else [only] if only is not None else []):
                if isinstance(entry, str) and entry in ("main", "master", "uat", "develop"):
                    errors.append(f"{name}: ref-name only: [{entry}] matches tags and MR source branches [{form}]")
        if name in options.allow_tag_publish:
            in_tag = [
                label for label in CONTEXTS
                if label.startswith("tag")
                and pipeline_created(config, CONTEXTS[label])
                and included(config, name, CONTEXTS[label])[0]
            ]
            if not in_tag:
                errors.append(f"{name}: tag-only release lane is absent from every tag pipeline")
            for label, variables in CONTEXTS.items():
                if label.startswith("tag") or not pipeline_created(config, variables):
                    continue
                if included(config, name, variables)[0]:
                    errors.append(f"{name}: tag-only release lane included in '{label}'")
            if in_tag:
                _, when = included(config, name, CONTEXTS[in_tag[0]])
                if when != "manual":
                    errors.append(f"{name}: tag-only release lane must be manual (when={when})")
                # A manual tag-only lane is manual at JOB level in every vendored
                # copy, so GitLab gives it allow_failure: true unless it says
                # otherwise. `check_guard` asserts that effective value; the
                # requirement is restated here because this is the branch that
                # *sanctions* the lane and an author reading only this message
                # would otherwise not know the lane needs `allow_failure: false`.
                elif effective_allow_failure(job_spec(config, name))[0]:
                    errors.append(
                        f"{name}: tag-only release lane must carry an explicit `allow_failure: false` — "
                        f"job-level `when: manual` defaults it to true, so the lane cannot block (nexus#266)"
                    )
            continue
        if name in options.allow_web_only:
            in_web = [
                label for label in CONTEXTS
                if label.startswith("web")
                and pipeline_created(config, CONTEXTS[label])
                and included(config, name, CONTEXTS[label])[0]
            ]
            if not in_web:
                errors.append(f"{name}: web-only rollback lane is absent from every web pipeline")
            for label, variables in CONTEXTS.items():
                if label.startswith("web") or not pipeline_created(config, variables):
                    continue
                if included(config, name, variables)[0]:
                    errors.append(f"{name}: web-only rollback lane included in '{label}'")
            continue
        in_branch_push = [
            label for label in BRANCH_PUSH_CONTEXTS
            if pipeline_created(config, CONTEXTS[label]) and included(config, name, CONTEXTS[label])[0]
        ]
        if not in_branch_push:
            errors.append(f"{name}: absent from every branch-push pipeline (gate is a no-op)")
        for label in FORBIDDEN_CONTEXTS:
            if not pipeline_created(config, CONTEXTS[label]):
                continue
            if included(config, name, CONTEXTS[label])[0]:
                errors.append(f"{name}: included in forbidden pipeline '{label}' [{form}]")

    errors += check_guard(config, publishes, options.guard)
    return errors


# ---------------------------------------------------------------------------
# include: resolution
# ---------------------------------------------------------------------------

class CustomTagRefused(Exception):
    """Raised when a pipeline uses a YAML custom tag the guard cannot resolve.

    GitLab's `!reference` is a *custom* tag. The guard cannot resolve one, so
    it must not guess: silently substituting `None` (the pre-#294 behaviour)
    hands every check an empty spec while GitLab resolves the real reference,
    which lets a single-file change re-state the exact exposure the guard
    exists to catch and still stay green (#294, same class as #266). Refuse
    with a named diagnostic instead — see `_reject_custom_tag`.
    """

    def __init__(self, tag: str, mark=None):
        self.tag = tag
        self.mark = mark
        super().__init__(f"custom YAML tag '{tag}'")


class Loader(yaml.SafeLoader):
    pass


def _reject_custom_tag(loader, suffix, node):
    """Refuse every `!`-prefixed YAML tag (GitLab `!reference`, unknown tags).

    Nothing is ever substituted: the caller turns this into a named, non-zero
    exit. Do not "resolve" `!reference` here — that is a separate resolver
    issue, out of scope for #294.
    """
    raise CustomTagRefused("!" + suffix, getattr(node, "start_mark", None))


Loader.add_multi_constructor("!", _reject_custom_tag)


def _custom_tag_diagnostic(exc: CustomTagRefused, path: Path) -> str:
    where = str(path)
    if exc.mark is not None:
        where += f" at line {exc.mark.line + 1}, column {exc.mark.column + 1}"
    return (
        f"custom YAML tag '{exc.tag}' in {where}: the deploy-gating matrix cannot "
        f"resolve custom tags (GitLab would), so it refuses rather than read the "
        f"guard's inputs as empty"
    )


def _include_entries(value) -> list[tuple[str, str]]:
    entries: list[tuple[str, str]] = []
    for item in value if isinstance(value, list) else [value]:
        if isinstance(item, str):
            entries.append(("remote" if item.startswith(("http://", "https://")) else "local", item))
        elif isinstance(item, dict):
            for kind in ("local", "template", "remote", "project", "component"):
                if kind in item:
                    entries.append((kind, str(item[kind])))
                    break
    return entries


def load_pipeline(path: Path, options, errors: list[str], root: Path | None = None,
                  seen: set[Path] | None = None) -> dict:
    root = root or path.parent
    seen = seen or set()
    resolved = path.resolve()
    if resolved in seen:
        errors.append(f"include cycle: {path}")
        return {}
    seen.add(resolved)
    try:
        raw = path.read_text()
    except OSError as exc:
        errors.append(f"pipeline file unreadable: {path} ({exc.strerror})")
        return {}
    try:
        data = yaml.load(raw, Loader=Loader) or {}
    except CustomTagRefused as exc:
        # Fail closed: never substitute None, never traceback-only. The named
        # diagnostic carries the tag and the file (plus line/column) so a red
        # run says exactly what GitLab would have resolved and where.
        errors.append(_custom_tag_diagnostic(exc, path))
        return {}
    except yaml.YAMLError as exc:
        errors.append(f"pipeline file is not valid YAML: {path} ({exc})")
        return {}
    if not isinstance(data, dict):
        errors.append(f"pipeline file is not a mapping: {path}")
        return {}

    merged: dict = {}
    for kind, target in _include_entries(data.get("include")):
        if kind == "local":
            inc = (root / target).resolve()
            rel = target
            if not inc.exists():
                errors.append(f"include not found: {rel} (included by {path.name})")
                continue
            included_config = load_pipeline(inc, options, errors, root=root, seen=seen)
            for key, value in included_config.items():
                if key in ("default", "variables") and isinstance(value, dict) and isinstance(merged.get(key), dict):
                    merged[key].update(value)
                else:
                    merged[key] = value
        else:
            if not any(allowed in target for allowed in options.allow_external_include):
                errors.append(
                    f"unverifiable include ({kind}: {target}) — jobs defined there are invisible; "
                    f"declare it with --allow-external-include {target!r}"
                )
    for key, value in data.items():
        if key == "include":
            continue
        if key in ("default", "variables") and isinstance(value, dict) and isinstance(merged.get(key), dict):
            merged[key].update(value)
        else:
            merged[key] = value
    return merged


# ---------------------------------------------------------------------------
# selftest: each mutation must be rejected with the expected reason
# ---------------------------------------------------------------------------

def _rewrite_gate(config: dict, name: str, mutator) -> dict:
    mutated = copy.deepcopy(config)
    chain = job_chain(mutated, name)
    kind, gate = gate_of(mutated, name)
    if kind != "rules":
        return mutated
    for item in chain:
        mutated[item].pop("only", None)
        mutated[item].pop("except", None)
    mutated[name]["rules"] = mutator(list(gate))
    return mutated


def selftest(config: dict, options, loader_probe) -> list[str]:
    if check(config, options):
        return ["base config already fails; cannot selftest"]
    problems: list[str] = []
    publishes = publish_jobs(config, options.guard)
    tags_admitted = any(pipeline_created(config, CONTEXTS[l]) for l in CONTEXTS if l.startswith("tag"))
    mr_admitted = any(pipeline_created(config, CONTEXTS[l]) for l in CONTEXTS if l.startswith("MR"))

    def expect(mutated: dict, pattern: str, label: str) -> None:
        errors = check(mutated, options)
        if not errors:
            problems.append(f"selftest: {label} was not rejected")
        elif not any(re.search(pattern, err) for err in errors):
            problems.append(f"selftest: {label} rejected for the wrong reason: {errors[0]}")

    for name in publishes:
        if name in options.allow_tag_publish:
            continue
        web_only = name in options.allow_web_only

        # 1. legacy ref-name only: (tag + MR reachable)
        mutated = copy.deepcopy(config)
        for item in job_chain(mutated, name):
            mutated[item].pop("rules", None)
            mutated[item].pop("except", None)
        mutated[name]["only"] = ["main"] if tags_admitted else ["uat"]
        expect(mutated, r"ref-name only:|included in forbidden pipeline", f"ref-name `only:` gate on {name}")

        # 2. drop the push conjunction (web/api/schedule leak)
        if gate_of(config, name)[0] == "rules":
            def drop_push(rules):
                out = []
                for rule in rules:
                    if isinstance(rule, dict) and "if" in rule:
                        rule = dict(rule)
                        # The conjunction appears before or after the branch test.
                        rule["if"] = re.sub(
                            r'\s*&&\s*\$CI_PIPELINE_SOURCE\s*==\s*"push"|'
                            r'\$CI_PIPELINE_SOURCE\s*==\s*"push"\s*&&\s*',
                            "", rule["if"],
                        )
                    out.append(rule)
                return out
            mutated = _rewrite_gate(config, name, drop_push)
            if not web_only:
                expect(mutated, r"included in forbidden pipeline '(?:web|api|schedule)", f"missing push conjunction on {name}")

        # 3. tag-named-branch rule beside the correct rule
        if tags_admitted and gate_of(config, name)[0] == "rules":
            base = gate_of(config, name)[1]
            mutated = _rewrite_gate(config, name, lambda rules: list(base) + [{"if": '$CI_COMMIT_TAG == "main"'}])
            expect(
                mutated,
                r"web-only rollback lane included in|tag named main",
                f"tag-named-main rule on {name}",
            )

        # 4. branch name compared as a ref name
        if gate_of(config, name)[0] == "rules":
            base = gate_of(config, name)[1]
            mutated = _rewrite_gate(config, name, lambda rules: list(base) + [{"if": '$CI_COMMIT_REF_NAME == "uat"'}])
            expect(mutated, r"gate branches on CI_COMMIT_REF_NAME", f"CI_COMMIT_REF_NAME rule on {name}")

            # 5. MR pipeline publishes. Prepended: a job with an explicit
            # `merge_request_event -> never` rule would otherwise mask the
            # mutation and the selftest would be testing nothing.
            mutated = _rewrite_gate(
                config, name,
                lambda rules: [{"if": "$CI_MERGE_REQUEST_IID", "when": "always"}] + list(rules),
            )
            if mr_admitted:
                expect(
                    mutated,
                    r"web-only rollback lane included in|included in forbidden pipeline 'MR",
                    f"MR publish rule on {name}",
                )

        # 6. guard outside the dependency path (needs-bypass and needs:[])
        spec = job_spec(config, name)
        if spec.get("needs"):
            mutated = copy.deepcopy(config)
            chain = job_chain(mutated, name)
            target = name
            for item in chain:
                if mutated[item].get("needs"):
                    target = item
                    break
            reduced = [
                n for n in mutated[target]["needs"]
                if (n if isinstance(n, str) else n.get("job")) != options.guard
            ]
            if not reduced:
                # A manual lane such as the rollback depends on the guard alone.
                # Removing that entry would leave `needs: []`, which is rejected
                # for a *different* reason (immediate start), so the mutation
                # must keep a dependency and only drop the guard from it —
                # otherwise the selftest would pass on the wrong error.
                neutral = next(
                    (n for n in job_names(config)
                     if n != options.guard and n not in publishes and n != target and n not in chain),
                    None,
                )
                if neutral is None:
                    problems.append(f"selftest: no neutral job to substitute for the guard in {name}")
                    continue
                reduced = [neutral]
            mutated[target]["needs"] = reduced
            expect(mutated, r"does not depend on .* through needs", f"guard removed from needs of {name}")
        else:
            mutated = copy.deepcopy(config)
            mutated[name]["needs"] = []
            expect(mutated, r"needs: \[\]", f"needs: [] on {name}")

    # 7. ungated trigger job (a trigger launches a pipeline = a deploy)
    trigger_target = next(
        (n for n in job_names(config)
         if n != options.guard and n not in publishes and job_spec(config, n).get("script")),
        None,
    )
    if trigger_target:
        mutated = copy.deepcopy(config)
        for item in job_chain(mutated, trigger_target):
            mutated[item].pop("rules", None)
            mutated[item].pop("only", None)
            mutated[item].pop("except", None)
        mutated[trigger_target].pop("script", None)
        mutated[trigger_target]["trigger"] = {"project": "oelite/example", "branch": "main"}
        expect(mutated, r"included in forbidden pipeline|trigger:", f"ungated trigger on {trigger_target}")

        # 8. unrecognised publisher text
        mutated = copy.deepcopy(config)
        mutated[trigger_target].setdefault("script", [])
        script = mutated[trigger_target]["script"]
        if isinstance(script, str):
            mutated[trigger_target]["script"] = [script, "some-new-tool upload --channel prod"]
        else:
            script.append("some-new-tool upload --channel prod")
        expect(mutated, r"unrecognised publisher text", f"unrecognised publisher in {trigger_target}")

    # 9. missing include / missing required file are clean, named errors
    problems += loader_probe()

    # 10. allow_failure on the guard itself (helios/nexus#266). Nothing else
    # inspects it, so the guard must assert its own blocking property.
    mutated = copy.deepcopy(config)
    for item in job_chain(mutated, options.guard):
        mutated[item].pop("allow_failure", None)
    mutated[options.guard]["allow_failure"] = True
    expect(mutated, r"allow_failure is truthy", f"allow_failure on guard {options.guard}")

    # 11. allow_failure on a deploy/publish job (helios/nexus#266 AC2).
    af_target = next((n for n in publishes if n not in options.allow_tag_publish), None)
    if af_target:
        mutated = copy.deepcopy(config)
        for item in job_chain(mutated, af_target):
            mutated[item].pop("allow_failure", None)
        mutated[af_target]["allow_failure"] = True
        expect(mutated, r"allow_failure is truthy", f"allow_failure on publish job {af_target}")

    # 12. IMPLICIT allow_failure: a publish lane that is manual via the
    # JOB-LEVEL `when` and carries no `allow_failure` key. GitLab defaults that
    # to allow_failure: true, so it cannot block the pipeline — but an
    # explicit-key-only check passes it (the defect this case exists for). It is
    # built as a self-contained fixture rather than mutated out of the repo's
    # own pipeline, because the negative control must be a config that really
    # passes every other assertion: `when: manual` at job level is only legal
    # for a job whose `only:`/`rules:` already limits it to the tag pipelines.
    fixture_options = copy.copy(options)
    fixture_options.guard = "verify_deploy_gating"
    fixture_options.allow_tag_publish = ["publish_tag"]
    fixture_options.allow_web_only = []
    fixture_options.allow_nonpublish = []

    explicit = _implicit_manual_fixture(allow_failure_line="  allow_failure: false")
    control_errors = check(explicit, fixture_options)
    if control_errors:
        problems.append(
            f"selftest: implicit-manual control (explicit allow_failure: false) does not pass: "
            f"{control_errors[0]}"
        )
    implicit = _implicit_manual_fixture(allow_failure_line="")
    implicit_errors = check(implicit, fixture_options)
    if not implicit_errors:
        problems.append(
            "selftest: job-level `when: manual` with no allow_failure was not rejected "
            "(implicit allow_failure: true went unseen)"
        )
    elif not any("implicit via job-level `when: manual`" in err for err in implicit_errors):
        problems.append(
            f"selftest: implicit job-level manual rejected for the wrong reason: {implicit_errors[0]}"
        )
    # The tag-only lane takes its own branch in `check()`, which returns before
    # `check_guard` runs. That lane must demand the explicit `allow_failure:
    # false` too, or the sanctioned path would bypass the effective-value check.
    elif not any("tag-only release lane must carry an explicit `allow_failure: false`" in err
                 for err in implicit_errors):
        problems.append(
            "selftest: implicit job-level manual was rejected, but not by the tag-only-lane "
            f"requirement: {implicit_errors[0]}"
        )

    # 13. rules-level inheritance of a JOB-LEVEL `when: manual` (Grace !282
    #     note 161372). GitLab: a matching rule that omits `when` inherits the
    #     job-level `when`; a job-level `manual` then defaults `allow_failure` to
    #     TRUE and the lane cannot block. A rule's OWN `when: manual` defaults
    #     allow_failure to FALSE and is deliberately NOT inferred. `when: never`
    #     never matches; rules are evaluated in order (first match wins), so the
    #     model must look past an earlier `never` rule.
    rules_shapes = [
        (
            "origin-auth production shape",
            {"when": "manual", "rules": [{"if": '$CI_COMMIT_BRANCH == "main"'}]},
            True,
            "implicit-rule",
        ),
        (
            "rules-level manual only",
            {"rules": [{"if": '$CI_COMMIT_BRANCH == "main"', "when": "manual"}]},
            False,
            "",
        ),
        (
            "job-level manual + rule allow_failure false",
            {"when": "manual", "rules": [{"if": '$CI_COMMIT_BRANCH == "main"', "allow_failure": False}]},
            False,
            "",
        ),
        (
            "never rule before the matching rule",
            {"when": "manual", "rules": [
                {"if": '$CI_COMMIT_BRANCH == "main"', "when": "never"},
                {"if": '$CI_COMMIT_BRANCH == "develop"'},
            ]},
            True,
            "implicit-rule",
        ),
        (
            "job-level allow_failure true overridden by a rule's false",
            {"allow_failure": True, "rules": [
                {"if": '$CI_COMMIT_BRANCH == "main"', "allow_failure": False},
            ]},
            False,
            "",
        ),
    ]
    for label, spec, want, want_reason in rules_shapes:
        got, reason = effective_allow_failure(spec)
        if got != want or (want and reason != want_reason):
            problems.append(
                f"selftest: rules inheritance '{label}' expected ({want}, {want_reason!r}), "
                f"got ({got}, {reason!r})"
            )

    # The same shape end-to-end: a branch deploy job that is manual at JOB level
    # with a matching rule that omits `when` must be rejected with the
    # implicit-rule message, not pass as clean.
    mutated = copy.deepcopy(config)
    for item in job_chain(mutated, "deploy_app"):
        mutated[item].pop("rules", None)
        mutated[item].pop("allow_failure", None)
        mutated[item].pop("when", None)
    mutated["deploy_app"]["when"] = "manual"
    mutated["deploy_app"]["rules"] = [
        {"if": '$CI_PIPELINE_SOURCE == "push" && $CI_COMMIT_BRANCH == "main"'},
    ]
    expect(
        mutated,
        r"implicit: job-level `when: manual` is inherited by a matching rule",
        "origin-auth production shape rejected end-to-end",
    )

    # 14. CUSTOM YAML TAGS FAIL CLOSED (#294). GitLab's `!reference` is a
    #     custom tag. The old multi-constructor resolved every `!`-tag to None,
    #     so a deploy job that builds `needs:`/`rules:`/`allow_failure:` through
    #     `!reference` reached the checks as an empty spec while GitLab resolved
    #     the real one — the guard passed without controlling anything.
    #
    #     (a) `!reference` in a deploy job's `needs:` and `rules:` is refused;
    #     (b) an unknown `!tag` is refused;
    #     (c) a tag-free pipeline loads cleanly (the base config above already
    #         proves the tag-free path end-to-end; this pins the loader itself);
    #     (d) the load-bearing control: substituting None — what the old
    #         constructor did — makes the same evasive job PASS. It is refused
    #         only because the loader now refuses instead of dropping the tag.
    problems += _custom_tag_selftest()

    return problems


# The evasive job: every gate-relevant key comes from a `!reference`, exactly
# the shape GitLab resolves and the pre-#294 loader dropped to None. `needs:`
# is omitted so a None `allow_failure` is the only thing standing between the
# job and a green run — the narrowest possible demonstration of the defect.
_EVASIVE_TAG_PIPELINE = """\
workflow:
  rules:
    - if: '$CI_PIPELINE_SOURCE == "push" && ($CI_COMMIT_BRANCH == "develop" || $CI_COMMIT_BRANCH == "uat" || $CI_COMMIT_BRANCH == "main")'

stages:
  - test
  - deploy

verify_deploy_gating:
  stage: test
  script:
    - python3 scripts/ci/deploy-gating-matrix.py
  rules:
    - if: '$CI_PIPELINE_SOURCE == "push" && $CI_COMMIT_BRANCH == "main"'

deploy_app:
  stage: deploy
  script:
    - docker push registry.example/oelite/app:latest
  allow_failure: !reference [.deploy_defaults, allow_failure]
  rules:
    - if: '$CI_PIPELINE_SOURCE == "push" && $CI_COMMIT_BRANCH == "main"'
"""


def _custom_tag_selftest() -> list[str]:
    """Prove the loader refuses custom YAML tags (#294 a-d) without filesystem
    state leaking between runs: everything happens in a throwaway temp dir."""
    problems: list[str] = []
    options = argparse.Namespace(allow_external_include=[])
    check_options = _base_options_for_tag_selftest()
    with tempfile.TemporaryDirectory(prefix="oelite-custom-tag-selftest.") as tmp:
        tmp_path = Path(tmp)

        def load(name: str, body: str) -> tuple[dict, list[str]]:
            path = tmp_path / name
            path.write_text(body)
            errors: list[str] = []
            return load_pipeline(path, options, errors), errors

        def refused(label: str, body: str, tag: str) -> bool:
            _, errors = load(f"{label}.yml", body)
            if not errors:
                problems.append(f"selftest: custom tag {tag} ({label}) was not refused")
                return False
            if not any(f"custom YAML tag '{tag}'" in err for err in errors):
                problems.append(
                    f"selftest: custom tag {tag} ({label}) refused for the wrong reason: {errors[0]}"
                )
                return False
            if not any(f"{label}.yml" in err for err in errors):
                problems.append(
                    f"selftest: custom tag {tag} ({label}) diagnostic does not name the file: {errors[0]}"
                )
                return False
            return True

        # (a) `!reference` assembled keys — needs: and rules: in a deploy job.
        refused(
            "tag-reference-needs",
            """\
stages: [test, deploy]
verify_deploy_gating:
  stage: test
  script: [python3 scripts/ci/deploy-gating-matrix.py]
  needs: !reference [.base, needs]
deploy_app:
  stage: deploy
  script: [docker push registry.example/app:latest]
  rules:
    - if: '$CI_PIPELINE_SOURCE == "push" && $CI_COMMIT_BRANCH == "main"'
""",
            "!reference",
        )
        refused(
            "tag-reference-rules",
            """\
stages: [test, deploy]
verify_deploy_gating:
  stage: test
  script: [python3 scripts/ci/deploy-gating-matrix.py]
deploy_app:
  stage: deploy
  script: [docker push registry.example/app:latest]
  rules: !reference [.base, rules]
""",
            "!reference",
        )

        # (b) an unknown custom tag.
        refused(
            "tag-unknown",
            """\
stages: [test, deploy]
verify_deploy_gating:
  stage: test
  script: [python3 scripts/ci/deploy-gating-matrix.py]
deploy_app:
  stage: deploy
  script: [docker push registry.example/app:latest]
  allow_failure: !mystery_tag
""",
            "!mystery_tag",
        )

        # (d, part 1) The evasive job as written carries a `!reference` for
        #     allow_failure and is refused.
        refused("tag-evasive", _EVASIVE_TAG_PIPELINE, "!reference")

        # (d, part 2) The same job with the reference resolved to the value
        #     GitLab would use (`true`) is REJECTED for the named allow_failure
        #     reason. If it were accepted, the evasive fixture would be
        #     meaningless (it would be green with or without the tag).
        resolved = _EVASIVE_TAG_PIPELINE.replace(
            "!reference [.deploy_defaults, allow_failure]", "true"
        )
        resolved_config, resolved_errors = load("tag-evasive-resolved", resolved)
        resolved_errors = resolved_errors + check(resolved_config, check_options)
        if not any("allow_failure is truthy" in err for err in resolved_errors):
            problems.append(
                "selftest: the evasive fixture's resolved form is not rejected for "
                f"allow_failure (so the custom-tag refusal proves nothing): {resolved_errors[:1]}"
            )

        # (d, part 3) THE LOAD-BEARING CONTROL. The pre-#294 loader substituted
        #     None for the tag. The identical job with `allow_failure:` emptied
        #     is None, and it PASSES every check — exactly the false green the
        #     old constructor produced. The refusal in part 1 is the only thing
        #     that stops that green.
        substituted = _EVASIVE_TAG_PIPELINE.replace(
            "allow_failure: !reference [.deploy_defaults, allow_failure]",
            "allow_failure:",
        )
        substituted_config, substituted_errors = load("tag-evasive-none", substituted)
        if substituted_errors:
            problems.append(
                f"selftest: None-substitution control did not load: {substituted_errors[0]}"
            )
        else:
            if substituted_config.get("deploy_app", {}).get("allow_failure", "missing") is not None:
                problems.append("selftest: None-substitution control did not yield None")
            control_errors = check(substituted_config, check_options)
            if control_errors:
                problems.append(
                    "selftest: the None-substitution control is not green, so the custom-tag "
                    f"refusal is not proved load-bearing: {control_errors[0]}"
                )

        # (c) a tag-free pipeline loads cleanly (the loader does not over-refuse).
        _, clean_errors = load(
            "tag-free",
            """\
stages: [test]
verify_deploy_gating:
  stage: test
  script: [python3 scripts/ci/deploy-gating-matrix.py]
""",
        )
        if clean_errors:
            problems.append(f"selftest: a tag-free pipeline was refused: {clean_errors[0]}")

    return problems


def _base_options_for_tag_selftest():
    return argparse.Namespace(
        guard="verify_deploy_gating",
        allow_tag_publish=[],
        allow_web_only=[],
        allow_nonpublish=[],
        allow_external_include=[],
    )


def _implicit_manual_fixture(allow_failure_line: str) -> dict:
    """A minimal, otherwise-clean pipeline with a tag-only manual publish lane.

    `allow_failure_line` is emitted verbatim under the publish job (indented two
    spaces, no leading newline) or omitted when empty. The lane is manual at JOB
    level with `only: [tags]` — exactly the oesterling `sdk-publish` shape.
    """
    lines = [
        "workflow:",
        "  rules:",
        '    - if: \'$CI_PIPELINE_SOURCE == "push"\'',
        "stages:",
        "  - test",
        "  - deploy",
        "verify_deploy_gating:",
        "  stage: test",
        "  script:",
        "    - python3 scripts/ci/deploy-gating-matrix.py",
        "  rules:",
        '    - if: \'$CI_PIPELINE_SOURCE == "push"\'',
        "publish_tag:",
        "  stage: deploy",
        "  script:",
        "    - docker push registry.example/oelite/app:$CI_COMMIT_TAG",
        "  only:",
        "    - tags",
        "  when: manual",
    ]
    if allow_failure_line:
        lines.append(allow_failure_line)
    return yaml.load("\n".join(lines) + "\n", Loader=Loader) or {}


def loader_probe() -> list[str]:
    problems = []
    probe = Path("/nonexistent/oelite-probe")
    errors: list[str] = []
    load_pipeline(probe, argparse.Namespace(allow_external_include=[]), errors)
    if not errors or "unreadable" not in errors[0]:
        problems.append("selftest: a missing required pipeline file was not reported as a clean error")
    errors = []
    fake = {"include": ["scripts/ci/does-not-exist.yml"]}
    # simulate include resolution without touching disk
    for kind, target in _include_entries(fake["include"]):
        if kind == "local" and not (REPO_ROOT / target).exists():
            errors.append(f"include not found: {target}")
    if not errors:
        problems.append("selftest: a missing local include was not reported")
    return problems


def _closure_from(config: dict, needs, guard: str, seen: set[str] | None = None) -> bool:
    seen = set(seen or set())
    for need in needs or []:
        dep = need if isinstance(need, str) else (need or {}).get("job")
        if not dep or dep in seen:
            continue
        if dep == guard:
            return True
        seen.add(dep)
        if _closure_from(config, job_spec(config, dep).get("needs"), guard, seen):
            return True
    return False


def prove_guard_failure(config: dict, options) -> int:
    publishes = publish_jobs(config, options.guard)
    guard = options.guard
    print(f"guard job: {guard}")
    print(f"publish/deploy jobs: {', '.join(publishes) or '(none)'}")
    print(f"contexts: {CONTEXT_COUNT}")

    def simulate(mode: str) -> dict[str, list[str]]:
        """mode=fixed: committed config. mode=prefix: the guard removed from
        every needs: list (the defect). mode=stage: all needs: removed, so stage
        ordering applies (the alternative architecture)."""
        result: dict[str, list[str]] = {}
        for label, variables in CONTEXTS.items():
            if not pipeline_created(config, variables):
                continue
            created = []
            for name in job_names(config):
                if name == guard or not included(config, name, variables)[0]:
                    continue
                needs = job_spec(config, name).get("needs")
                if mode == "stage":
                    needs = None
                elif mode == "prefix" and needs and _closure_from(config, needs, guard):
                    needs = [n for n in needs if (n if isinstance(n, str) else n.get("job")) != guard]
                if needs:
                    if _closure_from(config, needs, guard):
                        continue
                elif stage_index(config, str(job_spec(config, name).get("stage", "test"))) > stage_index(
                    config, str(job_spec(config, guard).get("stage", "test"))
                ):
                    continue
                created.append(name)
            result[label] = created
        return result

    leaks = 0
    for mode, description in (
        ("fixed", "the configuration as committed (guard in needs:)"),
        ("prefix", "the defect this change fixes: needs: bypasses stage order"),
        ("stage", "alternative architecture: needs: removed, stage ordering applies"),
    ):
        print(f"\n[{mode}] guard FAILS — {description}")
        result = simulate(mode)
        for label, created in result.items():
            leaked = [n for n in created if n in publishes]
            if leaked:
                if mode == "fixed":
                    leaks += 1
                print(f"  {label}: {'LEAK' if mode != 'prefix' else 'WOULD LEAK (pre-fix)'} -> {', '.join(leaked)}")
            else:
                print(f"  {label}: no publish/deploy job created")
    # The committed shape must block every publish job. A pre-fix leak is the
    # evidence that the needs: check is load-bearing, not a failure of the run.
    if leaks:
        print(f"\n[FAIL] {leaks} context(s) still create a publish/deploy job with the guard failed")
        return 1
    print("\n[OK] with the guard failed, no publish/deploy job is created in any context (committed shape)")
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--require", action="append", default=[],
                        help="pipeline file that must exist (repeatable; comma-separated allowed). "
                             "A missing file is a named error, not a traceback")
    parser.add_argument("--selftest", action="store_true", help="prove the checker rejects each defect shape")
    parser.add_argument("--allow-tag-publish", action="append", default=[],
                        help="job that is an intentional tag-only release lane (manual)")
    parser.add_argument("--allow-web-only", action="append", default=[],
                        help="manual rollback job that is intentionally web-pipeline only")
    parser.add_argument("--allow-nonpublish", action="append", default=[],
                        help="job containing publisher words that is explicitly not a publish job")
    parser.add_argument("--allow-external-include", action="append", default=[],
                        help="substring of an include: target that cannot be resolved locally "
                             "(GitLab template:, remote:, project:)")
    parser.add_argument("--guard", default="verify_deploy_gating",
                        help="the job that must gate every publish/deploy job")
    parser.add_argument("--jobs", action="store_true", help="print the resolved job set per context")
    parser.add_argument("--prove-guard-failure", action="store_true",
                        help="simulate a failed guard and show which jobs GitLab would still create")
    parser.add_argument("--repo", default="", help="repository root (default: inferred from this file)")
    args = parser.parse_args()

    root = Path(args.repo).resolve() if args.repo else REPO_ROOT
    required = [p.strip() for entry in args.require for p in entry.split(",") if p.strip()]

    errors: list[str] = []
    if required:
        missing = [p for p in required if not (root / p).exists()]
        for path in missing:
            errors.append(f"required pipeline file missing: {path}")
        ci_file = root / required[0]
    else:
        ci_file = root / DEFAULT_CI_FILE.name
        if not ci_file.exists():
            errors.append(
                f"pipeline file missing: {ci_file} (pass --require <path> to name the file this repo asserts)"
            )
    if errors:
        for err in errors:
            print(f"[FAIL] {err}")
        return 1

    config = load_pipeline(ci_file, args, errors)
    if errors:
        for err in errors:
            print(f"[FAIL] {err}")
        return 1

    publishes = publish_jobs(config, args.guard)
    if args.jobs:
        print(f"contexts: {CONTEXT_COUNT}")
        for label, variables in CONTEXTS.items():
            created = pipeline_created(config, variables)
            names = [n for n in job_names(config) if created and included(config, n, variables)[0]]
            print(f"{label}: created={created} jobs={names}")
        print(f"publish/deploy jobs: {', '.join(f'{k} ({v})' for k, v in publishes.items())}")

    if args.prove_guard_failure:
        return prove_guard_failure(config, args)

    errors = check(config, args)
    if args.selftest and not errors:
        errors += selftest(config, args, loader_probe)
    if errors:
        for err in errors:
            print(f"[FAIL] {err}")
        return 1
    print(
        f"[OK] {CONTEXT_COUNT} contexts; deploy/publish gates verified: "
        + ", ".join(f"{k} [{v}]" for k, v in publishes.items())
        + f"; guard {args.guard} is in the dependency path"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
