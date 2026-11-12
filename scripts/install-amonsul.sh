#!/usr/bin/env bash
# Puts the amonsul command on the PATH (~/.local/bin). It needs aws, jq, terraform and terragrunt.
set -Eeuo pipefail

repo_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
bin_dir="$HOME/.local/bin"
mkdir -p "$bin_dir"
ln -sfn "$repo_root/scripts/amonsul" "$bin_dir/amonsul"
echo "Installed amonsul ($bin_dir/amonsul)."
