# Image for the Terraform pipeline only: no container build tools, no browser, non-root.
# Base image by digest; every download is checked before it is installed.
FROM debian:13-slim@sha256:f6b08b09a05725f9431502d3b5714f5c4576e82c1a84fa1debe0c24a7e0c3ec4

ARG TERRAFORM_VERSION=1.15.6
ARG TFLINT_VERSION=0.64.0
ARG GITLEAKS_VERSION=8.30.1
ARG TRIVY_VERSION=0.73.0
ARG COSIGN_VERSION=2.6.4
ARG HCL2JSON_VERSION=0.6.9
ARG TERRAGRUNT_VERSION=1.2.1

RUN apt-get update \
    && apt-get install -y --no-install-recommends ca-certificates curl git jq unzip \
    && rm -rf /var/lib/apt/lists/* \
    && git config --system --add safe.directory '*'

# AWS CLI zip name and sha256, recorded after a PGP check; see jenkins/agent.Dockerfile.
COPY jenkins/awscli-exe-linux-x86_64.sha256 /usr/local/share/amonsul/

# Each tool is checked against its publisher's checksum file before it is installed.
RUN work_dir="$(mktemp -d)" && cd "$work_dir" \
    && fetch() { curl --fail --show-error --silent --location --remote-name "$1"; } \
    && check() { grep " $1\$" "$2" | sha256sum -c -; } \
    && fetch "https://releases.hashicorp.com/terraform/${TERRAFORM_VERSION}/terraform_${TERRAFORM_VERSION}_linux_amd64.zip" \
    && fetch "https://releases.hashicorp.com/terraform/${TERRAFORM_VERSION}/terraform_${TERRAFORM_VERSION}_SHA256SUMS" \
    && check "terraform_${TERRAFORM_VERSION}_linux_amd64.zip" "terraform_${TERRAFORM_VERSION}_SHA256SUMS" \
    && unzip -q "terraform_${TERRAFORM_VERSION}_linux_amd64.zip" terraform -d /usr/local/bin \
    && fetch "https://github.com/terraform-linters/tflint/releases/download/v${TFLINT_VERSION}/tflint_linux_amd64.zip" \
    && fetch "https://github.com/terraform-linters/tflint/releases/download/v${TFLINT_VERSION}/checksums.txt" \
    && check tflint_linux_amd64.zip checksums.txt \
    && unzip -q tflint_linux_amd64.zip tflint -d /usr/local/bin \
    && fetch "https://github.com/gitleaks/gitleaks/releases/download/v${GITLEAKS_VERSION}/gitleaks_${GITLEAKS_VERSION}_linux_x64.tar.gz" \
    && fetch "https://github.com/gitleaks/gitleaks/releases/download/v${GITLEAKS_VERSION}/gitleaks_${GITLEAKS_VERSION}_checksums.txt" \
    && check "gitleaks_${GITLEAKS_VERSION}_linux_x64.tar.gz" "gitleaks_${GITLEAKS_VERSION}_checksums.txt" \
    && tar -xzf "gitleaks_${GITLEAKS_VERSION}_linux_x64.tar.gz" -C /usr/local/bin gitleaks \
    && fetch "https://github.com/aquasecurity/trivy/releases/download/v${TRIVY_VERSION}/trivy_${TRIVY_VERSION}_Linux-64bit.tar.gz" \
    && fetch "https://github.com/aquasecurity/trivy/releases/download/v${TRIVY_VERSION}/trivy_${TRIVY_VERSION}_checksums.txt" \
    && check "trivy_${TRIVY_VERSION}_Linux-64bit.tar.gz" "trivy_${TRIVY_VERSION}_checksums.txt" \
    && tar -xzf "trivy_${TRIVY_VERSION}_Linux-64bit.tar.gz" -C /usr/local/bin trivy \
    && fetch "https://github.com/sigstore/cosign/releases/download/v${COSIGN_VERSION}/cosign-linux-amd64" \
    && fetch "https://github.com/sigstore/cosign/releases/download/v${COSIGN_VERSION}/cosign_checksums.txt" \
    && check cosign-linux-amd64 cosign_checksums.txt \
    && install -m 0755 cosign-linux-amd64 /usr/local/bin/cosign \
    && fetch "https://github.com/tmccombs/hcl2json/releases/download/v${HCL2JSON_VERSION}/hcl2json_linux_amd64" \
    && fetch "https://github.com/tmccombs/hcl2json/releases/download/v${HCL2JSON_VERSION}/hcl2json_${HCL2JSON_VERSION}_checksums.txt" \
    && check hcl2json_linux_amd64 "hcl2json_${HCL2JSON_VERSION}_checksums.txt" \
    && install -m 0755 hcl2json_linux_amd64 /usr/local/bin/hcl2json \
    && fetch "https://github.com/gruntwork-io/terragrunt/releases/download/v${TERRAGRUNT_VERSION}/terragrunt_linux_amd64" \
    && fetch "https://github.com/gruntwork-io/terragrunt/releases/download/v${TERRAGRUNT_VERSION}/SHA256SUMS" \
    && check terragrunt_linux_amd64 SHA256SUMS \
    && install -m 0755 terragrunt_linux_amd64 /usr/local/bin/terragrunt \
    && awscli_zip="$(awk '{print $2}' /usr/local/share/amonsul/awscli-exe-linux-x86_64.sha256)" \
    && fetch "https://awscli.amazonaws.com/$awscli_zip" \
    && sha256sum -c /usr/local/share/amonsul/awscli-exe-linux-x86_64.sha256 \
    && unzip -q "$awscli_zip" && ./aws/install \
    && chmod 0755 /usr/local/bin/terraform /usr/local/bin/tflint /usr/local/bin/gitleaks /usr/local/bin/trivy \
    && cd / && rm -rf "$work_dir" \
    && terraform version && tflint --version && gitleaks version && trivy --version && cosign version && hcl2json -version && terragrunt --version && aws --version

RUN useradd --uid 1000 --create-home runner
USER 1000

CMD ["cat"]
