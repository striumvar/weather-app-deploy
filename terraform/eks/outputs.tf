output "cluster_name" {
  value = aws_eks_cluster.main.name
}

output "service_cidr" {
  value = local.service_cidr
}

output "api_service_ip" {
  description = "The kubernetes Service in default (first address of the service range)."
  value       = cidrhost(local.service_cidr, 1)
}

output "dns_service_ip" {
  description = "Cluster DNS (EKS puts it at the tenth address of the service range)."
  value       = cidrhost(local.service_cidr, 10)
}

output "load_balancer_controller_role_arn" {
  value = aws_iam_role.load_balancer_controller.arn
}

output "external_dns_role_arn" {
  value = aws_iam_role.external_dns.arn
}

output "jenkins_agent_image_repository" {
  value = data.terraform_remote_state.permanent.outputs.image_repository_urls.jenkins
}

output "kyverno_admission_role_arn" {
  value = aws_iam_role.kyverno_admission.arn
}

output "external_secrets_vault_role_arn" {
  value = aws_iam_role.external_secrets_vault.arn
}
