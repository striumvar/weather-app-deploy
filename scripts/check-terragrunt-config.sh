#!/usr/bin/env bash
# Allowlist check for the Terragrunt files under terraform/ (or the directory given as $1). Terragrunt
# configuration can run commands (run_cmd, hooks), fetch code, generate .tf files and assume roles, so
# only what this repo uses may appear: root.hcl with an S3 remote_state and download_dir, and units that
# include root.hcl (permanent also sets one input). Files are parsed with hcl2json, which evaluates nothing; never with terragrunt.
set -Eeuo pipefail

repo_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
terraform_dir=$(cd "${1:-$repo_root/terraform}" && pwd)
for command_name in hcl2json jq; do
  command -v "$command_name" >/dev/null || { echo "ERROR: $command_name is required" >&2; exit 1; }
done

status=0
fail() { echo "FAIL: $*" >&2; status=1; }

# Every function called anywhere in a file (strings and object keys), one name per line.
# In HCL a name directly followed by "(" is always a function call.
functions_used='[(.. | strings), (.. | objects | keys[])]
  | [.[] | scan("[A-Za-z_][A-Za-z0-9_-]*\\s*\\(")] | map(sub("\\s*\\($"; "")) | unique[]'
allowed_functions=' get_env path_relative_to_include find_in_parent_folders get_terragrunt_dir '

# get_env may read HOME only (download_dir).
other_env='[.. | strings | gsub("get_env\\(\"HOME\"\\)"; "") | select(test("get_env"))] | length > 0'

root_rules='def only($allowed): (keys - $allowed) == [];
  (if only(["download_dir", "remote_state"]) then empty
   else "top level may only hold download_dir and remote_state, found: \(keys | join(", "))" end),
  (if has("remote_state") | not then "remote_state is missing"
   elif (.remote_state | type) != "array" or (.remote_state | length) != 1 then "remote_state must be one block"
   else .remote_state[0]
     | (if only(["backend", "config", "generate"]) then empty
        else "remote_state may only hold backend, config and generate" end),
       (if .backend == "s3" then empty else "remote_state backend must be s3" end),
       (if (.config | type) == "object" and (.config | only(["bucket", "encrypt", "key", "region", "use_lockfile"]))
        then empty else "remote_state config may only hold bucket, encrypt, key, region and use_lockfile" end),
       (if .generate == {"path": "backend.tf", "if_exists": "overwrite_terragrunt"} then empty
        else "remote_state generate must be exactly path = backend.tf, if_exists = overwrite_terragrunt" end)
   end)'

# A unit: the include of root.hcl, plus permanent's one input (services.tf reads jenkins/, outside the
# unit directory that Terragrunt copies into its cache).
unit_rules='(if del(.inputs) == {"include": {"root": [{"path": "${find_in_parent_folders(\"root.hcl\")}"}]}} then empty
   else "a unit may only hold: include \"root\" { path = find_in_parent_folders(\"root.hcl\") }, and inputs" end),
  (if has("inputs") and (.inputs == {"jenkins_files_dir": "${get_terragrunt_dir()}/../../jenkins"} | not)
   then "inputs may only be: jenkins_files_dir = \"${get_terragrunt_dir()}/../../jenkins\"" else empty end)'

# Without it, find_in_parent_folders would keep searching upwards and use a root.hcl this check never saw.
[[ -f $terraform_dir/root.hcl ]] || fail "root.hcl is missing from $terraform_dir"

while IFS= read -r -d '' file; do
  name=${file#"$terraform_dir"/}
  case $file in
    */root.hcl) rules=$root_rules ;;
    */terragrunt.hcl) rules=$unit_rules ;;
    *) fail "$name: only root.hcl and terragrunt.hcl are allowed (no other .hcl or .hcl.json)"; continue ;;
  esac
  json=$(hcl2json "$file") || { fail "$name: hcl2json could not parse it"; continue; }
  problems=$(jq -r "$rules" <<<"$json") || { fail "$name: could not be checked"; continue; }
  functions=$(jq -r "$functions_used" <<<"$json") || { fail "$name: could not be checked"; continue; }
  while IFS= read -r problem; do
    if [[ -n $problem ]]; then fail "$name: $problem"; fi
  done <<<"$problems"
  while IFS= read -r function_name; do
    if [[ -n $function_name && $allowed_functions != *" $function_name "* ]]; then
      fail "$name: function $function_name() is not allowed"
    fi
  done <<<"$functions"
  if jq -e "$other_env" <<<"$json" >/dev/null; then fail "$name: get_env may only read HOME"; fi
done < <(find "$terraform_dir" \( -name .terraform -o -name .terragrunt-cache \) -prune -o \
  \( -name '*.hcl' -o -name '*.hcl.json' \) ! -name .terraform.lock.hcl ! -name '*.tftest.hcl' -print0)

[[ $status == 0 ]] && echo "Terragrunt configuration passes the allowlist."
exit $status
