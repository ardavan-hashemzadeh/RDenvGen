output "vpc_id" {
  description = "ID of the production VPC."
  value       = aws_vpc.production.id
}

output "private_subnet_ids" {
  description = "Private subnet IDs keyed by availability zone."
  value       = { for az, subnet in aws_subnet.private : az => subnet.id }
}

output "domain_controller_instance_ids" {
  description = "Domain controller EC2 instance IDs keyed by availability zone."
  value       = { for az, instance in aws_instance.domain_controller : az => instance.id }
}

output "domain_controller_private_ips" {
  description = "Static private addresses for the domain controllers."
  value       = local.domain_controller_private_ips
}

output "member_server_instance_ids" {
  description = "EC2 instance IDs for the domain-joined member servers."
  value       = { for name, instance in aws_instance.member_server : name => instance.id }
}

output "backup_vault_arn" {
  description = "ARN of the AWS Backup vault retaining daily recovery points."
  value       = aws_backup_vault.production.arn
}
