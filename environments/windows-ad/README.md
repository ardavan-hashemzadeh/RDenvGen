# Windows Active Directory environment

This OpenTofu root creates a new AWS-hosted self-managed AD forest with two Windows Server 2022 domain controllers and two domain-joined member servers. All instances are in private subnets and are administered via Systems Manager Session Manager.

## Operational design

- Two Availability Zones, two private `/24` subnets, and one NAT gateway per zone.
- No public addresses or inbound RDP/WinRM rules.
- AD bootstrap passwords are read from Secrets Manager by narrowly scoped EC2 roles; password values are not Terraform inputs.
- Encrypted 100-GiB gp3 root volumes, VPC Flow Logs, and daily AWS Backup recovery points are configured.
- The VPC, domain controllers, and backup vault use OpenTofu `prevent_destroy` safeguards. The vault is encrypted with a customer-managed KMS key and Vault-Locked (governance by default); flipping `allow_backup_vault_destroy = true` in a reviewed change is the vault-side teardown switch, used together with the manual decommission workflow (see [`docs/getting-started.md`](../../docs/getting-started.md) "Decommissioning").
- A dedicated, low-privilege domain-join account is delegated computer-object creation only in the member-server OU.
- The commit `.terraform.lock.hcl` pins the AWS provider version for reproducible plans (matching the CI pinning discipline).
- This directory's [`ci.env.json`](./ci.env.json) declares the S3 backend, plan/apply roles, and the Terraform variable inputs used by the generic CI/CD workflows.
- See [`docs/getting-started.md`](../../docs/getting-started.md) for role setup, required variables, costs, initialization verification, and decommissioning.

## Important

An OpenTofu apply completing means AWS resources were created; Windows AD bootstrap is asynchronous. Verify domain-controller health, replication, member joins, SSM access, VSS backup components, and recovery points before relying on the environment. The initial bootstrap-secret permissions should be removed after successful verification.
