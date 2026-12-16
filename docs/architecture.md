---
title: Architecture
nav_order: 1
permalink: /docs/architecture/
---
# Architecture

## Environment

`environments/windows-ad` provisions a new, self-managed AD forest:

- One VPC divided into two public subnets used only by NAT gateways and two private subnets.
- One NAT gateway per Availability Zone for outbound Windows updates and AWS API access. NAT gateways are billable.
- Two Windows Server 2022 domain controllers with static private addresses, one per Availability Zone.
- Two private member servers, one per Availability Zone, joined to the new forest.
- Security groups with no public ingress. Member-to-DC rules are limited to AD ports; DC-to-DC replication is restricted to the DC security group.
- SSM instance roles and SSM Agent for private administration. No key pairs or public RDP rules are configured.
- Encrypted EBS root volumes, VPC Flow Logs, and daily AWS Backup recovery points.

The forest DNS name is a required input and must be in a DNS domain controlled by the organization. The configuration creates a new forest; it does not establish a trust or connect to on-premises networks.

## Lab identity isolation

RDenvGen runs labs that are treated as risky by default, so the humans working inside them never use corporate identities. Each environment has its own **isolated identity domain** — a fresh forest that has no trust, sync, or federation path back to the corporate directory. Even the email/DNS namespaces are independent; nothing in the lab can resolve or authenticate against the organization's identity provider.

Identities inside a lab come in two tiers:

- **Auto-generated lab users** — RDenvGen mints a pool of randomized, lab-local accounts at provision time (`lab_pool_size` accounts named `labwork-NNN`, each with a random password written to Secrets Manager). They exist only inside that environment's domain and hold no corporate linkage by construction. Suitable for realistic day-to-day work that mirrors real user behavior without exposing a single corporate identity.
- **Break-glass access** — a separate, tightly-scoped administrative path for platform operators and emergencies, kept apart from both the lab-user pool and the platform's SSM identity.

No RDenvGen operator or platform automation ever uses a lab identity; the platform boundary is kept clean of the risky environments it produces. All delivery of lab credentials happens through Secrets Manager, and Terraform state/user data contain only secret ARNs, never password values.

## Bootstrap and secrets

Windows user data installs AD DS, promotes the first controller, promotes the second controller, creates a member-server OU and a limited domain-join account, and joins the two member servers. Bootstrap scripts retrieve three password values from Secrets Manager at runtime. Terraform state and user data contain only secret ARNs, not password values.

The initial EC2 role policies that permit bootstrap-secret retrieval are enabled by default so the machines can initialize. After verifying the forest and member joins, set `enable_bootstrap_secret_access` to `false` in `variables.tf` and merge the change to revoke those permissions. Re-enable them only for a reviewed recovery or replacement procedure.

## Lab account pool

The primary domain controller bootstrap creates the randomized, lab-local user
pool: a dedicated `Lab Users` OU, `lab_pool_size` accounts named `labwork-NNN`
with random passwords written back to Secrets Manager under
`lab_pool_secret_prefix/<account>` (`lab/<environment-dir>/checkout/<account>`,
matching the checkout broker's credential keys), and — when
`lab_breakglass_secret_arn` is set — a separate `rd-breakglass` account in a
`Lab Break-Glass` group, scoped apart from the pool and never brokered. See
[the broker](./broker.md) for the lifecycle. The primary DC's bootstrap IAM
policy includes the scoped `CreateSecret` / `PutSecretValue` on
`lab_pool_secret_prefix/*` and is revoked together with the other bootstrap
secrets.

EC2 creation completing does not mean Windows bootstrap is complete. Verify SSM connectivity, AD replication, member joins, backups, and the bootstrap logs before treating the environment as operational.

## Delivery

The [`list-environments`](https://github.com/{{ site.repository }}/tree/main/.github/actions/list-environments) composite action discovers every directory under `environments/` that carries a `ci.env.json` manifest. Both the plan and apply workflows use that list as a job matrix, so a new environment is picked up automatically without editing workflows.

Pull requests run local formatting and validation for every managed environment. Same-repository pull requests use a per-environment plan role with state-read and state-lock access only; fork PRs do not receive AWS credentials. Merging a change to `main` runs a fresh plan and apply for every managed environment using the `production` GitHub environment and each environment's apply role.

Each environment uses an S3 backend key declared in its `ci.env.json` and native state locking. The reusable workflow serializes planning and applying per environment with a per-environment concurrency group, and OpenTofu's S3 lock protects other operations against the same state.

## Production operational requirements

This configuration is intentionally not a one-click replacement for an organization's AD operations. Before deployment, review DNS ownership and resolution, CIDR overlap, AWS quotas, Windows AMI approval, IAM boundaries, domain policies, LDAP security, monitoring/alerting, backup recovery and forest recovery procedures, patching, password rotation, and regional recovery. In particular, test restore procedures before relying on EC2 backups for domain-controller recovery.

The VPC, domain controllers, and backup vault have OpenTofu deletion protection. Decommissioning requires an explicit reviewed change to those safeguards and a separate data-retention/recovery decision. Teardown runs through the manual, approval-gated `decommission.yml` workflow (typed confirmation, a posted `-destroy` plan, and GitHub-environment approval before apply).
