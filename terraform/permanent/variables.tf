variable "region" {
  description = "AWS region used by both Terraform stacks."
  type        = string
  default     = "us-east-1"
}

variable "project_prefix" {
  description = "Prefix used for every Amonsul resource."
  type        = string
  default     = "amonsul-eks"

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{2,20}$", var.project_prefix))
    error_message = "project_prefix: lower-case letters, digits and dashes, 3 to 21 characters (it is part of bucket and role names)."
  }
}

variable "domain_name" {
  description = "Public Route 53 zone used by the application and service UIs."
  type        = string
  default     = "amonsul.org"
}

variable "vpc_cidr" {
  type    = string
  default = "10.10.0.0/16"

  validation {
    condition     = can(cidrhost(var.vpc_cidr, 0))
    error_message = "vpc_cidr must be a CIDR block."
  }
}

variable "availability_zones" {
  description = "Two AZs are retained so EKS and public load balancers can span AZs."
  type        = list(string)
  default     = ["us-east-1a", "us-east-1b"]

  validation {
    condition     = length(var.availability_zones) == 2
    error_message = "Exactly two availability zones are required."
  }
}

variable "public_subnet_cidrs" {
  type    = list(string)
  default = ["10.10.1.0/24", "10.10.3.0/24"]

  validation {
    condition     = length(var.public_subnet_cidrs) == 2
    error_message = "Exactly two public subnet CIDRs are required."
  }

  validation {
    condition     = alltrue([for cidr in var.public_subnet_cidrs : can(cidrhost(cidr, 0))])
    error_message = "public_subnet_cidrs must be CIDR blocks."
  }
}

variable "private_subnet_cidrs" {
  description = "All permanent EC2s use the first subnet; EKS uses both."
  type        = list(string)
  default     = ["10.10.2.0/24", "10.10.4.0/24"]

  validation {
    condition     = length(var.private_subnet_cidrs) == 2
    error_message = "Exactly two private subnet CIDRs are required."
  }

  validation {
    condition     = alltrue([for cidr in var.private_subnet_cidrs : can(cidrhost(cidr, 0))])
    error_message = "private_subnet_cidrs must be CIDR blocks."
  }
}

variable "public_ui_cidrs" {
  description = "CIDRs allowed to reach GitLab, Jenkins, and Grafana through HTTPS."
  type        = list(string)
  default     = []

  validation {
    condition     = alltrue([for cidr in var.public_ui_cidrs : can(cidrhost(cidr, 0))])
    error_message = "public_ui_cidrs must be CIDR blocks (an address is x.x.x.x/32)."
  }
}

variable "gitlab_volume_id" {
  description = "Existing retained GitLab data volume in the first AZ."
  type        = string
  default     = "vol-083b684393621b1ac"

  validation {
    condition     = can(regex("^vol-[0-9a-f]{8,17}$", var.gitlab_volume_id))
    error_message = "gitlab_volume_id must be an EBS volume ID (vol-...)."
  }
}

variable "vault_volume_id" {
  description = "Existing retained Vault data volume in the first AZ."
  type        = string
  default     = "vol-0de3b9ea7b6976d83"

  validation {
    condition     = can(regex("^vol-[0-9a-f]{8,17}$", var.vault_volume_id))
    error_message = "vault_volume_id must be an EBS volume ID (vol-...)."
  }
}

variable "vault_kms_key_id" {
  description = "Existing KMS key used by Vault auto-unseal."
  type        = string
  default     = "a586a10a-2745-49ad-9e8a-2f34ee637e60"
}

variable "service_instance_types" {
  description = "Instance sizes for the four permanent hosts."
  type        = map(string)
  default = {
    gitlab     = "t3.large"
    vault      = "t3.small"
    jenkins    = "t3.large"
    monitoring = "t3.large"
  }

  validation {
    condition = alltrue([
      for name in ["gitlab", "vault", "jenkins", "monitoring"] :
      contains(keys(var.service_instance_types), name)
    ])
    error_message = "service_instance_types must define gitlab, vault, jenkins, and monitoring."
  }
}

variable "service_root_volume_sizes" {
  description = "Encrypted root volume sizes in GiB. GitLab and Vault data remain on their retained EBS volumes."
  type        = map(number)
  default = {
    gitlab     = 30
    vault      = 20
    jenkins    = 50
    monitoring = 80
  }
}

variable "service_images" {
  description = "Container images of the permanent service hosts, pinned by digest (pulled at first boot)."
  type        = map(string)
  default = {
    gitlab = "gitlab/gitlab-ce:18.11.3-ce.0@sha256:49bd9fd166d8f82d443415c50aa65de2675a020b218c5949061db4b87442c7e1"
    vault  = "hashicorp/vault:2.0.3@sha256:a296a888b118615dc01d5f1a6846e6d4a7277946caaed5b447008fff5fe06b54"
  }

  validation {
    condition     = alltrue([for image in values(var.service_images) : can(regex("@sha256:[0-9a-f]{64}$", image))])
    error_message = "service_images must be pinned by digest (name:tag@sha256:...)."
  }
}

variable "edge_enabled" {
  description = "Create the billable edge: NAT gateway, its public IP, and the service ALB. Off unless set: amonsul up/down write it to operator.auto.tfvars.json."
  type        = bool
  default     = false
}

variable "waf_forecast_rate_limit" {
  description = "Maximum /forecast requests per client IP per 5 minutes on the Weather App hosts."
  type        = number
  default     = 100

  validation {
    condition     = var.waf_forecast_rate_limit >= 10
    error_message = "AWS WAF rate limits must be at least 10."
  }
}

variable "jenkins_volume_id" {
  description = "Retained EBS volume containing the Jenkins controller home"
  type        = string
  default     = "vol-08432a098ec564562"

  validation {
    condition     = can(regex("^vol-[0-9a-f]{8,17}$", var.jenkins_volume_id))
    error_message = "jenkins_volume_id must be an EBS volume ID (vol-...)."
  }
}

variable "break_glass_signers" {
  description = "IAM users who may sign with the signing keys besides the pipeline roles (break-glass)."
  type        = list(string)
  default     = ["mark-cli"]

  validation {
    condition     = length(var.break_glass_signers) > 0
    error_message = "Keep at least one break-glass signer: without one, a lost pipeline role means no signatures."
  }
}

variable "jenkins_files_dir" {
  description = "The repository's jenkins/ directory (controller Dockerfile, plugins, CasC, AWS CLI checksum). Terragrunt passes an absolute path, because it runs a copy of this directory; the default is relative to terraform/permanent."
  type        = string
  default     = "../../jenkins"
}
