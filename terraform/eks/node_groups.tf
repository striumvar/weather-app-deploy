# Two pools (decision 59). Production: the weather nodes, one per subnet, tainted pool=production, for
# the production app and the cluster add-ons, which tolerate the taint. Non-production: the agents node,
# untainted, for CI and the environments; anything that does not ask for production runs here.
locals {
  node_groups = {
    weather_a = {
      subnet_id     = local.subnet_ids[0]
      instance_type = var.weather_node_instance_type
      role          = "weather-app"
      slot          = "a"
      production    = true
    }
    weather_b = {
      subnet_id     = local.subnet_ids[1]
      instance_type = var.weather_node_instance_type
      role          = "weather-app"
      slot          = "b"
      production    = true
    }
    jenkins_agents = {
      subnet_id     = local.subnet_ids[1]
      instance_type = var.jenkins_agent_instance_type
      role          = "jenkins-agent"
      slot          = "agents"
      production    = false
    }
  }
}

resource "aws_launch_template" "node" {
  for_each = local.node_groups

  name_prefix = "${local.project_prefix}-${each.key}-"

  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 2
  }

  network_interfaces {
    associate_public_ip_address = false
    security_groups             = [aws_security_group.nodes.id]
  }

  tag_specifications {
    resource_type = "instance"

    tags = {
      Name = "${local.project_prefix}-${each.key}"
      Role = each.value.role
    }
  }
}

resource "aws_eks_node_group" "node" {
  for_each = local.node_groups

  cluster_name    = aws_eks_cluster.main.name
  node_group_name = "${local.project_prefix}-${replace(each.key, "_", "-")}"
  node_role_arn   = aws_iam_role.node.arn
  subnet_ids      = [each.value.subnet_id]
  instance_types  = [each.value.instance_type]

  launch_template {
    id      = aws_launch_template.node[each.key].id
    version = aws_launch_template.node[each.key].latest_version
  }

  scaling_config {
    desired_size = 1
    min_size     = 1
    max_size     = 1
  }

  update_config {
    max_unavailable = 1
  }

  labels = {
    role           = each.value.role
    "weather-slot" = each.value.slot
  }

  dynamic "taint" {
    for_each = each.value.production ? [1] : []

    content {
      key    = "pool"
      value  = "production"
      effect = "NO_SCHEDULE"
    }
  }

  depends_on = [
    aws_iam_role_policy_attachment.node_cni,
    aws_iam_role_policy_attachment.node_ecr,
    aws_iam_role_policy_attachment.node_worker,
  ]
}
