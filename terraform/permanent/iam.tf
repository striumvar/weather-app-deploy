locals {
  # The Terraform pipeline may only change policies of roles with this boundary
  # (terraform/eks/terraform_pipeline.tf). Every role here must set it.
  role_permissions_boundary = "arn:aws:iam::aws:policy/PowerUserAccess"

  ec2_assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow"
      Principal = {
        Service = "ec2.amazonaws.com"
      }
      Action = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role" "service_host" {
  name                 = "${var.project_prefix}-service-host-role"
  assume_role_policy   = local.ec2_assume_role_policy
  permissions_boundary = local.role_permissions_boundary
}

resource "aws_iam_role_policy_attachment" "service_host_ssm" {
  role       = aws_iam_role.service_host.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_instance_profile" "service_host" {
  name = "${var.project_prefix}-service-host-profile"
  role = aws_iam_role.service_host.name
}

resource "aws_iam_role" "vault" {
  name                 = "${var.project_prefix}-vault-host-role"
  assume_role_policy   = local.ec2_assume_role_policy
  permissions_boundary = local.role_permissions_boundary
}

resource "aws_iam_role_policy_attachment" "vault_ssm" {
  role       = aws_iam_role.vault.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_role_policy" "vault_kms" {
  name = "${var.project_prefix}-vault-auto-unseal"
  role = aws_iam_role.vault.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow"
      Action = [
        "kms:Decrypt",
        "kms:DescribeKey",
        "kms:Encrypt",
      ]
      Resource = data.aws_kms_key.vault.arn
    }]
  })
}

# Vault's listener certificate and key (scripts/create-vault-tls.sh, installed by configure-vault.sh).
resource "aws_iam_role_policy" "vault_tls_parameters" {
  name = "${var.project_prefix}-vault-tls-parameters"
  role = aws_iam_role.vault.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow"
      Action = ["ssm:GetParameter"]
      Resource = [
        "arn:aws:ssm:${data.aws_region.current.name}:${data.aws_caller_identity.current.account_id}:parameter/${var.project_prefix}/vault/tls-cert",
        "arn:aws:ssm:${data.aws_region.current.name}:${data.aws_caller_identity.current.account_id}:parameter/${var.project_prefix}/vault/tls-key",
      ]
    }]
  })
}

resource "aws_iam_instance_profile" "vault" {
  name = "${var.project_prefix}-vault-host-profile"
  role = aws_iam_role.vault.name
}

resource "aws_iam_role" "jenkins" {
  name                 = "${var.project_prefix}-jenkins-controller-role"
  assume_role_policy   = local.ec2_assume_role_policy
  permissions_boundary = local.role_permissions_boundary
}

resource "aws_iam_role_policy_attachment" "jenkins_ssm" {
  role       = aws_iam_role.jenkins.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_role_policy" "jenkins_cluster_access" {
  name = "${var.project_prefix}-jenkins-cluster-access"
  role = aws_iam_role.jenkins.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = ["eks:DescribeCluster"]
        Resource = "arn:aws:eks:${data.aws_region.current.name}:${data.aws_caller_identity.current.account_id}:cluster/${var.project_prefix}-cluster"
      },
      {
        Effect = "Allow"
        Action = ["ssm:GetParameter"]
        Resource = [
          "arn:aws:ssm:${data.aws_region.current.name}:${data.aws_caller_identity.current.account_id}:parameter/${var.project_prefix}/jenkins/*",
          "arn:aws:ssm:${data.aws_region.current.name}:${data.aws_caller_identity.current.account_id}:parameter/${var.project_prefix}/slack/bot-token",
        ]
      },
    ]
  })
}

resource "aws_iam_instance_profile" "jenkins" {
  name = "${var.project_prefix}-jenkins-controller-profile"
  role = aws_iam_role.jenkins.name
}

resource "aws_iam_role" "monitoring" {
  name                 = "${var.project_prefix}-monitoring-role"
  assume_role_policy   = local.ec2_assume_role_policy
  permissions_boundary = local.role_permissions_boundary
}

resource "aws_iam_role_policy_attachment" "monitoring_ssm" {
  role       = aws_iam_role.monitoring.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_instance_profile" "monitoring" {
  name = "${var.project_prefix}-monitoring-profile"
  role = aws_iam_role.monitoring.name
}

resource "aws_iam_role_policy" "monitoring_parameters" {
  name = "${var.project_prefix}-monitoring-parameters"
  role = aws_iam_role.monitoring.id

  # Named parameters only, no wildcard over the monitoring/ prefix.
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow"
      Action = ["ssm:GetParameter"]
      Resource = [
        "arn:aws:ssm:${data.aws_region.current.name}:${data.aws_caller_identity.current.account_id}:parameter/${var.project_prefix}/monitoring/smtp-password",
        "arn:aws:ssm:${data.aws_region.current.name}:${data.aws_caller_identity.current.account_id}:parameter/${var.project_prefix}/slack/bot-token",
      ]
    }]
  })
}
