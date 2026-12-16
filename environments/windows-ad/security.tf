resource "aws_security_group" "domain_controllers" {
  name        = "${var.environment_name}-domain-controllers"
  description = "AD domain controllers; no public ingress."
  vpc_id      = aws_vpc.production.id

  tags = merge(local.common_tags, {
    Name = "${var.environment_name}-domain-controllers"
  })
}

resource "aws_security_group" "member_servers" {
  name        = "${var.environment_name}-member-servers"
  description = "Domain-joined Windows servers; administration uses SSM."
  vpc_id      = aws_vpc.production.id

  tags = merge(local.common_tags, {
    Name = "${var.environment_name}-member-servers"
  })
}

locals {
  dc_to_dc_tcp_ports = {
    dns                = 53
    kerberos           = 88
    rpc_endpoint       = 135
    ldap               = 389
    smb                = 445
    password_change    = 464
    ldaps              = 636
    global_catalog     = 3268
    global_catalog_ssl = 3269
  }
  dc_to_dc_udp_ports = {
    dns             = 53
    kerberos        = 88
    time            = 123
    ldap            = 389
    password_change = 464
  }
}

# DC-to-DC replication and administration: scoped by port, mirroring the
# exhaustive member->DC rules (G7/M7). Previously this was ip_protocol = "-1"
# (all protocols); the enumerated set below covers AD replication (DNS,
# Kerberos, LDAP, SMB, RPC, GC, NTP, password change) while denying everything
# else between the two controllers.
resource "aws_vpc_security_group_ingress_rule" "domain_controller_replication_tcp" {
  for_each = local.dc_to_dc_tcp_ports

  security_group_id            = aws_security_group.domain_controllers.id
  referenced_security_group_id = aws_security_group.domain_controllers.id
  ip_protocol                  = "tcp"
  from_port                    = each.value
  to_port                      = each.value
  description                  = "AD DC-to-DC ${each.key}."
}

resource "aws_vpc_security_group_ingress_rule" "domain_controller_replication_rpc" {
  security_group_id            = aws_security_group.domain_controllers.id
  referenced_security_group_id = aws_security_group.domain_controllers.id
  ip_protocol                  = "tcp"
  from_port                    = 49152
  to_port                      = 65535
  description                  = "Dynamic RPC between domain controllers."
}

resource "aws_vpc_security_group_ingress_rule" "domain_controller_replication_udp" {
  for_each = local.dc_to_dc_udp_ports

  security_group_id            = aws_security_group.domain_controllers.id
  referenced_security_group_id = aws_security_group.domain_controllers.id
  ip_protocol                  = "udp"
  from_port                    = each.value
  to_port                      = each.value
  description                  = "AD DC-to-DC ${each.key} (UDP)."
}

locals {
  member_to_dc_tcp_ports = {
    dns             = 53
    kerberos        = 88
    rpc_endpoint    = 135
    ldap            = 389
    smb             = 445
    password_change = 464
    global_catalog  = 3268
    ad_web_services = 9389
  }
  member_to_dc_udp_ports = {
    dns             = 53
    kerberos        = 88
    time            = 123
    ldap            = 389
    password_change = 464
  }
}

resource "aws_vpc_security_group_ingress_rule" "members_to_domain_controllers_tcp" {
  for_each = local.member_to_dc_tcp_ports

  security_group_id            = aws_security_group.domain_controllers.id
  referenced_security_group_id = aws_security_group.member_servers.id
  ip_protocol                  = "tcp"
  from_port                    = each.value
  to_port                      = each.value
  description                  = "AD ${each.key} from domain member servers."
}

resource "aws_vpc_security_group_ingress_rule" "members_to_domain_controllers_rpc" {
  security_group_id            = aws_security_group.domain_controllers.id
  referenced_security_group_id = aws_security_group.member_servers.id
  ip_protocol                  = "tcp"
  from_port                    = 49152
  to_port                      = 65535
  description                  = "Dynamic RPC from domain member servers."
}

resource "aws_vpc_security_group_ingress_rule" "members_to_domain_controllers_udp" {
  for_each = local.member_to_dc_udp_ports

  security_group_id            = aws_security_group.domain_controllers.id
  referenced_security_group_id = aws_security_group.member_servers.id
  ip_protocol                  = "udp"
  from_port                    = each.value
  to_port                      = each.value
  description                  = "AD ${each.key} from domain member servers."
}
