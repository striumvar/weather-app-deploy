include "root" {
  path = find_in_parent_folders("root.hcl")
}

# services.tf reads ../../jenkins, outside this unit, and Terragrunt runs a copy of this directory.
inputs = {
  jenkins_files_dir = "${get_terragrunt_dir()}/../../jenkins"
}
