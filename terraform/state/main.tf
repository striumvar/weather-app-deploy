# Bucket for all Terraform states: permanent, eks, vault and this stack (S3 backend, native lockfile locking).
# Its own state lives in the same bucket (key state/terraform.tfstate, from root.hcl), so a new account
# needs a one-time bootstrap (untested):
#   1. In terraform/root.hcl, set the bucket to amonsul-eks-tfstate-<new account id>.
#   2. terraform -chdir=terraform/state init && terraform -chdir=terraform/state apply
#      Plain Terraform, so the state is local: backend.tf exists only in Terragrunt's copy. (Terragrunt
#      creates a bucket only with --backend-bootstrap, with its own settings, which this file would then
#      have to import.)
#   3. mv terraform/state/terraform.tfstate ~/state-bootstrap.tfstate && rm -rf terraform/state/.terraform
#      (out of the folder, so Terragrunt's copy of it does not pick them up)
#   4. TG_TF_PATH=terraform terragrunt --working-dir terraform/state state push ~/state-bootstrap.tfstate
#   5. TG_TF_PATH=terraform terragrunt --working-dir terraform/state plan   (expect: No changes)
#      Then rm ~/state-bootstrap.tfstate.
terraform {
  required_version = ">= 1.10"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
  }
}

provider "aws" {
  region = "us-east-1"
}

data "aws_caller_identity" "current" {}

resource "aws_s3_bucket" "state" {
  bucket = "amonsul-eks-tfstate-${data.aws_caller_identity.current.account_id}"

  lifecycle {
    prevent_destroy = true
  }

  tags = {
    Name      = "amonsul-eks-tfstate"
    Lifecycle = "permanent"
  }
}

resource "aws_s3_bucket_versioning" "state" {
  bucket = aws_s3_bucket.state.id

  versioning_configuration {
    status = "Enabled"
  }
}

# Exception AWS-0132: SSE-S3 for now; the bucket is private, TLS-only and versioned.
# A customer-managed key (to limit who can read state) is on the list.
#trivy:ignore:AWS-0132
resource "aws_s3_bucket_server_side_encryption_configuration" "state" {
  bucket = aws_s3_bucket.state.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_bucket_public_access_block" "state" {
  bucket                  = aws_s3_bucket.state.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_policy" "state" {
  bucket = aws_s3_bucket.state.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid       = "DenyInsecureTransport"
      Effect    = "Deny"
      Principal = "*"
      Action    = "s3:*"
      Resource  = [aws_s3_bucket.state.arn, "${aws_s3_bucket.state.arn}/*"]
      Condition = { Bool = { "aws:SecureTransport" = "false" } }
    }]
  })

  depends_on = [aws_s3_bucket_public_access_block.state]
}

# Old state versions are kept 90 days for recovery.
resource "aws_s3_bucket_lifecycle_configuration" "state" {
  bucket = aws_s3_bucket.state.id

  rule {
    id     = "expire-old-state-versions"
    status = "Enabled"

    filter {}

    noncurrent_version_expiration {
      noncurrent_days = 90
    }
  }

  depends_on = [aws_s3_bucket_versioning.state]
}

output "bucket" {
  value = aws_s3_bucket.state.bucket
}
