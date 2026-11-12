output "account_id" {
  value = data.aws_caller_identity.current.account_id
}

output "project_prefix" {
  value = var.project_prefix
}

# The bucket of every Terraform state (terraform/state creates it; the name follows this pattern).
output "state_bucket" {
  value = "${var.project_prefix}-tfstate-${data.aws_caller_identity.current.account_id}"
}

output "vpc_cidr" {
  value = var.vpc_cidr
}

output "public_subnet_cidrs" {
  description = "The ALB subnets."
  value       = var.public_subnet_cidrs
}

output "waf_acl_name" {
  description = "Name of the shared web ACL (its ARN changes with every edge bring-up)."
  value       = "${var.project_prefix}-edge"
}

output "region" {
  value = var.region
}

output "domain_name" {
  value = var.domain_name
}

output "vpc_id" {
  value = aws_vpc.main.id
}

output "private_subnet_ids" {
  value = aws_subnet.private[*].id
}

output "service_security_group_id" {
  value = aws_security_group.services.id
}

output "public_zone_id" {
  value = data.aws_route53_zone.public.zone_id
}

output "operator_public_cidrs" {
  description = "Operator CIDRs allowed to reach public administration endpoints."
  value       = var.public_ui_cidrs
}

output "service_instance_ids" {
  value = {
    for name, instance in aws_instance.service : name => instance.id
  }
}

output "service_private_ips" {
  value = local.service_private_ips
}

output "vault_kms_key_id" {
  description = "KMS key Vault auto-unseals with (scripts/configure-vault.sh writes it into vault.hcl)."
  value       = var.vault_kms_key_id
}

output "cosign_kms_key_arn" {
  description = "Signs the terraform/eks tree and terraform/permanent plans (Terraform pipeline)."
  value       = aws_kms_key.cosign.arn
}

output "image_signing_kms_key_arn" {
  description = "Signs production container images (release pipeline); Kyverno verifies with it."
  value       = aws_kms_key.image_signing.arn
}

output "waf_web_acl_arn" {
  description = "Shared web ACL ARN (permanent; the Weather Gateway's load balancer takes it by ARN)."
  value       = aws_wafv2_web_acl.edge.arn
}

output "certificate_arn" {
  description = "The public certificate (apex and wildcard) the load balancers serve."
  value       = aws_acm_certificate_validation.public.certificate_arn
}

output "monitoring_buckets" {
  value = { for name, bucket in aws_s3_bucket.monitoring : name => bucket.bucket }
}

output "image_repository_urls" {
  value = { for name, repository in aws_ecr_repository.image : name => repository.repository_url }
}
