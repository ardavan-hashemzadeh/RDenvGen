---
title: Getting started
nav_order: 2
permalink: /docs/getting-started/
---
# Getting started

This repository is a generic, multi-environment OpenTofu template. The worked example in [`environments/windows-ad/`](https://github.com/{{ site.repository }}/tree/main/environments/windows-ad) creates a new self-managed Windows AD forest in AWS and is intentionally protected from casual teardown and incurs ongoing charges. Review the [architecture](../architecture/) and [security](../security/) pages first.

If the earlier `aws-networking/${GITHUB_REPOSITORY}.tfstate` backend key was ever used, it remains separate from the newer `<env>/${GITHUB_REPOSITORY}.tfstate` keys. Inventory and explicitly decommission or migrate any resources in that old state before deployment; changing backend keys does not clean up the old resources.

## 1. Prepare AWS state and credentials

Create a dedicated S3 state bucket in the deployment region. Enable versioning, server-side encryption, and S3 Block Public Access. Restrict its state-object and `.tflock` access to the plan/apply roles and state administrators.

Configure GitHub's OIDC provider in AWS with issuer `https://token.actions.githubusercontent.com` and audience `sts.amazonaws.com`.

Create two IAM roles per environment, and reference their ARNs in the environment's `ci.env.json` manifest (see section 5):

- **Plan role:** a read-only role assumed from every context that calls a plan. The OIDC trust must cover the subjects the workflows actually plan from — `repo:OWNER/REPOSITORY:pull_request` (PR plans in `production-plan.yml`), `repo:OWNER/REPOSITORY:ref:refs/heads/main` (apply workflow's plan phase and the manual decommission plan, and the `drift.yml` schedule uses the branch `ref` subject when run from `main`), and the generic `repo:OWNER/REPOSITORY:ref:*` if you run drift manually from other branches. Grant required EC2/VPC/AMI `Describe` operations, `sts:GetCallerIdentity`, state-object read, and state-lock object read/write/delete. Do not grant resource mutation or Secrets Manager value access.
- **Apply role:** trust only `repo:OWNER/REPOSITORY:environment:production`. Grant only the resource operations required by the configuration, access to the repository-specific state and lock objects, and `iam:PassRole` limited to the EC2, Flow Logs, and AWS Backup roles created for that environment.

> **Plan-role trust must match every plan caller.** The plan role is used by the PR workflow (`pull_request` subject), the merge-to-main apply workflow's plan phase and the decommission workflow's destroy plan (branch `ref:refs/heads/main` subject), and the daily drift workflow (schedule/branch). Documenting only `pull_request` (as earlier drafts did) makes drift and apply-time plans fail with `AccessDenied` in a correctly hardened setup. The read-only *scope* of the plan role is what keeps it safe to trust from a schedule; it never grows write permissions.

The apply workflow runs reviewed repository code with production permissions. Protect workflow files and the default branch. The plan role is deliberately separate and cannot change infrastructure.

> The GitHub environment name used to gate applies is the reusable workflow's `github_environment` input, which defaults to `production`. If a caller passes a different name (for example `staging`), that caller should also pass an apply role whose OIDC trust includes `repo:OWNER/REPOSITORY:environment:<that-name>`.

## 2. Create bootstrap secrets (Windows AD example)

In Secrets Manager, create three distinct secrets, each with a plain password as its `SecretString` (not a JSON object):

1. Initial AD `Administrator` password. It also sets the local Administrator password on the first domain controller before forest creation.
2. Directory Services Restore Mode (DSRM) password.
3. Initial `svc-domain-join` account password for joining the two member servers.

Optionally, create a fourth secret whose `SecretString` is the initial password
for the `rd-breakglass` account and pass its ARN as
`lab_breakglass_secret_arn` in `ci.env.json`. The bootstrap also mints the
`lab_pool_size` `labwork-NNN` accounts and writes their random passwords to
Secrets Manager under `lab_pool_secret_prefix/*` (e.g. `lab/windows-ad/checkout/*`)
automatically; you do not create those secrets yourself. Set
`lab_pool_secret_prefix` in `ci.env.json` to `lab/<environment-dir>/checkout`
— it must exactly match the checkout broker's `<env>` (the environment
directory name) so the broker's retrieval key lines up.

Use unique, randomly generated values that satisfy Windows and domain password policy. The values are read by EC2 instance roles during bootstrap. The primary DC role can read all three; the additional DC role can read the first two; member roles can read only the join secret. If you encrypt secrets with a customer-managed KMS key, add narrowly scoped `kms:Decrypt` permissions to the relevant instance roles.

The domain-join account is created in the new forest and is intended only for initial joins. After verifying both servers have joined, disable or rotate that account and revoke bootstrap-secret permissions as described in section 6.

## 3. Prepare the Windows image and network (Windows AD example)

- Choose an approved Windows Server 2022 AMI ID in the deployment region. It must include SSM Agent and the `AWSPowerShell` module used by the bootstrap scripts.
- Select an unused `/16` VPC CIDR that does not overlap with connected or peered networks. The configuration derives two public and two private `/24` subnets from it.
- Choose an FQDN under a DNS domain your organization controls. The input rejects `.local` and limits the derived NetBIOS name to 15 characters.
- This creates a new, isolated forest. It does not configure on-premises DNS, VPN, trust, or Route 53 integration.

The private subnets use one NAT gateway per Availability Zone for outbound updates and AWS API access. These gateways, four Windows instances, EBS, Flow Logs, and backups have recurring costs. Review pricing and account quotas before applying.

## 4. Configure GitHub

Create a GitHub Actions environment named `production` and restrict deployment branches to `main`. Add required reviewers if a post-merge approval gate is desired; omit that gate if a merge should immediately apply. Required reviewers review the **plan** the apply job was gated on: since the reusable apply workflow plans first, uploads the plan, and only the apply step waits on the environment, reviewers approve an actual plan of the merged commit rather than rubber-stamping the merge.

Set these **repository variables** as fallback conveniences. Prefer filling each environment's `ci.env.json` (section 5); the reusable workflow honors these values when the manifest omits `region` or `bucket`.

| Variable | Value |
| --- | --- |
| `AWS_REGION` | AWS deployment and state-bucket region |
| `TOFU_STATE_BUCKET` | Name of the pre-created S3 state bucket |

The plan/apply roles, backend key, and Terraform variable inputs for each environment are declared in that environment's `ci.env.json`. Secret *values* are never committed; only Secrets Manager ARNs are supplied as Terraform variables and read at runtime by instance roles.

## 5. The per-environment manifest

Each managed environment root must contain a `ci.env.json` manifest. The workflows discover these automatically (see [`templates/environment/ci.env.json.example`](https://github.com/{{ site.repository }}/tree/main/templates/environment) and [README.md](https://github.com/{{ site.repository }})). A minimal manifest looks like:

```json
{
  "name": "my-environment",
  "description": "What this environment provisions.",
  "backend": {
    "bucket": "my-state-bucket",
    "region": "us-east-1",
    "key": "my-environment/${repository}.tfstate",
    "encrypt": true,
    "use_lockfile": true
  },
  "roles": {
    "plan": "arn:aws:iam::000000000000:role/plan",
    "apply": "arn:aws:iam::000000000000:role/apply"
  },
  "variables": {
    "aws_region": "us-east-1"
  }
}
```

- `backend.key` uses the literal token `${repository}` (shown escaped above), which the workflow substitutes with `owner/repo`. Use a value unique to the environment (e.g. `my-environment/${repository}.tfstate`) so distinct environments never share a state object.
- `backend.encrypt` and `backend.use_lockfile` configure S3 server-side encryption and the backend lockfile respectively. Both default to `true` when omitted; set them to `false` only if you have a specific reason.
- `roles.plan` and `roles.apply` hold the IAM role ARNs assumed for planning and applying that environment. `plan` must be a read-only role; `apply` grants write permissions and is gated behind the GitHub environment named by the workflow's `github_environment` input (default `production`).
- `variables` maps each OpenTofu variable to its value. Because GitHub cannot index repository variables dynamically by a matrix value, non-secret deployment values live here directly alongside the environment. Only ever put non-secret values here (region, AMI ID, CIDR, Secrets Manager ARNs). Never put password values.
- The workflows refuse to run a plan or apply against a placeholder manifest value such as `<STATE_BUCKET>` or `<PLAN_ROLE_ARN>`; fill every `backend.*` and `roles.*` field with a real value before the first run.
- Optional `AWS_REGION` / `TOFU_STATE_BUCKET` repository variables are honored as fallbacks in the reusable workflow if the manifest omits `region` or `bucket`, but prefer filling the manifest.

For the Windows AD example, `environment_root` is `windows-ad`. Its manifest (`environments/windows-ad/ci.env.json`) is provisioned with the region, state bucket, backend key, plan/apply role ARNs, and the AD-specific variable inputs described in sections 2 and 3.

## 6. Deploy and verify

1. Open a pull request changing `environments/`. Formatting and validation run for every managed environment; the AWS-backed plan runs only for branches in this repository. Fork pull requests do not receive AWS credentials. When a plan contains changes, it is commented on the pull request.
2. Review and merge to `main`. The apply workflow plans and applies every managed environment; each environment plans first, uploads the plan artifact, and (if the `production` environment has required reviewers) waits for approval before the apply job applies that exact plan.
3. For the AD example, Windows bootstrap continues after EC2 resources are created. Use Systems Manager to verify that all four instances are online, the first two are healthy domain controllers with replication, and both member servers joined into the expected OU. Check `C:\ProgramData\OpenTofu\` bootstrap logs.
4. Configure Session Manager session logging to the organization's approved CloudWatch Logs or S3 destination. Verify VSS component installation and successful AWS Backup recovery points. Test the organization's AD recovery procedures.
5. Verify the **identity-isolation layer**: confirm the lab forest has no trust/sync/federation path to the corporate directory, that the auto-generated lab-user pool is present, that break-glass access is scoped separately, and that a checkout of a lab account records the requesting human (see the identity section in [architecture](./architecture.md) and [security](./security.md)).
6. After successful verification, change `enable_bootstrap_secret_access` to `false` in `environments/windows-ad/variables.tf` and merge the change. This removes EC2 IAM permissions to read bootstrap secrets. Disable or rotate the join account separately.

## Local checks

With OpenTofu installed:

```powershell
Set-Location environments/windows-ad
tofu init -backend=false
tofu fmt -check
tofu validate
```

Supply the required variables locally through a secured `*.tfvars` file that is never committed, or `TF_VAR_*` environment variables. Do not put password values in Terraform variables.

> **Validation without a backend is type/syntax-only.** `tofu init -backend=false`
> and `tofu validate` check configuration syntax and type correctness, but they
> never resolve live backend state or reach AWS — so they cannot catch
> `ci.env.json`/backend misconfigurations, IAM policy issues, or environment
> differences. Those are caught by the pull-request **plan** (which runs with
> the environment's real backend and plan role) and by the drift plan. Treat a
> passing local `validate` as "syntax and types are sound", not "this will
> apply cleanly".

## Drift detection

[`.github/workflows/drift.yml`](https://github.com/{{ site.repository }}/blob/main/.github/workflows/drift.yml) runs a plan-only check for every managed environment daily (06:00 UTC, and on manual dispatch). If a plan detects changes — for example resources changed outside OpenTofu, or an environment edited out-of-band — it opens or updates an `Infrastructure drift: <environment>` issue with the plan output. When the drift is resolved, the next clean plan **auto-closes the issue** with a "resolved" comment (see `reusable-plan.yml` "Reconcile drift issue"); the next drifted plan recreates it. Drift planning assumes the same plan role that PR plans use — make sure that role's trust includes the branch/schedule subject the drift workflow runs from (see section 1) — and never applies changes.

## Decommissioning

There is no destroy workflow. Decommissioning is a separate, reviewed change: retain a valid OpenTofu configuration and the S3 backend until resources are removed, explicitly review the VPC/domain-controller/backup-vault deletion safeguards, and make a backup-retention decision first. Terraform state and retained AWS Backup recovery points must not be discarded as part of routine source cleanup.

### Manual, review-gated teardown (`.github/workflows/decommission.yml`)

A manual **decommission workflow** provides the platform's "retire" path without relaxing the no-accidental-destroy policy:

1. `workflow_dispatch` requires typing the environment root name twice (input + confirmation) and targets only environments that still exist in the repo with a `ci.env.json`.
2. The plan job runs `tofu plan -destroy -out=tfplan` (the reusable `terraform-run` action, `plan_flags: -destroy`) with the environment's **plan** role, and uploads the destroy plan artifact.
3. The apply job is gated on the GitHub environment (default `production` — same gate as normal applies) and requires `id-token` under that environment. Reviewers approve the **destroy plan** before it is applied.
4. On approval, the apply job applies that exact plan with `tofu apply <plan-file>` under the **apply** role.
5. Guardrails stay in place: `prevent_destroy` on the VPC, domain controllers, and backup vault is **not** removed by the workflow. Because a `-destroy` plan errors at **plan** time when `prevent_destroy` is set on any still-configured resource, the operator must first merge a reviewed change that removes the guard — for the vault, set `allow_backup_vault_destroy = true` and remove the `prevent_destroy` line in `operations.tf` in the same change. Only then does the destroy plan succeed and reach the approval gate. The workflow prints these instructions in its post-teardown summary.
6. After a successful destroy, **remove the environment directory** from the repository (it is no longer managed) and archive or discard the S3 state object deliberately.

> **Backup-vault teardown ordering (G1).** The vault lock and `prevent_destroy` are independent guards, and both must be respected in order:
> 1. A governance-mode vault lock can be unlocked by an IAM principal with `backup:PutBackupVaultLockConfiguration`; a compliance-mode lock can only be removed during its cooling-off window (`backup_vault_lock_changeable_days`, minimum 3) or after all recovery points expire.
> 2. `aws_backup_vault_lock_configuration` must be removed/unlocked before the vault can be deleted; a locked vault with recovery points refuses every delete path.
> 3. Only then set `allow_backup_vault_destroy = true` (forces recovery-point deletion — **in governance mode; a hardened compliance lock still refuses to delete recovery points**, so decommission must wait for retention expiry) **and** remove the `prevent_destroy` lifecycle line, in one reviewed change — and run the decommission workflow.
> Keep `backup_vault_lock_mode = "governance"` (the default) unless you accept that a compliance lock makes teardown wait for retention expiry.
