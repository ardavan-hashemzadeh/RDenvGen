data "aws_iam_policy_document" "backup_assume_role" {
  statement {
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["backup.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "backup" {
  name               = "${var.environment_name}-backup"
  assume_role_policy = data.aws_iam_policy_document.backup_assume_role.json

  tags = local.common_tags
}

resource "aws_iam_role_policy_attachment" "backup" {
  role       = aws_iam_role.backup.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSBackupServiceRolePolicyForBackup"
}

resource "aws_backup_vault" "production" {
  name          = "${var.environment_name}-daily"
  kms_key_arn   = var.backup_vault_kms_key_arn != "" ? var.backup_vault_kms_key_arn : aws_kms_key.backup[0].arn
  force_destroy = var.allow_backup_vault_destroy

  # G1 hardening: the vault is encrypted with a customer-managed KMS key,
  # optionally Vault-Locked (WORM), and exposes a deliberate decommission
  # switch. `prevent_destroy` stays literal true here on purpose: flipping
  # `allow_backup_vault_destroy` only sets force_destroy; the lifecycle guard
  # itself is removed in the same reviewed decommission change (an explicit,
  # grep-visible edit, not buried in a variable transition). Documented
  # teardown ordering lives in docs/getting-started.md.
  lifecycle {
    prevent_destroy = true
  }

  tags = local.common_tags
}

resource "aws_kms_key" "backup" {
  count                   = var.backup_vault_kms_key_arn != "" ? 0 : 1
  description             = "Customer-managed key encrypting the ${var.environment_name} backup vault"
  deletion_window_in_days = 7
  enable_key_rotation     = true

  tags = local.common_tags
}

resource "aws_kms_alias" "backup" {
  count         = var.backup_vault_kms_key_arn != "" ? 0 : 1
  name          = "alias/${var.environment_name}-backup"
  target_key_id = aws_kms_key.backup[0].key_id
}

# AWS Backup Vault Lock: governance by default (WORM against non-privileged
# deletion; operators with IAM can unlock). Set backup_vault_lock_mode =
# "compliance" only after confirming retention economics — a compliance lock
# becomes immutable after the changeable period and holds recovery points
# (and the vault) until they expire. min_retention_days is a floor so a
# short-lived policy cannot delete recovery points early.
resource "aws_backup_vault_lock_configuration" "production" {
  backup_vault_name = aws_backup_vault.production.name

  # When omitted, AWS creates a governance-mode lock; when set, compliance.
  changeable_for_days = var.backup_vault_lock_mode == "compliance" ? var.backup_vault_lock_changeable_days : null
  min_retention_days  = 1
  # No max_retention_days: the plan rule's delete_after already bounds
  # retention, and a hard max would fail backup jobs that exceed it.
}

resource "aws_backup_plan" "production" {
  name = "${var.environment_name}-daily"

  rule {
    rule_name         = "daily-windows-backup"
    target_vault_name = aws_backup_vault.production.name
    schedule          = "cron(0 5 * * ? *)"
    start_window      = 60
    completion_window = 180

    lifecycle {
      delete_after = var.backup_retention_days
    }
  }

  tags = local.common_tags
}

resource "aws_backup_selection" "production" {
  name         = "${var.environment_name}-daily-windows"
  plan_id      = aws_backup_plan.production.id
  iam_role_arn = aws_iam_role.backup.arn

  condition {
    string_equals {
      key   = "aws:ResourceTag/BackupPlan"
      value = "daily"
    }
  }

  depends_on = [aws_iam_role_policy_attachment.backup]
}

resource "aws_ssm_association" "windows_vss" {
  name             = "AWS-ConfigureAWSPackage"
  association_name = "${var.environment_name}-vss-components"

  parameters = {
    action = "Install"
    name   = "AwsVssComponents"
  }

  targets {
    key    = "tag:BackupPlan"
    values = ["daily"]
  }
}
