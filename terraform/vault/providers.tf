terraform {
  required_version = ">= 1.6"

  required_providers {
    vault = {
      source  = "hashicorp/vault"
      version = "~> 5.0"
    }
  }
}

# Reached through an SSM port forward to the vault host (port 8200), over TLS: the server certificate
# names 127.0.0.1 and is signed by the bootstrap CA in vault-ca.pem (scripts/create-vault-tls.sh).
# Logs in with the operator's AWS credentials (role mark-admin), no stored token.
# This provider does not read every AWS sign-in method; pass the credentials through the environment:
#   ( eval "$(aws configure export-credentials --format env)"; terragrunt --working-dir terraform/vault plan )
provider "vault" {
  address      = "https://127.0.0.1:8200"
  ca_cert_file = "${path.module}/vault-ca.pem"

  auth_login_aws {
    role       = "mark-admin"
    aws_region = "us-east-1"
  }
}
