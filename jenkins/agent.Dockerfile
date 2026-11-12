# Image for the app pipeline (tools-v3): tests, scans, chart checks, image tagging and signing, and the
# browser for the smoke test. It builds no images (kaniko does, scripts/build-kaniko-image.sh), so it
# runs unprivileged. Base image by digest; every download is checked before it is installed.
FROM fedora:43@sha256:f01112b9a1f1d0504ad962d9adfa401425033f8ab067e0a821904ebdde5b8ca5

ARG KUBECTL_VERSION=1.34.0
ARG GITLEAKS_VERSION=8.30.1
ARG TRIVY_VERSION=0.73.0
ARG COSIGN_VERSION=2.6.4
# The Helm version Argo CD v3.4.5 renders charts with (hack/tool-versions.sh), so CI renders the same.
ARG HELM_VERSION=3.19.4
ARG KUBECONFORM_VERSION=0.7.0

# python3.12 matches the app image, so unit tests run on the Python the app ships with.
# skopeo reads image labels in ECR without a container engine.
RUN dnf install -y -q \
        --setopt=install_weak_deps=False \
        --setopt=fedora-cisco-openh264.skip_if_unavailable=True \
        chromium \
        chromedriver \
        curl \
        git \
        jq \
        python3-pip \
        python3.12 \
        skopeo \
        tar \
        unzip \
    && rm -rf /var/cache/dnf \
    && git config --system --add safe.directory '*'

# AWS publishes no checksum file for the AWS CLI. This file holds the zip name and sha256, recorded
# after checking the zip's PGP signature (AWS CLI Team key FB5DB77FD5C118B80511ADA8A6310ACC4672475C).
COPY jenkins/awscli-exe-linux-x86_64.sha256 /usr/local/share/amonsul/

# The other tools are checked against their publisher's checksum files.
RUN work_dir="$(mktemp -d)" && cd "$work_dir" \
    && fetch() { curl --fail --show-error --silent --location --remote-name "$1"; } \
    && check() { grep " $1\$" "$2" | sha256sum -c -; } \
    && awscli_zip="$(awk '{print $2}' /usr/local/share/amonsul/awscli-exe-linux-x86_64.sha256)" \
    && fetch "https://awscli.amazonaws.com/$awscli_zip" \
    && sha256sum -c /usr/local/share/amonsul/awscli-exe-linux-x86_64.sha256 \
    && unzip -q "$awscli_zip" && ./aws/install \
    && fetch "https://dl.k8s.io/release/v${KUBECTL_VERSION}/bin/linux/amd64/kubectl" \
    && fetch "https://dl.k8s.io/release/v${KUBECTL_VERSION}/bin/linux/amd64/kubectl.sha256" \
    && echo "$(cat kubectl.sha256)  kubectl" | sha256sum -c - \
    && install -m 0755 kubectl /usr/local/bin/kubectl \
    && fetch "https://get.helm.sh/helm-v${HELM_VERSION}-linux-amd64.tar.gz" \
    && fetch "https://get.helm.sh/helm-v${HELM_VERSION}-linux-amd64.tar.gz.sha256sum" \
    && sha256sum -c "helm-v${HELM_VERSION}-linux-amd64.tar.gz.sha256sum" \
    && tar -xzf "helm-v${HELM_VERSION}-linux-amd64.tar.gz" --strip-components=1 -C /usr/local/bin linux-amd64/helm \
    && fetch "https://github.com/yannh/kubeconform/releases/download/v${KUBECONFORM_VERSION}/kubeconform-linux-amd64.tar.gz" \
    && fetch "https://github.com/yannh/kubeconform/releases/download/v${KUBECONFORM_VERSION}/CHECKSUMS" \
    && check kubeconform-linux-amd64.tar.gz CHECKSUMS \
    && tar -xzf kubeconform-linux-amd64.tar.gz -C /usr/local/bin kubeconform \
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
    && chmod 0755 /usr/local/bin/gitleaks /usr/local/bin/trivy /usr/local/bin/helm /usr/local/bin/kubeconform \
    && cd / && rm -rf "$work_dir" \
    && python3.12 -m venv /tmp/venv-check && rm -rf /tmp/venv-check \
    && command -v aws kubectl helm kubeconform python3 python3.12 chromium chromedriver skopeo gitleaks trivy cosign \
    && helm version --short && python3.12 --version && aws --version

# Unprivileged: the pod runs it as uid 1000 (the Jenkins agent user).
RUN useradd --uid 1000 --create-home jenkins
USER 1000

CMD ["cat"]
