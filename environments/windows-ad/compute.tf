data "aws_iam_policy_document" "ec2_assume_role" {
  statement {
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["ec2.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "primary_domain_controller" {
  name               = "${var.environment_name}-primary-dc"
  assume_role_policy = data.aws_iam_policy_document.ec2_assume_role.json

  tags = local.common_tags
}

resource "aws_iam_role" "additional_domain_controller" {
  name               = "${var.environment_name}-additional-dc"
  assume_role_policy = data.aws_iam_policy_document.ec2_assume_role.json

  tags = local.common_tags
}

resource "aws_iam_role" "member_server" {
  name               = "${var.environment_name}-member-server"
  assume_role_policy = data.aws_iam_policy_document.ec2_assume_role.json

  tags = local.common_tags
}

resource "aws_iam_role_policy_attachment" "primary_domain_controller_ssm" {
  role       = aws_iam_role.primary_domain_controller.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_role_policy_attachment" "additional_domain_controller_ssm" {
  role       = aws_iam_role.additional_domain_controller.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_role_policy_attachment" "member_server_ssm" {
  role       = aws_iam_role.member_server.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_role_policy" "primary_domain_controller_secrets" {
  count = var.enable_bootstrap_secret_access ? 1 : 0

  name = "read-bootstrap-secrets"
  role = aws_iam_role.primary_domain_controller.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Allow"
        Action = ["secretsmanager:GetSecretValue"]
        Resource = [
          var.domain_admin_secret_arn,
          var.dsrm_password_secret_arn,
          var.domain_join_secret_arn
        ]
      },
      {
        # The primary DC bootstrap mints the lab-account pool and writes each
        # account's random password back to Secrets Manager under
        # lab_pool_secret_prefix/<account>, matching the broker's keys exactly.
        Effect   = "Allow"
        Action   = ["secretsmanager:CreateSecret", "secretsmanager:PutSecretValue"]
        Resource = "arn:aws:secretsmanager:${var.aws_region}:*:secret:${var.lab_pool_secret_prefix}/*"
      }
    ]
  })
}

resource "aws_iam_role_policy" "additional_domain_controller_secrets" {
  count = var.enable_bootstrap_secret_access ? 1 : 0

  name = "read-domain-controller-secrets"
  role = aws_iam_role.additional_domain_controller.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = ["secretsmanager:GetSecretValue"]
      Resource = [var.domain_admin_secret_arn, var.dsrm_password_secret_arn]
    }]
  })
}

resource "aws_iam_role_policy" "member_server_secrets" {
  count = var.enable_bootstrap_secret_access ? 1 : 0

  name = "read-domain-join-secret"
  role = aws_iam_role.member_server.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = ["secretsmanager:GetSecretValue"]
      Resource = var.domain_join_secret_arn
    }]
  })
}

resource "aws_iam_instance_profile" "primary_domain_controller" {
  name = "${var.environment_name}-primary-dc"
  role = aws_iam_role.primary_domain_controller.name

  tags = local.common_tags
}

resource "aws_iam_instance_profile" "additional_domain_controller" {
  name = "${var.environment_name}-additional-dc"
  role = aws_iam_role.additional_domain_controller.name

  tags = local.common_tags
}

resource "aws_iam_instance_profile" "member_server" {
  name = "${var.environment_name}-member-server"
  role = aws_iam_role.member_server.name

  tags = local.common_tags
}

resource "aws_instance" "domain_controller" {
  for_each = {
    for index, az in local.availability_zones :
    az => index
  }

  ami                         = var.windows_ami_id
  instance_type               = var.instance_type
  subnet_id                   = aws_subnet.private[each.key].id
  private_ip                  = local.domain_controller_private_ips[each.key]
  vpc_security_group_ids      = [aws_security_group.domain_controllers.id]
  iam_instance_profile        = each.value == 0 ? aws_iam_instance_profile.primary_domain_controller.name : aws_iam_instance_profile.additional_domain_controller.name
  associate_public_ip_address = false
  monitoring                  = true

  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
  }

  root_block_device {
    encrypted             = true
    volume_type           = "gp3"
    volume_size           = 100
    delete_on_termination = true
  }

  user_data = each.value == 0 ? templatefile("${path.module}/bootstrap/primary-domain-controller.ps1.tftpl", {
    aws_region                    = var.aws_region
    domain_dns_name               = var.domain_dns_name
    domain_netbios_name           = local.domain_netbios_name
    domain_dn                     = local.domain_dn
    domain_admin_secret_arn_b64   = base64encode(var.domain_admin_secret_arn)
    dsrm_password_secret_arn_b64  = base64encode(var.dsrm_password_secret_arn)
    domain_join_secret_arn_b64    = base64encode(var.domain_join_secret_arn)
    primary_dc_ip                 = local.domain_controller_private_ips[local.availability_zones[0]]
    secondary_dc_ip               = local.domain_controller_private_ips[local.availability_zones[1]]
    member_ou_name                = var.member_ou_name
    lab_users_ou_name             = var.lab_users_ou_name
    lab_pool_size                 = var.lab_pool_size
    lab_pool_secret_prefix        = var.lab_pool_secret_prefix
    lab_breakglass_secret_arn_b64 = base64encode(var.lab_breakglass_secret_arn)
    lab_breakglass_group_name     = var.lab_breakglass_group_name
    }) : templatefile("${path.module}/bootstrap/additional-domain-controller.ps1.tftpl", {
    aws_region                   = var.aws_region
    domain_dns_name              = var.domain_dns_name
    domain_netbios_name          = local.domain_netbios_name
    domain_admin_secret_arn_b64  = base64encode(var.domain_admin_secret_arn)
    dsrm_password_secret_arn_b64 = base64encode(var.dsrm_password_secret_arn)
    primary_dc_ip                = local.domain_controller_private_ips[local.availability_zones[0]]
    secondary_dc_ip              = local.domain_controller_private_ips[local.availability_zones[1]]
  })

  lifecycle {
    prevent_destroy = true
  }

  depends_on = [
    aws_iam_role_policy_attachment.primary_domain_controller_ssm,
    aws_iam_role_policy_attachment.additional_domain_controller_ssm,
    aws_iam_role_policy.primary_domain_controller_secrets,
    aws_iam_role_policy.additional_domain_controller_secrets
  ]

  tags = merge(local.common_tags, {
    Name = "${var.environment_name}-dc-${each.value + 1}"
    Role = "domain-controller"
  })
}

resource "aws_instance" "member_server" {
  for_each = {
    for index, name in local.member_server_names :
    name => index
  }

  ami                         = var.windows_ami_id
  instance_type               = var.instance_type
  subnet_id                   = aws_subnet.private[local.availability_zones[each.value % 2]].id
  private_ip                  = cidrhost(local.private_subnet_cidrs[local.availability_zones[each.value % 2]], 20)
  vpc_security_group_ids      = [aws_security_group.member_servers.id]
  iam_instance_profile        = aws_iam_instance_profile.member_server.name
  associate_public_ip_address = false
  monitoring                  = true

  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
  }

  root_block_device {
    encrypted             = true
    volume_type           = "gp3"
    volume_size           = 100
    delete_on_termination = true
  }

  user_data = templatefile("${path.module}/bootstrap/member-server.ps1.tftpl", {
    aws_region                 = var.aws_region
    domain_dns_name            = var.domain_dns_name
    domain_netbios_name        = local.domain_netbios_name
    domain_dn                  = local.domain_dn
    domain_join_secret_arn_b64 = base64encode(var.domain_join_secret_arn)
    primary_dc_ip              = local.domain_controller_private_ips[local.availability_zones[0]]
    secondary_dc_ip            = local.domain_controller_private_ips[local.availability_zones[1]]
    member_ou_name             = var.member_ou_name
  })

  depends_on = [
    aws_instance.domain_controller,
    aws_iam_role_policy_attachment.member_server_ssm,
    aws_iam_role_policy.member_server_secrets
  ]

  tags = merge(local.common_tags, {
    Name = "${var.environment_name}-${each.key}"
    Role = "member-server"
  })
}
