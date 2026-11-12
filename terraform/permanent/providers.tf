terraform {
  required_version = ">= 1.6"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
  }
}

provider "aws" {
  region = var.region

  default_tags {
    tags = {
      Project   = var.project_prefix
      ManagedBy = "terraform-permanent"
      # Every resource here outlives the cluster. The service hosts override it (permanent-service: the
      # lifecycle playbook finds them by it); root volumes take no default tags and set it themselves.
      Lifecycle = "permanent"
    }
  }
}
