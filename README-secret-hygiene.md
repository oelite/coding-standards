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
- Namespace/secret names are validated against DNS-1123 before any kubectl call.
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

96 assertions (all passing) run against a **fixture-driven fake kubectl** on `PATH` —
no cluster access, no real secrets. Coverage includes:

- happy paths for all three subcommands (names / keys / metadata + sizes)
- **19 refused-invocation cases** (every value-emitting flag shape) — each must exit 2
  AND never reach kubectl
- **10 adversarial value-emission attempts** (inline `=go-template=`, split-argument,
  semicolon-injection shapes) — each refused, output never contains the
  `FAKE_VALUE_DO_NOT_USE` canary
- oe-kubectl-guard block/allow matrix, including the option-placement regression
  (`-n prod describe secret …` / `--namespace=prod describe secret …` must exit 2)
- oelite-guard Gate G PreToolUse block/allow matrix (full dumps, `.data` selectors,
  base64 decoding, `*-secrets` reads, and safe metadata paths)
- audit-log metadata-only assertion

## Agent policy

1. To inspect a secret's **shape**, use `oe-secret-meta` — never raw kubectl.
2. Before any hand-written kubectl call touching secrets, run `oe-kubectl-guard <args…>`;
   a non-zero exit means **do not run that**.
3. If metadata alone does not answer the question, escalate to a human — do not try to
   work around the guard.
