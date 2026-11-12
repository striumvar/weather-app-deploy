#!/usr/bin/env bash
# Checks every chart in gitops/charts the way Argo CD renders it: helm lint, helm template with the
# value files the Applications use (each environment overlay on its own), and kubeconform against the
# Kubernetes and CRD schemas. Also checks that every chart using amonsul-lib pins exactly the
# library's current version (a library bump changes both Chart.yaml files, decision in G6).
set -Eeuo pipefail

repo_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
kubernetes_version=${KUBERNETES_VERSION:-1.34.0}
crd_schemas='https://raw.githubusercontent.com/datreeio/CRDs-catalog/main/{{.Group}}/{{.ResourceKind}}_{{.ResourceAPIVersion}}.json'
for command_name in helm kubeconform; do
  command -v "$command_name" >/dev/null || { echo "ERROR: $command_name is required (tools-v3)" >&2; exit 1; }
done

# A copy: helm dependency update writes charts/ and Chart.lock next to each chart.
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cp -r "$repo_root/gitops" "$work/"
charts="$work/gitops/charts"
library_version=$(sed -n 's/^version:[[:space:]]*//p' "$charts/amonsul-lib/Chart.yaml")
status=0
fail() { echo "FAIL: $*" >&2; status=1; }

for chart in "$charts"/*/; do
  name=$(basename "$chart")
  if grep -Eq '^type:[[:space:]]*library' "$chart/Chart.yaml"; then
    helm lint --quiet "$chart" >/dev/null || fail "helm lint $name"
    continue
  fi

  pinned=$(awk '/- name: amonsul-lib/ {found = 1; next} found && /version:/ {print $2; exit}' "$chart/Chart.yaml")
  if [[ -n $pinned && $pinned != "$library_version" ]]; then
    fail "$name pins amonsul-lib $pinned; the library is $library_version"
  fi
  helm dependency update "$chart" >/dev/null || { fail "helm dependency update $name"; continue; }

  overlays=()
  for overlay in "$chart"/values-*.yaml; do [[ -f $overlay ]] && overlays+=("$overlay"); done
  [[ ${#overlays[@]} -gt 0 ]] || overlays=("")
  for overlay in "${overlays[@]}"; do
    label=$name
    values=(-f "$work/gitops/values/permanent.yaml" -f "$work/gitops/values/eks.yaml")
    if [[ -n $overlay ]]; then
      values+=(-f "$overlay")
      label="$name ($(basename "$overlay"))"
    fi
    helm lint --quiet "$chart" "${values[@]}" >/dev/null || { helm lint "$chart" "${values[@]}" >&2; fail "helm lint $label"; continue; }
    rendered=$(helm template "$name" "$chart" "${values[@]}") || { fail "helm template $label"; continue; }
    kubeconform -strict -summary -kubernetes-version "$kubernetes_version" \
      -schema-location default -schema-location "$crd_schemas" <<<"$rendered" || fail "kubeconform $label"
  done
done

[[ $status == 0 ]] && echo "All charts pass."
exit $status
