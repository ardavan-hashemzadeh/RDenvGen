variable "aws_region" {
  description = "AWS region for the production Windows AD environment."
  type        = string

  validation {
    condition     = length(var.aws_region) > 0
    error_message = "Set aws_region to a non-empty AWS region."
  }
}

variable "domain_dns_name" {
  description = "DNS name for a new AD forest, using a domain controlled by your organization."
  type        = string

  validation {
    condition = (
      can(regex("^[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?(\\.[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?)+$", var.domain_dns_name)) &&
      can(regex("^[A-Za-z][A-Za-z0-9-]{0,14}$", split(".", var.domain_dns_name)[0])) &&
      !endswith(lower(var.domain_dns_name), ".local")
    )
    error_message = "Use an FQDN in a DNS domain you control (not .local); its first label must be at most 15 characters."
  }
}

variable "domain_admin_secret_arn" {
  description = "Secrets Manager ARN whose SecretString is the initial AD Administrator password."
  type        = string
}

variable "dsrm_password_secret_arn" {
  description = "Secrets Manager ARN whose SecretString is the Directory Services Restore Mode password."
  type        = string
}

variable "domain_join_secret_arn" {
  description = "Secrets Manager ARN whose SecretString is the initial svc-domain-join password."
  type        = string
}

variable "enable_bootstrap_secret_access" {
  description = "Temporarily permit EC2 bootstrap roles to retrieve initial AD credentials."
  type        = bool
  default     = true
}

variable "windows_ami_id" {
  description = "Approved Windows Server 2022 AMI ID for this AWS region; the image must include AWS Tools for PowerShell and SSM Agent."
  type        = string

  validation {
    condition     = can(regex("^ami-[0-9a-f]+$", var.windows_ami_id))
    error_message = "Set windows_ami_id to an approved AMI ID in the selected AWS region."
  }
}

variable "vpc_cidr" {
  description = "Non-overlapping IPv4 range for the isolated AD VPC."
  type        = string
  default     = "10.42.0.0/16"

  validation {
    condition = (
      can(cidrnetmask(var.vpc_cidr)) &&
      endswith(var.vpc_cidr, "/16") &&
      try(cidrhost(var.vpc_cidr, 0) == split("/", var.vpc_cidr)[0], false)
    )
    error_message = "vpc_cidr must be a valid IPv4 /16 range to fit the environment subnets."
  }
}

variable "instance_type" {
  description = "EC2 instance type used for domain controllers and member servers."
  type        = string
  default     = "m6i.large"
}

variable "environment_name" {
  description = "Name prefix applied to environment resources."
  type        = string
  default     = "windows-ad-production"
}

variable "member_ou_name" {
  description = "Organizational unit in which the member servers are joined."
  type        = string
  default     = "Member Servers"

  validation {
    condition     = can(regex("^[A-Za-z0-9][A-Za-z0-9 -]{0,62}[A-Za-z0-9]$|^[A-Za-z0-9]$", var.member_ou_name))
    error_message = "member_ou_name may contain letters, numbers, spaces, and hyphens."
  }
}

variable "lab_users_ou_name" {
  description = "Organizational unit in which the randomized lab-account pool is created."
  type        = string
  default     = "Lab Users"

  validation {
    condition     = can(regex("^[A-Za-z0-9][A-Za-z0-9 -]{0,62}[A-Za-z0-9]$|^[A-Za-z0-9]$", var.lab_users_ou_name))
    error_message = "lab_users_ou_name may contain letters, numbers, spaces, and hyphens."
  }
}

variable "lab_pool_size" {
  description = "Number of randomized, lab-local user accounts the primary domain controller bootstrap creates in the lab-users OU. Each account gets a random password written to Secrets Manager under lab_pool_secret_prefix, matching the checkout broker's credential keys."
  type        = number
  default     = 5

  validation {
    condition     = var.lab_pool_size >= 0 && var.lab_pool_size <= 50
    error_message = "lab_pool_size must be between 0 and 50."
  }
}

variable "lab_pool_secret_prefix" {
  description = "Secrets Manager name prefix for lab-account pool credentials. MUST equal the checkout broker's <env>, which is the environment directory name (e.g. lab/windows-ad/checkout). The bootstrap writes lab/<env-dir>/checkout/<account> here and the broker reads/tags the same key. Changing this after provisioning orphans the pool secrets."
  type        = string

  validation {
    condition     = can(regex("^lab/[A-Za-z0-9_-]+/checkout$", var.lab_pool_secret_prefix))
    error_message = "lab_pool_secret_prefix must look like lab/<environment-dir>/checkout (the broker's <env> is the environment directory name, e.g. lab/windows-ad/checkout)."
  }
}

variable "lab_breakglass_secret_arn" {
  description = "Optional Secrets Manager ARN whose SecretString is the initial password for a separate, tightly-scoped break-glass account (rd-breakglass) created in the lab-users OU. Omit to skip the break-glass account."
  type        = string
  default     = ""
}

variable "lab_breakglass_group_name" {
  description = "Domain group holding the break-glass account; scoped and audited separately from the lab pool."
  type        = string
  default     = "Lab Break-Glass"
}

variable "backup_retention_days" {
  description = "Retention period for daily AWS Backup recovery points."
  type        = number
  default     = 35

  validation {
    condition     = var.backup_retention_days >= 1 && var.backup_retention_days <= 365
    error_message = "backup_retention_days must be between 1 and 365."
  }
}

variable "backup_vault_kms_key_arn" {
  description = <<-EOT
    Optional ARN of a customer-managed KMS key to encrypt the backup vault.
    When empty, a dedicated `aws_kms_key` (rotation enabled) is created for
    the vault. Leave empty to use the default AWS-managed key only if you
    accept AWS-managed encryption; for immutability and key control, prefer a
    customer-managed key (this module creates one for you when left empty).
  EOT
  type        = string
  default     = ""

  validation {
    condition     = var.backup_vault_kms_key_arn == "" || can(regex("^arn:aws:kms:", var.backup_vault_kms_key_arn))
    error_message = "backup_vault_kms_key_arn must be an ARN starting with arn:aws:kms: or empty."
  }
}

variable "backup_vault_lock_mode" {
  description = <<-EOT
    AWS Backup Vault Lock mode: 'governance' (operators can unlock with
    sufficient IAM; WORM against non-privileged deletion) or 'compliance'
    (immutable once the changeable/grace period elapses — the vault cannot be
    deleted while it holds recovery points, so teardown is delayed until
    retention expires). Default 'governance' keeps decommission reachable.
  EOT
  type        = string
  default     = "governance"

  validation {
    condition     = contains(["governance", "compliance"], var.backup_vault_lock_mode)
    error_message = "backup_vault_lock_mode must be 'governance' or 'compliance'."
  }
}

variable "backup_vault_lock_changeable_days" {
  description = <<-EOT
    Cool-down period before a compliance-mode vault lock becomes immutable.
    AWS requires at least 3 days. Ignored in governance mode. A reviewed
    decommission can remove the lock during this window.
  EOT
  type        = number
  default     = 7

  validation {
    condition     = var.backup_vault_lock_changeable_days >= 3
    error_message = "backup_vault_lock_changeable_days must be at least 3 (AWS minimum)."
  }
}

variable "allow_backup_vault_destroy" {
  description = <<-EOT
    Reviewed decommission switch for the backup vault. Setting to true sets
    `force_destroy` on the vault so recovery points are deleted with it. It
    does NOT by itself remove the `prevent_destroy` lifecycle guard — that
    line in `operations.tf` must be removed in the same reviewed change, and
    any vault lock must be removed/unlocked first (see operations.tf comment).
    Keep false in normal operation.
  EOT
  type        = bool
  default     = false
}

variable "flow_log_retention_days" {
  description = "CloudWatch retention for VPC flow logs."
  type        = number
  default     = 90
}
