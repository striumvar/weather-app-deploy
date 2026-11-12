# Offline checks of terraform/permanent: a plan against a mocked AWS provider (no credentials, no state).
# Run: terraform -chdir=terraform/permanent init -backend=false && terraform -chdir=terraform/permanent test
mock_provider "aws" {
  # Mocked values are known while planning, so the assertions can use them.
  override_during = plan

  mock_data "aws_caller_identity" {
    defaults = { account_id = "123456789012" }
  }
  mock_data "aws_region" {
    defaults = { name = "us-east-1" }
  }
  mock_data "aws_ebs_volume" {
    defaults = { availability_zone = "us-east-1a" }
  }
  mock_data "aws_ssm_parameter" {
    defaults = { insecure_value = "ami-0123456789abcdef0" }
  }
  mock_data "aws_kms_key" {
    defaults = { arn = "arn:aws:kms:us-east-1:123456789012:key/00000000-0000-0000-0000-000000000000" }
  }
  mock_data "aws_route53_zone" {
    defaults = { zone_id = "Z0000000000000000000" }
  }
  mock_resource "aws_kms_key" {
    defaults = { arn = "arn:aws:kms:us-east-1:123456789012:key/11111111-1111-1111-1111-111111111111" }
  }
  mock_resource "aws_eip" {
    defaults = { public_ip = "198.51.100.1" }
  }
  mock_resource "aws_acm_certificate" {
    defaults = {
      arn                       = "arn:aws:acm:us-east-1:123456789012:certificate/22222222-2222-2222-2222-222222222222"
      domain_validation_options = [{ domain_name = "amonsul.org", resource_record_name = "_x.amonsul.org.", resource_record_type = "CNAME", resource_record_value = "_y.acm-validations.aws." }]
    }
  }
}

variables {
  edge_enabled    = true
  public_ui_cidrs = ["203.0.113.7/32"]
}

run "edge_on_plans" {
  command = plan

  assert {
    condition     = length(aws_volume_attachment.retained) == 3
    error_message = "the three retained volumes are attached"
  }
  assert {
    condition     = contains(aws_wafv2_ip_set.staging_clients.addresses, "198.51.100.1/32")
    error_message = "the non-production hosts admit the NAT IP"
  }
  assert {
    condition     = output.state_bucket == "amonsul-eks-tfstate-123456789012"
    error_message = "state bucket name"
  }
}

run "edge_off_has_no_billable_edge" {
  command = plan
  variables {
    edge_enabled = false
  }
  assert {
    condition     = length(aws_nat_gateway.main) == 0 && length(aws_lb.services) == 0 && length(aws_wafv2_web_acl_association.services) == 0
    error_message = "edge off: no NAT, no services ALB, no web ACL association"
  }
  assert {
    condition     = aws_wafv2_web_acl.edge.name == "amonsul-eks-edge" && aws_wafv2_ip_set.staging_clients.addresses == toset(["203.0.113.7/32"])
    error_message = "edge off: the web ACL stays (stable ARN); the non-production hosts admit only the operators"
  }
}

run "rejects_a_bad_prefix" {
  command = plan
  variables {
    project_prefix = "Amonsul_EKS"
  }
  expect_failures = [var.project_prefix]
}

run "rejects_a_bad_volume_id" {
  command = plan
  variables {
    jenkins_volume_id = "snap-0446f15626a2568e3"
  }
  expect_failures = [var.jenkins_volume_id]
}

run "rejects_unpinned_images" {
  command = plan
  variables {
    service_images = { gitlab = "gitlab/gitlab-ce:latest", vault = "hashicorp/vault:2.0.3" }
  }
  expect_failures = [var.service_images]
}

run "rejects_a_bad_operator_cidr" {
  command = plan
  variables {
    public_ui_cidrs = ["203.0.113.7"]
  }
  expect_failures = [var.public_ui_cidrs]
}
