# Object storage for the Grafana stack on the monitoring host: one bucket each for Mimir (metrics)
# and Loki (logs).
locals {
  monitoring_components = toset(["mimir", "loki"])
}

resource "aws_s3_bucket" "monitoring" {
  for_each = local.monitoring_components

  bucket = "${var.project_prefix}-${each.key}-${data.aws_caller_identity.current.account_id}"

  lifecycle {
    prevent_destroy = true
  }

  tags = {
    Name      = "${var.project_prefix}-${each.key}"
    Component = each.key
  }
}


# Exception AWS-0132: SSE-S3 like the state bucket; private, TLS-only, used by the monitoring host only.
#trivy:ignore:AWS-0132
resource "aws_s3_bucket_server_side_encryption_configuration" "monitoring" {
  for_each = aws_s3_bucket.monitoring
  bucket   = each.value.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_bucket_public_access_block" "monitoring" {
  for_each                = aws_s3_bucket.monitoring
  bucket                  = each.value.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_policy" "monitoring" {
  for_each = aws_s3_bucket.monitoring
  bucket   = each.value.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid       = "DenyInsecureTransport"
      Effect    = "Deny"
      Principal = "*"
      Action    = "s3:*"
      Resource  = [each.value.arn, "${each.value.arn}/*"]
      Condition = { Bool = { "aws:SecureTransport" = "false" } }
    }]
  })

  depends_on = [aws_s3_bucket_public_access_block.monitoring]
}

resource "aws_s3_bucket_lifecycle_configuration" "monitoring" {
  for_each = aws_s3_bucket.monitoring
  bucket   = each.value.id

  rule {
    id     = "abort-incomplete-uploads"
    status = "Enabled"

    filter {}

    abort_incomplete_multipart_upload {
      days_after_initiation = 7
    }
  }
}

resource "aws_iam_role_policy" "monitoring_storage" {
  name = "${var.project_prefix}-monitoring-storage"
  role = aws_iam_role.monitoring.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid      = "ListMonitoringBuckets"
        Effect   = "Allow"
        Action   = ["s3:ListBucket"]
        Resource = [for bucket in aws_s3_bucket.monitoring : bucket.arn]
      },
      {
        Sid    = "ReadWriteMonitoringObjects"
        Effect = "Allow"
        Action = [
          "s3:DeleteObject",
          "s3:GetObject",
          "s3:GetObjectTagging",
          "s3:PutObject",
          "s3:PutObjectTagging",
        ]
        Resource = [for bucket in aws_s3_bucket.monitoring : "${bucket.arn}/*"]
      },
    ]
  })
}
