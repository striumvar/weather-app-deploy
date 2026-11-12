# The internal CA (decision 46): a root that only signs the intermediate, and an intermediate that
# issues certificates to cert-manager. Both keys stay in Vault, outside the cluster that is rebuilt
# on every bring-up. The admin policy must allow pki/* first (depends_on).
locals {
  vault_url = "https://${data.terraform_remote_state.permanent.outputs.service_private_ips.vault}:8200"
}

resource "vault_mount" "pki" {
  path                      = "pki"
  type                      = "pki"
  description               = "Amonsul internal root CA"
  default_lease_ttl_seconds = 3600
  max_lease_ttl_seconds     = 315360000 # 10 years

  depends_on = [vault_policy.admin]
}

resource "vault_pki_secret_backend_root_cert" "root" {
  backend     = vault_mount.pki.path
  type        = "internal"
  common_name = "Amonsul Internal Root CA"
  ttl         = "87600h"
  key_type    = "ec"
  key_bits    = 256
  issuer_name = "root"
}

resource "vault_mount" "pki_int" {
  path                      = "pki_int"
  type                      = "pki"
  description               = "Amonsul internal intermediate CA (cert-manager)"
  default_lease_ttl_seconds = 3600
  max_lease_ttl_seconds     = 157680000 # 5 years

  depends_on = [vault_policy.admin]
}

resource "vault_pki_secret_backend_intermediate_cert_request" "intermediate" {
  backend     = vault_mount.pki_int.path
  type        = "internal"
  common_name = "Amonsul Internal Intermediate CA"
  key_type    = "ec"
  key_bits    = 256
}

resource "vault_pki_secret_backend_root_sign_intermediate" "intermediate" {
  backend     = vault_mount.pki.path
  csr         = vault_pki_secret_backend_intermediate_cert_request.intermediate.csr
  common_name = "Amonsul Internal Intermediate CA"
  ttl         = "43800h"
  issuer_ref  = vault_pki_secret_backend_root_cert.root.issuer_id
}

resource "vault_pki_secret_backend_intermediate_set_signed" "intermediate" {
  backend     = vault_mount.pki_int.path
  certificate = vault_pki_secret_backend_root_sign_intermediate.intermediate.certificate_bundle
}

resource "vault_pki_secret_backend_config_urls" "intermediate" {
  backend                 = vault_mount.pki_int.path
  issuing_certificates    = ["${local.vault_url}/v1/pki_int/ca"]
  crl_distribution_points = ["${local.vault_url}/v1/pki_int/crl"]
}

# What cert-manager may ask for: in-cluster service names and names under amonsul.internal, 90 days
# at most (cert-manager renews at two thirds).
resource "vault_pki_secret_backend_role" "cert_manager" {
  backend            = vault_mount.pki_int.path
  name               = "cert-manager"
  allowed_domains    = ["svc.cluster.local", "amonsul.internal"]
  allow_subdomains   = true
  allow_bare_domains = false
  allow_ip_sans      = false
  enforce_hostnames  = true
  server_flag        = true
  client_flag        = false
  key_type           = "ec"
  key_bits           = 256
  max_ttl            = 7776000 # 90 days; Vault keeps seconds (a duration string shows as a change on every plan)

  depends_on = [vault_pki_secret_backend_intermediate_set_signed.intermediate]
}

resource "vault_policy" "cert_manager" {
  name   = "cert-manager"
  policy = <<-EOT
    path "pki_int/sign/cert-manager" {
      capabilities = ["create", "update"]
    }
    path "pki_int/issue/cert-manager" {
      capabilities = ["create", "update"]
    }
  EOT
}

# cert-manager logs in with AppRole: a fixed role ID (not secret) and a secret ID that only External
# Secrets can create (policy external-secrets), so no long-lived credential sits in Git or in state.
resource "vault_auth_backend" "approle" {
  type = "approle"
  path = "approle"

  depends_on = [vault_policy.admin]
}

resource "vault_approle_auth_backend_role" "cert_manager" {
  backend        = vault_auth_backend.approle.path
  role_name      = "cert-manager"
  role_id        = "cert-manager"
  token_policies = [vault_policy.cert_manager.name]
  token_ttl      = 1200
  token_max_ttl  = 3600
  # External Secrets fetches a new one every 12 hours; an unused one expires after a day.
  secret_id_ttl           = 86400
  secret_id_num_uses      = 0
  bind_secret_id          = true
  token_no_default_policy = false
}
