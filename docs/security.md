---
title: Security
nav_order: 3
permalink: /docs/security/
---
# Security

- Use GitHub OIDC and separate least-privilege AWS plan and apply roles; do not store long-lived AWS access keys in GitHub.
- Restrict the apply role to the GitHub environment subject for the environment name used by the workflow (default `production`, from the `github_environment` input). The plan role is read-only and is trusted from every subject the workflows plan from: the repository's pull-request subject, the default-branch ref subject (apply-plan phase, drift schedule, decommission destroy plan), and `ref:*` if drift is dispatched from other branches. See [getting-started](./getting-started.md) §1 for the exact subject list.
- The plan and apply workflows pin third-party actions and runners to fixed commits; review `.github/workflows/` and `.github/actions/` changes before merging.
- The plan job runs pull-request-controlled configuration. Its AWS role must not create, modify, or delete environment resources; allow only necessary Describe calls and state/lock access.
- The production role needs infrastructure permissions and tightly scoped `iam:PassRole` for the environment's instance, flow-log, and backup roles.
- Apply plans are produced before the apply job is gated: the apply workflow plans, uploads the plan artifact, and only the apply job waits on the GitHub environment. With required reviewers on the environment, reviewers approve the actual plan that will be applied.
- Keep password values in Secrets Manager. The plan role can read Terraform state, so never put secret values in Terraform inputs or state.
- The workflows refuse placeholder manifests: `ci.env.json` values that still contain `<...>` markers fail at plan time rather than being applied silently.
- The initial EC2 roles can retrieve bootstrap secrets. Revoke that access after successful initialization by setting `enable_bootstrap_secret_access = false` and applying the reviewed change.
- Member servers have no public IP or inbound rule. Do not add public RDP; administer them through Session Manager and tightly controlled IAM.
- Keep the S3 state bucket private, encrypted, versioned, and accessible only to the workflow roles and state administrators.
- VPC Flow Logs and daily AWS Backup are configured, but neither replaces centralized alerting, tested AD forest recovery, or an organization's retention policy.
- No automatic destroy workflow is provided, but teardown is achievable and review-gated: the manual `decommission.yml` workflow plans `-destroy` and only applies after GitHub-environment approval. OpenTofu deletion protection on the VPC, domain controllers, and backup vault requires an explicit reviewed decommission change (e.g. `allow_backup_vault_destroy = true` on the vault).

## Lab identity isolation

These labs are risky by design, so user identities must never cross from the corporate directory into the environment:

- **No corporate identities in labs.** Lab users authenticate to the environment's own isolated forest only. There is no trust, sync, or federation back to the corporate IdP; lab accounts hold no corporate linkage by construction.
- **Auto-generated lab users.** A randomized, lab-local account pool is minted per environment, so no individual's corporate identity is exposed even if a lab credential is compromised.
- **Break-glass access stays separate.** The administrative escalation path is distinct from the lab-user pool and from RDenvGen's own platform identity; operators never use lab identities.
- **Static-per-environment credentials.** Lab passwords are random at provision and live for the environment's lifetime, then are destroyed with it — teardown is the rotation. Recreate the environment to re-roll everything.
- **Logged checkout.** A checkout of a lab account is recorded against the requesting human (audit trail) without embedding that human's corporate identity in the lab.
- **Secrets through Secrets Manager only.** Deliver lab credentials via secrets; Terraform state and user data contain ARNs, never values. Destroy the environment's secrets at teardown.

Review current AWS, Microsoft, and organizational security guidance before production use. RDenvGen is infrastructure code and an identity-isolation pattern, not a complete managed AD operations service.
