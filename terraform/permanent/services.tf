locals {
  # Hosts whose data lives on a retained volume, attached as /dev/sdf and mounted by their user-data.
  retained_volumes = {
    gitlab  = var.gitlab_volume_id
    vault   = var.vault_volume_id
    jenkins = var.jenkins_volume_id
  }

  # Shared first-boot part of each host's user-data, with the packages that host needs besides Docker.
  common_user_data = { for name, packages in {
    gitlab     = ""
    vault      = ""
    jenkins    = "curl unzip jq"
    monitoring = "docker-compose-v2 curl openssl"
  } : name => templatefile("${path.module}/user-data/common.sh.tftpl", { packages = packages }) }

  service_private_ips = {
    gitlab     = cidrhost(var.private_subnet_cidrs[0], 10)
    vault      = cidrhost(var.private_subnet_cidrs[0], 11)
    jenkins    = cidrhost(var.private_subnet_cidrs[0], 12)
    monitoring = cidrhost(var.private_subnet_cidrs[0], 13)
  }

  service_definitions = {
    gitlab = {
      instance_type        = var.service_instance_types.gitlab
      root_volume_size     = var.service_root_volume_sizes.gitlab
      iam_instance_profile = aws_iam_instance_profile.service_host.name
      user_data = join("\n", [local.common_user_data["gitlab"], templatefile("${path.module}/user-data/gitlab.sh.tftpl", {
        domain_name      = var.domain_name
        gitlab_image     = var.service_images.gitlab
        volume_id_nodash = replace(var.gitlab_volume_id, "-", "")
      })])
    }
    vault = {
      instance_type        = var.service_instance_types.vault
      root_volume_size     = var.service_root_volume_sizes.vault
      iam_instance_profile = aws_iam_instance_profile.vault.name
      user_data = join("\n", [local.common_user_data["vault"], templatefile("${path.module}/user-data/vault.sh.tftpl", {
        region           = var.region
        vault_image      = var.service_images.vault
        vault_kms_key_id = var.vault_kms_key_id
        vault_private_ip = local.service_private_ips.vault
        volume_id_nodash = replace(var.vault_volume_id, "-", "")
      })])
    }
    jenkins = {
      instance_type        = var.service_instance_types.jenkins
      root_volume_size     = var.service_root_volume_sizes.jenkins
      iam_instance_profile = aws_iam_instance_profile.jenkins.name
      user_data = join("\n", [local.common_user_data["jenkins"], templatefile("${path.module}/user-data/jenkins.sh.tftpl", {
        jenkins_dockerfile_base64 = filebase64("${var.jenkins_files_dir}/Dockerfile")
        jenkins_plugins_base64    = filebase64("${var.jenkins_files_dir}/plugins.txt")
        jenkins_casc_base64       = filebase64("${var.jenkins_files_dir}/controller.yaml")
        awscli_sha256_line        = file("${var.jenkins_files_dir}/awscli-exe-linux-x86_64.sha256")
        volume_id_nodash          = replace(var.jenkins_volume_id, "-", "")
      })])
    }
    monitoring = {
      instance_type        = var.service_instance_types.monitoring
      root_volume_size     = var.service_root_volume_sizes.monitoring
      iam_instance_profile = aws_iam_instance_profile.monitoring.name
      user_data            = join("\n", [local.common_user_data["monitoring"], templatefile("${path.module}/user-data/monitoring.sh.tftpl", {})])
    }
  }
}

resource "aws_instance" "service" {
  for_each = local.service_definitions

  ami                         = data.aws_ssm_parameter.ubuntu_ami.insecure_value
  instance_type               = each.value.instance_type
  subnet_id                   = aws_subnet.private[0].id
  private_ip                  = local.service_private_ips[each.key]
  associate_public_ip_address = false
  iam_instance_profile        = each.value.iam_instance_profile
  vpc_security_group_ids      = [aws_security_group.services.id]
  user_data                   = each.value.user_data
  user_data_replace_on_change = false

  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 2
    instance_metadata_tags      = "enabled"
  }

  root_block_device {
    volume_type           = "gp3"
    volume_size           = each.value.root_volume_size
    encrypted             = true
    delete_on_termination = false

    tags = {
      Name      = "${var.project_prefix}-${each.key}-root"
      Component = each.key
      Lifecycle = "permanent"
    }
  }

  tags = {
    Name      = "${var.project_prefix}-${each.key}"
    Component = each.key
    Lifecycle = "permanent-service"
  }

  depends_on = [
    aws_iam_role_policy_attachment.jenkins_ssm,
    aws_iam_role_policy_attachment.monitoring_ssm,
    aws_iam_role_policy_attachment.service_host_ssm,
    aws_iam_role_policy_attachment.vault_ssm,
    aws_nat_gateway.main,
  ]

  lifecycle {
    prevent_destroy = true
    ignore_changes  = [ami, user_data]

    precondition {
      condition = try(
        data.aws_ebs_volume.retained[each.key].availability_zone == var.availability_zones[0],
        true
      )
      error_message = "The retained ${each.key} volume must be in the permanent-service AZ."
    }
  }
}

resource "aws_volume_attachment" "retained" {
  for_each = local.retained_volumes

  device_name                    = "/dev/sdf"
  volume_id                      = data.aws_ebs_volume.retained[each.key].id
  instance_id                    = aws_instance.service[each.key].id
  stop_instance_before_detaching = true
}
