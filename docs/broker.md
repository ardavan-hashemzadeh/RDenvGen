---
title: Lab identity checkout broker
nav_order: 4
permalink: /docs/broker/
---
# Lab identity checkout broker

RDenvGen labs are treated as risky by default. No corporate identity ever
appears inside a lab; users work as randomized, lab-local accounts. This page
describes the **checkout broker** — the component that converts a corporate
identity into a short-lived, unattributable lab identity, and back. It is the
*only* bridge between the corporate directory and the lab, so most of its
design is about keeping that bridge narrow.

> **Status: Lean v1 built.** This document is the contract. The `windows-ad`
> example now creates the lab account pool in its isolated forest —
> `lab_pool_size` randomized `labwork-NNN` accounts with passwords written to
> Secrets Manager at `lab_pool_secret_prefix/<account>`
> (`lab/<environment-dir>/checkout/<account>`), plus an optional separate
> break-glass account — and the broker machinery (`lab-registry` composite
> action and the `lab-checkout` / `lab-reclaim` workflows) is implemented.
>
> **Naming invariant (no drift allowed).** The broker's `<env>` is the
> environment **directory** name (e.g. `windows-ad`), and the secret prefix
> `lab/<env>/checkout` MUST be set as `lab_pool_secret_prefix` in the
> environment's `ci.env.json` (used by the bootstrap to mint and by the IAM
> policy to scope). If these ever diverge, the broker cannot retrieve the pool
> credential.
>
> **Declared boundary (intentional gap).** The bootstrap mints; the broker
> mediates. The broker never re-mints a password and never deletes the
> bootstrap-minted pool credential — doing so would destroy the only
> AD-valid password for the account. On reclaim the broker frees the pool
> slot and records `rotation_gap: pending`; **AD-side password rotation for a
> reclaimed account is a deliberate, operator / rotation-lambda
> responsibility**, and environment teardown is the ultimate rotation.
> The per-environment allowlist is **fail-closed**: each managed environment
> needs a key in the repository variable `LAB_BROKER_ALLOWLIST` (a JSON map,
> e.g. `{"windows-ad": "alice,bob", "canary-1": "*"}`). A missing key, an
> empty value, or a malformed map **denies all checkouts**; an explicit `*`
> opens the environment to everyone. Keys are the environment **directory**
> names, so hyphenated names (e.g. `windows-ad`) work naturally — no
> underscore normalization needed.
> Remaining for a full production deployment: provision the AWS-side
> variables listed in [Deployment](#lean-v1-deployment) and wire the
> documented AD-rotation seam.

## Goals and non-goals

**Goals**

- Corporate users get dependable, explainable access to labs — *checked out*,
  not "here are the co-admin credentials."
- Every checkout is attributable to a human **without** placing that human's
  corporate identity inside the risky environment.
- Credentials are short-lived, single-use, and destroyed with teardown.
- Authorization is policy-based per environment, not "whoever has the doc."

**Non-goals**

- No power-user/co-admin labs. The broker intentionally does *not* hand out
  domain-admin or platform-admin identities.
- No cross-environment portability of lab accounts. An identity in lab A says
  nothing about lab B.
- No replacement for the platform's own plan/apply identity chain — that stays
  strictly separate.

## Boundaries

```
        CORPORATE SIDE                        LAB SIDE
┌───────────────────────────┐     broker     ┌──────────────────────────────┐
│ GitHub SSO / OIDC         │  (only bridge) │ isolated forest per env       │
│ GitHub org/team allowlist │ ─────────────▶ │ lab account pool (labwork-*)  │
│ approval policy           │                │ break-glass account (scoped)  │
│ audit ledger (S3)         │                │ SSM-only administration       │
└───────────────────────────┘                └──────────────────────────────┘
                          ┌──────────────────────────────┐
                          │ Secrets Manager: one pool    │
                          │ credential per lab account,  │
                          │ minted by the environment    │
                          │ bootstrap (never by broker); │
                          │ lease metadata as tags,      │
                          │ destroyed with the env       │
                          └──────────────────────────────┘
```

The broker:

- reads corporate identity and policy only to **authorize** and **attribute**;
- touches lab-side machinery only through **scoped, least-privilege IAM**;
- never reads the apply roles, never reaches into lab workloads, and never
  stores corporate credentials.

## Responsibilities

1. **Authenticate.** Confirm who is asking, via the platform's existing
   GitHub OIDC/SSO. No stored credentials.
2. **Authorize.** Check the requester against the environment's allowlist and
   any approval rule. Denials are audited.
3. **Allocate.** Claim an available pool account for the environment
   **atomically** so two users never hold the same lab identity concurrently.
   The claim is an optimistic compare-and-swap on the S3 registry object (see
   [Claim / release protocol](#claim--release-protocol)).
4. **Retrieve and deliver.** Fetch the **existing bootstrap-minted pool
   credential** at `lab/<env>/checkout/<account>`, bind lease metadata
   (requester, expiry, lease id) to it, and deliver the value **once** to the
   requester (Lean v1: the workflow run summary with `::add-mask::`). The
   broker never generates or overwrites lab passwords — the environment
   bootstrap is the single source of truth for pool credentials.
5. **Reclaim.** On expiry, manual return, or teardown: free the pool slot and
   record `rotation_gap: pending` so the AD-side rotation responsibility is
   explicit and auditable. AD-side password rotation / account deactivation is
   owned by the environment operator or a rotation lambda — never silently
   skipped. Everything is audited.

## State model

One lease row per checkout, held in a **registry outside the lab** (the Lean v1
uses S3; a future serverless version uses DynamoDB). No row is ever deleted
without an audit record.

| field | example | notes |
| --- | --- | --- |
| `lease_id` | `7a2f…` | primary key |
| `environment` | `labs/canary-7` | the lab root |
| `lab_account` | `labwork-047` | pool identity |
| `corporate_ref` | opaque pointer | attribution, kept outside the lab |
| `status` | `available / checked_out / expired / revoked / freed` | drives reclaim |
| `issued_at` / `expires_at` | timestamps | drives the expiry sweep |
| `credential_key` | Secrets Manager key | bootstrap-minted pool credential (never re-minted by broker) |
| requester's active leases | at most 1 per env | single-lease-per-user rule enforced by allocate |

Invariant: `checked_out → freed` **must** free the pool slot and flag the
AD-side rotation as pending — never just drop the row. The rotation itself is
operator/lambda-owned (a declared boundary, not an accident).

## Claim / release protocol

Claims and releases for the same environment are serialized (the Lean v1 uses a
per-environment concurrency group, matching the plan/apply workflows), and the
allocate step is additionally an **atomic optimistic compare-and-swap**, so
correctness does not depend on the concurrency group alone. The registry
object carries a `version` field holding the S3 `ETag` of the previous object;
the claim uploads with `If-Match` on that ETag. A `412 Precondition Failed`
means another writer won the race: the registry is re-read and the claim
retried, succeeding only if the slot is `available` and the requester holds no
other lease in that environment (single-lease-per-user) — otherwise "lease
already held" or "pool exhausted." Plain S3 puts are last-write-wins, so
without this precondition a read-modify-write could hand the *same account* to
two near-simultaneous checkout runs (see [Failure modes](#failure-modes)).
A manual `release` (`free`) surrenders *all* of that requester's leases in the
environment.

> **Scope of the atomic guarantee.** The optimistic CAS covers the **allocate**
> path, which is the only one that can hand the same account to two users
> (the "two users, one account" invariant). `free`, `expire`, and `reclaim`
> remain plain read-modify-write puts and rely on the per-environment
> concurrency group for serialization: a `free` racing an `allocate` on a
> *different* ref (which bypasses the group) can drop a slot update, but the
> worst case is a slot briefly showing stale lease metadata, never two users
> holding the same credential. A stricter deployment can move the registry to
> DynamoDB (Option B) for full row-level atomicity.

## Deployment options

### A. GitHub Actions–native (Lean v1 — recommended to start)

A checked-in **`lab-checkout`** workflow (manual dispatch) acts as the front
door and a **`lab-reclaim`** workflow (scheduled) does the sweeping:

- Front door: `workflow_dispatch` with inputs `environment`, `requester`
  (must match the actor), `action` (`checkout` / `release` / `status`), and an
  optional `lease_minutes`.
- Identity: the triggering user's GitHub identity *is* the corporate identity.
- Authorization: a repository variable allowlist per environment, checked by a
  composite action.
- Allocation: an S3 registry object per environment, claimed conditionally.
- Delivery: the broker tags the bootstrap-minted pool credential at
  `lab/<env>/checkout/<account>` (never re-minted) and fetches its value for a
  one-time, log-masked delivery in the workflow run summary — the requester's
  GitHub identity has no AWS role to read the secret directly. Audit line
  to an append-only S3 log.
- Reclaim: scheduled job that expires leases, frees slots, and flags the
  AD-side rotation as pending (operator-owned — a declared boundary).

*Pros:* zero new compute, reuses RDenvGen's existing OIDC/least-privilege
machinery, matches the repo's composite-action idioms. *Cons:* no session UX,
lease expiry is a scheduled sweep rather than an event.

### B. Serverless broker (future)

The same logic behind a thin **Lambda + API Gateway + small portal**:

- A "Request lab seat" page SSOs with corporate identity.
- Core: one Lambda + one DynamoDB leases table + Secrets Manager + an
  EventBridge timer for expiry.
- Comfortable at hundreds of users × dozens of envs, with a precise, event-
  driven lease model.

The Lean v1's seams (authz check, allocate, retrieve/deliver, audit, reclaim)
are identical between A and B — only the front door changes.

### Lean v1 deployment (what the operator provisions)

The workflows reference environment variables the operator must set once on
the repository or environment:

| Variable | Purpose |
| --- | --- |
| `LAB_BROKER_ROLE_ARN` | IAM role the checkout/reclaim workflows assume via OIDC (see permissions below) |
| `LAB_REGISTRY_BUCKET` | S3 bucket for `lab-registry/<env>.json` + `lab-audit/` logs |
| `AWS_REGION` | Region for Secrets Manager and S3 |
| `LAB_BROKER_ALLOWLIST` | **Required.** JSON map of environment directory name → comma-separated GitHub logins (or `*` for everyone), e.g. `{"windows-ad": "alice,bob", "canary-1": "*"}`. **Fail-closed**: a missing key, empty value, or malformed map denies all checkouts. Keys are directory names, so hyphenated environments (`windows-ad`) work directly. Repository variable. |

The broker role needs, scoped narrowly:

- `s3:GetObject`/`s3:PutObject` on `lab-registry/*` and `s3:PutObject` on
  `lab-audit/*` (append-only — use a bucket policy or separate paths; never
  `s3:DeleteObject` on the audit prefix). A copy-pasteable hardening snippet
  for the audit prefix:

  ```json
  {
    "Version": "2012-10-17",
    "Statement": [
      {
        "Effect": "Allow",
        "Action": ["s3:PutObject"],
        "Resource": "arn:aws:s3:::REPLACE_BUCKET/lab-audit/*"
      },
      {
        "Effect": "Deny",
        "Action": ["s3:DeleteObject", "s3:DeleteObjectVersion", "s3:AbortMultipartUpload"],
        "Resource": "arn:aws:s3:::REPLACE_BUCKET/lab-audit/*",
        "Principal": "*"
      },
      {
        "Effect": "Allow",
        "Action": ["s3:GetObject"],
        "Resource": "arn:aws:s3:::REPLACE_BUCKET/lab-registry/*"
      }
    ]
  }
  ```

  Note: the `Deny` covers **destructive** actions only — it deliberately does
  not deny `s3:PutObject`, because audit appends *are* `PutObject` calls to
  new keys (each run writes `lab-audit/<env>/<run>.json`). An explicit Deny on
  `s3:PutObject` would override the Allow and break the audit write entirely.

  The ledger integrity (append-only, no deletes) is enforced by this policy,
  not by code — document it and review it with the broker role.
- `secretsmanager:GetSecretValue` (and `TagResource`/`UntagResource`) on
  `lab/<env>/checkout/*` — the broker reads and tags the bootstrap-minted pool
  credential for lease metadata; it never creates, updates, or deletes it.
- StsAssumeRole/via the OIDC subject for the workflow only — the same
  discipline as the plan/apply roles.

Seed the pool once per environment (the action's `seed` command) with the
number of concurrent lab seats you intend to support; the pool maps to lab
accounts the environment's bootstrap will create in its isolated forest.

### Known trade-off: credentials in the run summary (Lean v1)

The Lean v1 delivers the one-time credential in the workflow run summary
(`::add-mask::`-masked but visible to anyone with read access to the
repository's Actions runs). This is the documented delivery mechanism for
users who have no AWS role, but it is a real exposure: *everyone with repo
read can see every checkout's credential in the run summary*. For a stricter
deployment, restrict read access to the repository or replace delivery with a
one-time-retrieval URL (Option B: a signed short-lived URL or a
`GetSecretValue` grant to the requester's identity).

## Trust boundary

- The broker's power is scoped to read/tag *lab* pool credentials, free *pool*
  slots, and write *audit* rows. It cannot read the corporate directory
  beyond authentication, touch the apply roles, or reach lab workloads.
- The broker's own identity is a **least-privilege IAM role** — the same
  discipline as the plan/apply roles, applied to credentials.
- The **audit ledger is outside the lab**, append-only, and separate — a
  compromised lab cannot forge or erase attribution.
- **Break-glass stays independent** of the broker; if the broker is down,
  operators still have a non-broker-mediated escalation path.

## Failure modes

| mode | mitigation |
| --- | --- |
| Broker down at checkout | stateless broker (state lives in the registry); users get "try later"; break-glass unaffected |
| Lease expires mid-session | policy: hard-expire (free slot + flag `rotation_gap: pending` for the operator) vs. grace; detection labs may prefer flagged grace. AD rotation is operator/lambda-owned by design |
| Two users, one account | atomic conditional claim (ETag `If-Match` compare-and-swap on the registry object, with 412 retry); loser sees "pool exhausted" |
| Pool exhaustion | size the pool up (bootstrap owns accounts), or graduate to JIT pool growth (bootstrap creates accounts on demand) |

## Security interplay

- Secrets Manager holds the bootstrap-minted lab credentials; state and user
  data hold only ARNs, never values.
- Lab credentials are static per environment and die with it — teardown is the
  rotation.
- The broker never uses a lab identity, and lab identities never reach the
  platform boundary. See also [architecture](./architecture.md) and
  [security](./security.md).
