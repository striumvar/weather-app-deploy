# Two signing keys, each usable for signing by one pipeline role (plus the operator, break-glass):
#   cosign         the terraform/eks tree and terraform/permanent plans: the Terraform pipeline role
#   image-signing  container images that may run in production: the release pipeline role
# Everything else on the keys (reading the public key, administration) stays with IAM, so the account
# cannot lock itself out. The roles are matched by ARN in a condition: they are recreated with the
# cluster, and a key policy may not name a principal that does not exist yet.
locals {
  account_root = "arn:aws:iam::${data.aws_caller_identity.current.account_id}:root"
  role_arn     = "arn:aws:iam::${data.aws_caller_identity.current.account_id}:role/${var.project_prefix}"
  break_glass_signer_arns = [
    for user in var.break_glass_signers : "arn:aws:iam::${data.aws_caller_identity.current.account_id}:user/${user}"
  ]

  signing_key_policy = { for name, signer in {
    cosign        = "${local.role_arn}-terraform-pipeline-role"
    image_signing = "${local.role_arn}-release-role"
    } : name => jsonencode({
      Version = "2012-10-17"
      Statement = [
        {
          Sid       = "AccountUsesIamForEverythingButSigning"
          Effect    = "Allow"
          Principal = { AWS = local.account_root }
          NotAction = ["kms:Sign"]
          Resource  = "*"
        },
        {
          Sid       = "OnlyThePipelineAndBreakGlassSign"
          Effect    = "Allow"
          Principal = { AWS = local.account_root }
          Action    = ["kms:Sign"]
          Resource  = "*"
          Condition = { ArnEquals = { "aws:PrincipalArn" = concat([signer], local.break_glass_signer_arns) } }
        },
      ]
  }) }
}

resource "aws_kms_key" "cosign" {
  description              = "Signing key: the terraform/eks tree and terraform/permanent plans"
  key_usage                = "SIGN_VERIFY"
  customer_master_key_spec = "RSA_4096"
  deletion_window_in_days  = 30
  policy                   = local.signing_key_policy.cosign

  # A new key would not verify any existing signature: amonsul up and the Terraform pipeline depend on it.
  lifecycle {
    prevent_destroy = true
  }
}

resource "aws_kms_alias" "cosign" {
  name          = "alias/${var.project_prefix}-cosign"
  target_key_id = aws_kms_key.cosign.key_id
}

resource "aws_kms_key" "image_signing" {
  description              = "Signing key: container images released to production (Kyverno verifies them)"
  key_usage                = "SIGN_VERIFY"
  customer_master_key_spec = "RSA_4096"
  deletion_window_in_days  = 30
  policy                   = local.signing_key_policy.image_signing

  # Every running production image is verified against this key.
  lifecycle {
    prevent_destroy = true
  }
}

resource "aws_kms_alias" "image_signing" {
  name          = "alias/${var.project_prefix}-image-signing"
  target_key_id = aws_kms_key.image_signing.key_id
}
