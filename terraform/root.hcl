remote_state {
  backend  = "s3"
  generate = { path = "backend.tf", if_exists = "overwrite_terragrunt" }
  config = {
    bucket       = "amonsul-eks-tfstate-235527546068"
    key          = "${path_relative_to_include()}/terraform.tfstate"
    region       = "us-east-1"
    encrypt      = true
    use_lockfile = true
  }
}

download_dir = "${get_env("HOME")}/.cache/terragrunt/${path_relative_to_include()}"
