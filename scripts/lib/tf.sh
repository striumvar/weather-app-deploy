# tf DIR ARGS...: runs one unit of terraform/ through Terragrunt (in a copy under root.hcl's download_dir,
# so plan files must be absolute paths outside DIR).
tf() {
  local dir=$1 tg_vars
  shift
  command -v terragrunt >/dev/null || { echo "ERROR: terragrunt is required" >&2; return 1; }
  # Terragrunt settings from the environment (TG_SOURCE, TG_IAM_ROLE, ...) would override the reviewed
  # configuration; the two below apply to this one command only.
  tg_vars=$(compgen -e | grep -E '^(TG_|TERRAGRUNT_)' || true)
  if [[ -n $tg_vars ]]; then
    echo "ERROR: unset these before running Terragrunt: $(paste -sd' ' <<<"$tg_vars")" >&2
    return 1
  fi
  TG_TF_PATH=terraform TG_TF_FORWARD_STDOUT=true terragrunt --working-dir "$dir" "$@"
}
