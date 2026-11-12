data "aws_caller_identity" "current" {}
data "aws_region" "current" {}

# Ubuntu 24.04 as Canonical publishes it, one AMI ID. Only used when a host is created: the instances
# ignore later AMI changes.
data "aws_ssm_parameter" "ubuntu_ami" {
  name = "/aws/service/canonical/ubuntu/server/24.04/stable/current/amd64/hvm/ebs-gp3/ami-id"
}

data "aws_route53_zone" "public" {
  name         = "${var.domain_name}."
  private_zone = false
}

data "aws_kms_key" "vault" {
  key_id = var.vault_kms_key_id
}

# The data volumes that outlive their hosts.
data "aws_ebs_volume" "retained" {
  for_each = local.retained_volumes

  filter {
    name   = "volume-id"
    values = [each.value]
  }
}
