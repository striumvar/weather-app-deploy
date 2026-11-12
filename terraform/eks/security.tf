resource "aws_security_group" "control_plane" {
  name_prefix = "${local.project_prefix}-eks-control-plane-"
  description = "Disposable EKS control-plane connectivity"
  vpc_id      = local.vpc_id

  tags = {
    Name = "${local.project_prefix}-eks-control-plane"
  }
}

resource "aws_security_group" "nodes" {
  name_prefix = "${local.project_prefix}-eks-nodes-"
  description = "Disposable EKS worker-node connectivity"
  vpc_id      = local.vpc_id

  tags = {
    Name                                          = "${local.project_prefix}-eks-nodes"
    "kubernetes.io/cluster/${local.cluster_name}" = "owned"
  }
}

resource "aws_vpc_security_group_ingress_rule" "control_plane_from_nodes" {
  security_group_id            = aws_security_group.control_plane.id
  description                  = "Worker nodes to Kubernetes API"
  from_port                    = 443
  to_port                      = 443
  ip_protocol                  = "tcp"
  referenced_security_group_id = aws_security_group.nodes.id
}

resource "aws_vpc_security_group_ingress_rule" "control_plane_from_services" {
  security_group_id            = aws_security_group.control_plane.id
  description                  = "Permanent Jenkins controller to private Kubernetes API"
  from_port                    = 443
  to_port                      = 443
  ip_protocol                  = "tcp"
  referenced_security_group_id = data.terraform_remote_state.permanent.outputs.service_security_group_id
}

resource "aws_vpc_security_group_egress_rule" "control_plane_to_nodes" {
  security_group_id            = aws_security_group.control_plane.id
  description                  = "Control plane to kubelet"
  from_port                    = 10250
  to_port                      = 10250
  ip_protocol                  = "tcp"
  referenced_security_group_id = aws_security_group.nodes.id
}

resource "aws_vpc_security_group_egress_rule" "control_plane_to_lb_webhook" {
  security_group_id            = aws_security_group.control_plane.id
  description                  = "Control plane to AWS Load Balancer Controller webhook"
  from_port                    = 9443
  to_port                      = 9443
  ip_protocol                  = "tcp"
  referenced_security_group_id = aws_security_group.nodes.id
}

resource "aws_vpc_security_group_ingress_rule" "nodes_from_control_plane_kubelet" {
  security_group_id            = aws_security_group.nodes.id
  description                  = "Kubelet from EKS control plane"
  from_port                    = 10250
  to_port                      = 10250
  ip_protocol                  = "tcp"
  referenced_security_group_id = aws_security_group.control_plane.id
}

resource "aws_vpc_security_group_ingress_rule" "nodes_from_control_plane_lb_webhook" {
  security_group_id            = aws_security_group.nodes.id
  description                  = "Load Balancer Controller webhook from EKS control plane"
  from_port                    = 9443
  to_port                      = 9443
  ip_protocol                  = "tcp"
  referenced_security_group_id = aws_security_group.control_plane.id
}

resource "aws_vpc_security_group_ingress_rule" "nodes_internal" {
  security_group_id            = aws_security_group.nodes.id
  description                  = "Pod networking and node-to-node traffic"
  ip_protocol                  = "-1"
  referenced_security_group_id = aws_security_group.nodes.id
}

# Exception AWS-0104: nodes reach ECR, AWS APIs, GitLab and open-meteo through the NAT; pod traffic
# is narrowed by NetworkPolicies. Port-level tightening is on the list.
#trivy:ignore:AWS-0104
resource "aws_vpc_security_group_egress_rule" "nodes_outbound" {
  security_group_id = aws_security_group.nodes.id
  description       = "AWS APIs, ECR, GitLab, package repositories, and external weather APIs"
  ip_protocol       = "-1"
  cidr_ipv4         = "0.0.0.0/0"
}

resource "aws_vpc_security_group_ingress_rule" "vault_from_nodes" {
  security_group_id            = data.terraform_remote_state.permanent.outputs.service_security_group_id
  description                  = "EKS workloads to permanent Vault"
  from_port                    = 8200
  to_port                      = 8200
  ip_protocol                  = "tcp"
  referenced_security_group_id = aws_security_group.nodes.id
}

resource "aws_vpc_security_group_ingress_rule" "monitoring_from_nodes" {
  for_each = {
    mimir = { from = 9009, to = 9009 }
    loki  = { from = 3100, to = 3100 }
  }

  security_group_id            = data.terraform_remote_state.permanent.outputs.service_security_group_id
  description                  = "Alloy in EKS to ${each.key} on the monitoring host"
  from_port                    = each.value.from
  to_port                      = each.value.to
  ip_protocol                  = "tcp"
  referenced_security_group_id = aws_security_group.nodes.id
}
