# Exception AWS-0040: the public API endpoint is limited to the operator CIDRs (public_access_cidrs);
# moving to a private endpoint needs SSM tunnelling (on the list).
#trivy:ignore:AWS-0040
resource "aws_eks_cluster" "main" {
  name     = local.cluster_name
  version  = var.eks_version
  role_arn = aws_iam_role.cluster.arn

  access_config {
    authentication_mode                         = "API_AND_CONFIG_MAP"
    bootstrap_cluster_creator_admin_permissions = true
  }

  vpc_config {
    subnet_ids              = local.subnet_ids
    security_group_ids      = [aws_security_group.control_plane.id]
    endpoint_private_access = true
    endpoint_public_access  = true
    public_access_cidrs     = local.operator_public_cidrs
  }

  # Fixed service range: the NetworkPolicies use its API (.1) and DNS (.10) addresses
  # (gitops/values/eks.yaml, generated from the outputs).
  kubernetes_network_config {
    service_ipv4_cidr = local.service_cidr
  }

  # Envelope encryption of Kubernetes Secrets with a cluster-scoped KMS key.
  encryption_config {
    resources = ["secrets"]

    provider {
      key_arn = aws_kms_key.eks_secrets.arn
    }
  }

  lifecycle {
    precondition {
      condition     = length(local.operator_public_cidrs) > 0
      error_message = "At least one operator CIDR is required for the public EKS API endpoint."
    }
  }

  depends_on = [
    aws_iam_role_policy_attachment.cluster,
    aws_vpc_security_group_ingress_rule.control_plane_from_nodes,
  ]

  tags = {
    Name = local.cluster_name
  }
}

# Disposable with the cluster: a new key per bring-up, deleted 7 days after teardown.
resource "aws_kms_key" "eks_secrets" {
  description             = "${local.cluster_name} Kubernetes Secrets encryption"
  deletion_window_in_days = 7
  enable_key_rotation     = true
}

resource "aws_iam_role_policy" "cluster_secrets_kms" {
  name = "${local.project_prefix}-eks-secrets-kms"
  role = aws_iam_role.cluster.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = ["kms:Decrypt", "kms:DescribeKey", "kms:Encrypt", "kms:ListGrants"]
      Resource = aws_kms_key.eks_secrets.arn
    }]
  })
}

locals {
  addon_configuration = {
    # The VPC CNI enforces NetworkPolicy only when its node agent is enabled.
    "vpc-cni" = {
      enableNetworkPolicy = "true"
    }
    # With the other cluster add-ons on the production pool (decision 59); the schema of the coredns
    # add-on accepts nodeSelector and tolerations (aws eks describe-addon-configuration).
    coredns = {
      nodeSelector = { role = "weather-app" }
      tolerations = [
        { key = "CriticalAddonsOnly", operator = "Exists" },
        { key = "pool", operator = "Equal", value = "production", effect = "NoSchedule" },
      ]
    }
  }
}

resource "aws_eks_addon" "core" {
  for_each = toset([
    "coredns",
    "kube-proxy",
    "vpc-cni",
  ])

  cluster_name = aws_eks_cluster.main.name
  addon_name   = each.value

  # vpc-cni keeps running until the cluster goes: deleting it before the nodes is the likely source of
  # the network interfaces left behind on destroy.
  preserve = each.value == "vpc-cni"

  configuration_values = contains(keys(local.addon_configuration), each.value) ? jsonencode(local.addon_configuration[each.value]) : null

  depends_on = [aws_eks_node_group.node]
}
