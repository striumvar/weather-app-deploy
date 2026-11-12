# Identity for the Terraform pipeline (Jenkins job running in namespace ci-terraform).
# It plans and applies terraform/permanent only: the services that stack uses, nothing managed by
# terraform/eks.
locals {
  terraform_pipeline_subject = "system:serviceaccount:ci-terraform:terraform-runner"
  state_bucket_arn           = "arn:aws:s3:::${local.project_prefix}-tfstate-${data.aws_caller_identity.current.account_id}"
  account_arn_prefix         = "arn:aws:iam::${data.aws_caller_identity.current.account_id}"
  # Roles the pipeline controls can never hold more than PowerUserAccess (no IAM, no account admin).
  permanent_role_boundary_arn = "arn:aws:iam::aws:policy/PowerUserAccess"
  # Buckets terraform/permanent manages (monitoring.tf).
  permanent_bucket_names = values(data.terraform_remote_state.permanent.outputs.monitoring_buckets)
}

resource "aws_iam_role" "terraform_pipeline" {
  name = "${local.project_prefix}-terraform-pipeline-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow"
      Principal = {
        Federated = aws_iam_openid_connect_provider.eks.arn
      }
      Action = "sts:AssumeRoleWithWebIdentity"
      Condition = {
        StringEquals = {
          "${local.oidc_issuer}:sub" = local.terraform_pipeline_subject
          "${local.oidc_issuer}:aud" = "sts.amazonaws.com"
        }
      }
    }]
  })
}

# The services terraform/permanent uses, and nothing else: no SSM (it cannot read the hosts' secrets or
# run commands on them), no other S3 buckets, no other stacks' state.
resource "aws_iam_role_policy" "terraform_pipeline_permanent" {
  name = "${local.project_prefix}-terraform-pipeline-permanent"
  role = aws_iam_role.terraform_pipeline.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid      = "NetworkHostsAndEdge"
        Effect   = "Allow"
        Action   = ["acm:*", "ec2:*", "elasticloadbalancing:*", "wafv2:*"]
        Resource = "*"
      },
      {
        Sid      = "ReadDns"
        Effect   = "Allow"
        Action   = ["route53:Get*", "route53:List*"]
        Resource = "*"
      },
      {
        Sid      = "ChangePublicZone"
        Effect   = "Allow"
        Action   = ["route53:ChangeResourceRecordSets", "route53:ChangeTagsForResource"]
        Resource = "arn:aws:route53:::hostedzone/${data.terraform_remote_state.permanent.outputs.public_zone_id}"
      },
      {
        # Bucket settings only; the monitoring data itself is not Terraform's business.
        Sid      = "MonitoringBuckets"
        Effect   = "Allow"
        Action   = ["s3:*"]
        Resource = [for name in local.permanent_bucket_names : "arn:aws:s3:::${name}"]
      },
      {
        Sid      = "ListStateBucket"
        Effect   = "Allow"
        Action   = ["s3:ListBucket"]
        Resource = local.state_bucket_arn
      },
      {
        # Its own state and lock file, the machine-written variables, its plans and the eks signatures.
        Sid    = "ReadPipelineState"
        Effect = "Allow"
        Action = ["s3:GetObject"]
        Resource = [
          "${local.state_bucket_arn}/config/*",
          "${local.state_bucket_arn}/permanent/*",
          "${local.state_bucket_arn}/plans/permanent/*",
          "${local.state_bucket_arn}/signatures/eks/*",
        ]
      },
      {
        Sid    = "WritePipelineState"
        Effect = "Allow"
        Action = ["s3:DeleteObject", "s3:PutObject"]
        Resource = [
          "${local.state_bucket_arn}/permanent/*",
          "${local.state_bucket_arn}/plans/permanent/*",
          "${local.state_bucket_arn}/signatures/eks/*",
        ]
      },
      {
        Sid      = "SignTreesAndPlans"
        Effect   = "Allow"
        Action   = ["kms:DescribeKey", "kms:GetPublicKey", "kms:Sign", "kms:Verify"]
        Resource = data.terraform_remote_state.permanent.outputs.cosign_kms_key_arn
      },
      {
        # Reading the keys terraform/permanent manages or looks up (the signing key, Vault's unseal key).
        Sid    = "ReadKeys"
        Effect = "Allow"
        Action = [
          "kms:DescribeKey",
          "kms:GetKeyPolicy",
          "kms:GetKeyRotationStatus",
          "kms:ListResourceTags",
          "kms:TagResource",
          "kms:UntagResource",
        ]
        Resource = "arn:aws:kms:${local.region}:${data.aws_caller_identity.current.account_id}:key/*"
      },
      {
        # The image repositories (terraform/permanent/ecr.tf): settings and tags, never images.
        Sid    = "ImageRepositories"
        Effect = "Allow"
        Action = [
          "ecr:CreateRepository",
          "ecr:DescribeRepositories",
          "ecr:GetLifecyclePolicy",
          "ecr:GetRepositoryPolicy",
          "ecr:ListTagsForResource",
          "ecr:PutImageScanningConfiguration",
          "ecr:PutImageTagMutability",
          "ecr:TagResource",
          "ecr:UntagResource",
        ]
        Resource = "arn:aws:ecr:${local.region}:${data.aws_caller_identity.current.account_id}:repository/${local.project_prefix}-*"
      },
      {
        # The Ubuntu AMI ID that Canonical publishes (terraform/permanent/data.tf).
        Sid      = "PublicParameters"
        Effect   = "Allow"
        Action   = ["ssm:GetParameter", "ssm:GetParameters"]
        Resource = "arn:aws:ssm:${local.region}::parameter/aws/service/canonical/*"
      },
      {
        Sid      = "ListKeyAliases"
        Effect   = "Allow"
        Action   = ["kms:ListAliases"]
        Resource = "*"
      },
    ]
  })
}

# IAM: read everything; change only what terraform/permanent manages. A role's policies change only
# if the role carries the permissions boundary, and new roles must carry it.
resource "aws_iam_role_policy" "terraform_pipeline_iam" {
  name = "${local.project_prefix}-terraform-pipeline-iam"
  role = aws_iam_role.terraform_pipeline.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid      = "ReadIam"
        Effect   = "Allow"
        Action   = ["iam:Get*", "iam:List*"]
        Resource = "*"
      },
      {
        Sid    = "ChangePermanentIam"
        Effect = "Allow"
        Action = [
          "iam:AddRoleToInstanceProfile",
          "iam:CreatePolicyVersion",
          "iam:DeleteInstanceProfile",
          "iam:DeletePolicy",
          "iam:DeletePolicyVersion",
          "iam:DeleteRole",
          "iam:PassRole",
          "iam:RemoveRoleFromInstanceProfile",
          "iam:TagInstanceProfile",
          "iam:TagPolicy",
          "iam:TagRole",
          "iam:UntagInstanceProfile",
          "iam:UntagPolicy",
          "iam:UntagRole",
          "iam:UpdateAssumeRolePolicy",
          "iam:UpdateRole",
        ]
        Resource = [
          "${local.account_arn_prefix}:role/*",
          "${local.account_arn_prefix}:instance-profile/*",
          "${local.account_arn_prefix}:policy/*",
        ]
        Condition = {
          StringEquals = { "aws:ResourceTag/ManagedBy" = "terraform-permanent" }
        }
      },
      {
        # For PutRolePermissionsBoundary the key is the boundary being set; for the others, the role's.
        Sid    = "ChangeBoundedPermanentRolePolicies"
        Effect = "Allow"
        Action = [
          "iam:AttachRolePolicy",
          "iam:DeleteRolePolicy",
          "iam:DetachRolePolicy",
          "iam:PutRolePermissionsBoundary",
          "iam:PutRolePolicy",
        ]
        Resource = "${local.account_arn_prefix}:role/*"
        Condition = {
          StringEquals = {
            "aws:ResourceTag/ManagedBy" = "terraform-permanent"
            "iam:PermissionsBoundary"   = local.permanent_role_boundary_arn
          }
        }
      },
      {
        Sid      = "CreatePermanentIam"
        Effect   = "Allow"
        Action   = ["iam:CreateInstanceProfile", "iam:CreatePolicy"]
        Resource = "*"
        Condition = {
          StringEquals = { "aws:RequestTag/ManagedBy" = "terraform-permanent" }
        }
      },
      {
        Sid      = "CreateBoundedPermanentRoles"
        Effect   = "Allow"
        Action   = ["iam:CreateRole"]
        Resource = "*"
        Condition = {
          StringEquals = {
            "aws:RequestTag/ManagedBy" = "terraform-permanent"
            "iam:PermissionsBoundary"  = local.permanent_role_boundary_arn
          }
        }
      },
    ]
  })
}

# Hard boundary: never change the cluster stack, other states, the state bucket's history or settings,
# the signing key's availability, or a role's permissions boundary, whatever else is allowed.
resource "aws_iam_role_policy" "terraform_pipeline_guard" {
  name = "${local.project_prefix}-terraform-pipeline-guard"
  role = aws_iam_role.terraform_pipeline.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid      = "DenyEksStackResources"
        Effect   = "Deny"
        Action   = ["autoscaling:*", "ec2:*", "eks:*", "elasticloadbalancing:*", "iam:*", "kms:*"]
        Resource = "*"
        Condition = {
          StringEquals = { "aws:ResourceTag/ManagedBy" = "terraform-eks" }
        }
      },
      {
        # Object writes only for its own state and lock file, its plans and the terraform/eks signatures.
        Sid    = "DenyObjectWritesOutsidePipelinePaths"
        Effect = "Deny"
        Action = ["s3:DeleteObject", "s3:PutObject"]
        NotResource = [
          "${local.state_bucket_arn}/permanent/*",
          "${local.state_bucket_arn}/plans/permanent/*",
          "${local.state_bucket_arn}/signatures/eks/*",
        ]
      },
      {
        Sid    = "DenyStateBucketHistoryAndSettings"
        Effect = "Deny"
        Action = [
          "s3:DeleteBucket",
          "s3:DeleteBucketPolicy",
          "s3:DeleteObjectVersion",
          "s3:PutBucketPolicy",
          "s3:PutBucketVersioning",
          "s3:PutEncryptionConfiguration",
          "s3:PutLifecycleConfiguration",
          "s3:PutReplicationConfiguration",
        ]
        Resource = [local.state_bucket_arn, "${local.state_bucket_arn}/*"]
      },
      {
        # The signing keys stay available, and their policies (who may sign) change only by hand.
        Sid    = "DenySigningKeyTampering"
        Effect = "Deny"
        Action = [
          "kms:CreateGrant",
          "kms:DeleteAlias",
          "kms:DisableKey",
          "kms:PutKeyPolicy",
          "kms:ScheduleKeyDeletion",
          "kms:UpdateAlias",
        ]
        Resource = [
          data.terraform_remote_state.permanent.outputs.cosign_kms_key_arn,
          data.terraform_remote_state.permanent.outputs.image_signing_kms_key_arn,
          "arn:aws:kms:${local.region}:${data.aws_caller_identity.current.account_id}:alias/${local.project_prefix}-cosign",
          "arn:aws:kms:${local.region}:${data.aws_caller_identity.current.account_id}:alias/${local.project_prefix}-image-signing",
        ]
      },
      {
        # Images are signed by the release pipeline only.
        Sid      = "DenyImageSigning"
        Effect   = "Deny"
        Action   = ["kms:Sign"]
        Resource = data.terraform_remote_state.permanent.outputs.image_signing_kms_key_arn
      },
      {
        Sid      = "DenyBoundaryRemoval"
        Effect   = "Deny"
        Action   = ["iam:DeleteRolePermissionsBoundary"]
        Resource = "*"
      },
    ]
  })
}
