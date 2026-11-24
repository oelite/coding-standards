# Secret Hygiene — Metadata-Only Kubernetes Secret Inspection

> **Rationale**: Incidents **#1048**, **#1051**, **#1902** (origin-auth) share one root cause:
> agents ran manual `kubectl get secret ... -o yaml|json` reads that leaked secret **VALUES**
> into logs, session transcripts, and MR comments. Emma's ruling (origin-auth#1902, note 113734)
> mandated a structural guardrail: a tooling path that **cannot** emit secret values.

## Tools

| Tool | Purpose |
|---|---|
| `scripts/oe-secret-meta` | Metadata-only secret inspection wrapper (list / keys / inspect) |
| `scripts/oe-kubectl-guard` | Pre-flight check that blocks value-emitting kubectl invocations on secrets |
| `scripts/hooks/oelite-guard.sh` (Gate G) | PreToolUse guard: blocks Bash commands that emit secret values (always on for agents) |

## oe-secret-meta

```
oe-secret-meta list    <namespace>            # secret NAMES only
oe-secret-meta keys    <namespace> <secret>   # KEY NAMES only (never values)
oe-secret-meta inspect <namespace> <secret>   # type, age, annotations, key encoded sizes
```

**Structural guarantees:**

- Only the three subcommands exist. There is **no** passthrough of arbitrary kubectl args.
- Any flag-like argument (`-o`, `--output`, `--template`, `--kubeconfig`, `-w`, …) is
  **refused before kubectl is invoked** — exit 2 with a `[REFUSED]` message.
- All kubectl access uses `-o go-template` over metadata and key names only. Secret values
  (`.data.*` contents) are never printed; `inspect` shows only `len` (encoded byte size).
- Namespace names are validated as DNS-1123 labels (dots are not allowed).
  Secret names are validated as DNS-1123 subdomains: dots are allowed, but every
  dot-separated label must itself be a valid DNS-1123 label (alphanumeric first
  and last character, hyphens only inside, at most 63 characters) and the total
  name is capped at 253 characters. Malformed shapes (`a..b`, `a.-b`, `-a.b`,
  `a-.b`) and over-long labels are refused before any kubectl call.
- Optional invocation audit log (metadata only — caller, timestamp, mode, ns, secret):
  set `OE_SECRET_META_AUDIT_LOG=<path>` (default `$TMPDIR/oe-secret-meta-audit.log`).
- For testing without a cluster, point `OE_SECRET_META_KUBECTL` at a fake kubectl.

## oe-kubectl-guard

Run **before** a kubectl invocation you are unsure about. The guard does NOT execute
kubectl; it only inspects the arguments and exits:

- `0` — invocation is metadata-safe (caller may proceed)
- `2` — **BLOCKED**: the invocation could emit secret values
- `1` — usage error

```
oe-kubectl-guard get secret my-secret -n prod -o yaml     # exit 2, BLOCKED
oe-kubectl-guard get secret my-secret -n prod             # exit 0, OK
oe-kubectl-guard get pods -n prod -o yaml                 # exit 0, OK (not a secret read)
```

## Refused-command matrix

| Invocation pattern | oe-secret-meta | oe-kubectl-guard |
|---|---|---|
| `get secret -o yaml` / `-o json` | refused (any `-o/--output`) | BLOCKED (exit 2) |
| `-o jsonpath={.data.*}` / `--output=jsonpath=…` | refused | BLOCKED |
| `-o custom-columns=…` / `-o wide` | refused | BLOCKED |
| `--template {{.data.*}}` | refused | BLOCKED |
| `go-template` that prints `.data` values | refused (no such path exists) | BLOCKED |
| `go-template` key-only iteration (printing `$k`) | allowed (keys cmd) | BLOCKED (guard is conservative; use `oe-secret-meta keys` instead) |
| unknown flags (`--kubeconfig`, `--server`, `-v`, `-w`, …) | refused (fail closed) | n/a |
| unknown subcommands | refused (fail closed) | n/a |
| non-secret resources (`get pods -o yaml`) | n/a | allowed |

## Tests

```
coding-standards/scripts/tests/test-oe-secret-meta.sh
```

104 assertions (all passing) run against a **fixture-driven fake kubectl** on `PATH` —
no cluster access, no real secrets. Coverage includes:

- happy paths for all three subcommands (names / keys / metadata + sizes)
- **19 refused-invocation cases** (every value-emitting flag shape) — each must exit 2
  AND never reach kubectl
- secret-name label validation: every dot-separated label of a dotted secret
  name is checked per DNS-1123 (empty labels, hyphen boundaries, over-long
  labels refused before kubectl)
- **10 adversarial value-emission attempts** (inline `=go-template=`, split-argument,
  semicolon-injection shapes) — each refused, output never contains the
  `FAKE_VALUE_DO_NOT_USE` canary
- oe-kubectl-guard block/allow matrix, including the option-placement regression
  (`-n prod describe secret …` / `--namespace=prod describe secret …` must exit 2)
- oelite-guard Gate G PreToolUse block/allow matrix (full dumps, `.data` selectors,
  base64 decoding, `*-secrets` reads, and safe metadata paths)
- audit-log metadata-only assertion

## CI transcript scanning

The `scan-session-secrets` CI job runs on merge-request and `develop` pipelines.
It scans files supplied in `OELITE_SESSION_TRANSCRIPTS_DIR` and
`OELITE_MR_ARTIFACTS_DIR` for the `FAKE_VALUE_DO_NOT_USE` canary, common
credential shapes, base64-decoded credential content, and high-entropy
token-like strings. The scanner exits non-zero on a finding and reports only
the file and finding category; it never prints matched values.

Fail-closed contract: if either directory variable is unset, or either path is
missing/unavailable at job time, the job exits non-zero (exit 2) — it never
silently passes because a producing job failed to deliver its inputs. **An input
producer (pipeline job or integration) must supply both directories. Until one
is wired into the pipeline, the job is deliberately fail-soft
(`allow_failure: true`): the missing-input failure still runs and is recorded
visibly in the security stage and pipeline UI, but it does not block
merge-request and `develop` pipelines. This is transitional only — flipping the
job back to blocking (removing `allow_failure`) is a tracked requirement of the
change that wires the producer, and the scanner's own fail-closed exit
behavior on missing/invalid inputs is unchanged.** Traversal is fail-closed as well: a directory
that cannot be read aborts the run (exit 2, path reported, details suppressed)
instead of being silently skipped, and a standalone encoded canary is caught —
base64 runs of 16+ characters are decoded and checked, so the 28-character
encoded canary triggers a finding even though it sits below the 32-character
high-entropy token threshold. The job does not crawl the checkout or fetch
artifacts itself; it only reads the two explicitly supplied directories.
Local/manual runs are the same shape:

```
python3 scripts/scan-session-secrets.py <dir-or-file> [<dir-or-file> ...]
```

## Agent policy

1. To inspect a secret's **shape**, use `oe-secret-meta` — never raw kubectl.
2. Before any hand-written kubectl call touching secrets, run `oe-kubectl-guard <args…>`;
   a non-zero exit means **do not run that**.
3. If metadata alone does not answer the question, escalate to a human — do not try to
   work around the guard.
