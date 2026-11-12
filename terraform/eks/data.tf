data "terraform_remote_state" "permanent" {
  backend = "s3"

  config = {
    bucket = "amonsul-eks-tfstate-235527546068"
    key    = "permanent/terraform.tfstate"
    region = "us-east-1"
  }
}

locals {
  project_prefix        = data.terraform_remote_state.permanent.outputs.project_prefix
  region                = data.terraform_remote_state.permanent.outputs.region
  cluster_name          = "${local.project_prefix}-cluster"
  vpc_id                = data.terraform_remote_state.permanent.outputs.vpc_id
  subnet_ids            = data.terraform_remote_state.permanent.outputs.private_subnet_ids
  operator_public_cidrs = data.terraform_remote_state.permanent.outputs.operator_public_cidrs
  service_cidr          = "172.20.0.0/16"
}

data "aws_caller_identity" "current" {}

data "aws_ecr_repository" "weather_app" {
  name = "${local.project_prefix}-weather-app"
}
