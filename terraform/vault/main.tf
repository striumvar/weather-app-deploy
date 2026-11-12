# Account and prefix from terraform/permanent's outputs (read with the operator's AWS credentials).
data "terraform_remote_state" "permanent" {
  backend = "s3"

  config = {
    bucket = "amonsul-eks-tfstate-235527546068"
    key    = "permanent/terraform.tfstate"
    region = "us-east-1"
  }
}

locals {
  account_id         = data.terraform_remote_state.permanent.outputs.account_id
  project_prefix     = data.terraform_remote_state.permanent.outputs.project_prefix
  eso_role_arn       = "arn:aws:iam::${local.account_id}:role/${local.project_prefix}-external-secrets-vault-role"
  operator_user_arns = ["arn:aws:iam::${local.account_id}:user/mark-cli"]
}

resource "vault_mount" "secret" {
  path        = "secret"
  type        = "kv"
  options     = { version = "2" }
  description = "Application secrets (KV v2)"
}

resource "vault_auth_backend" "aws" {
  type = "aws"
  path = "aws"
}

# Every request and response, secrets hashed, to Vault's stdout (docker logs vault).
resource "vault_audit" "stdout" {
  type = "file"
  path = "stdout"

  options = {
    file_path = "stdout"
  }

  depends_on = [vault_policy.admin]
}

resource "vault_policy" "external_secrets" {
  name   = "external-secrets"
  policy = <<-EOT
    path "secret/data/gitlab" {
      capabilities = ["read"]
    }
    # The developer portal's GitLab token (developer-hub and the environment expiry job).
    path "secret/data/backstage" {
      capabilities = ["read"]
    }
    # A fresh AppRole secret ID for cert-manager (ClusterGenerator vault-cert-manager-secret-id).
    path "auth/approle/role/cert-manager/secret-id" {
      capabilities = ["update"]
    }
  EOT
}

resource "vault_policy" "admin" {
  name   = "admin"
  policy = <<-EOT
    path "sys/auth" {
      capabilities = ["read"]
    }
    path "sys/auth/*" {
      capabilities = ["create", "read", "update", "delete", "sudo"]
    }
    path "sys/mounts" {
      capabilities = ["read"]
    }
    path "sys/mounts/*" {
      capabilities = ["create", "read", "update", "delete"]
    }
    path "sys/policies/acl" {
      capabilities = ["list"]
    }
    path "sys/policies/acl/*" {
      capabilities = ["create", "read", "update", "delete", "list"]
    }
    path "auth/aws/*" {
      capabilities = ["create", "read", "update", "delete", "list"]
    }
    path "auth/token/create" {
      capabilities = ["create", "update"]
    }
    path "secret/*" {
      capabilities = ["create", "read", "update", "delete", "list"]
    }
    path "sys/generate-root/*" {
      capabilities = ["create", "read", "update", "delete", "sudo"]
    }
    path "sys/audit" {
      capabilities = ["read", "sudo"]
    }
    path "sys/audit/*" {
      capabilities = ["create", "read", "update", "delete", "sudo"]
    }
    path "auth/approle/*" {
      capabilities = ["create", "read", "update", "delete", "list"]
    }
    path "pki/*" {
      capabilities = ["create", "read", "update", "delete", "list", "sudo"]
    }
    path "pki_int/*" {
      capabilities = ["create", "read", "update", "delete", "list", "sudo"]
    }
  EOT
}

# The ESO role is recreated on every bring-up with the same name, so match the ARN,
# not the role's unique ID.
resource "vault_aws_auth_backend_role" "external_secrets" {
  backend                  = vault_auth_backend.aws.path
  role                     = "external-secrets"
  auth_type                = "iam"
  bound_iam_principal_arns = [local.eso_role_arn]
  resolve_aws_unique_ids   = false
  token_policies           = [vault_policy.external_secrets.name]
  token_ttl                = 3600
}

resource "vault_aws_auth_backend_role" "mark_admin" {
  backend                  = vault_auth_backend.aws.path
  role                     = "mark-admin"
  auth_type                = "iam"
  bound_iam_principal_arns = local.operator_user_arns
  resolve_aws_unique_ids   = false
  token_policies           = [vault_policy.admin.name]
  token_ttl                = 3600
  token_max_ttl            = 14400
}
