#!/usr/bin/env bash
# Prepares a single Ubuntu 24.04 node (WSL2 or a regular VM) for the project:
#   - Docker Engine  : building images locally
#   - k3s            : single-node Kubernetes (Traefik ingress, local-path storage, metrics-server)
#   - Helm           : deploying the application chart
#
# Usage (as root):   sudo ./infra/setup/setup-node.sh <linux-user>
# Idempotent: safe to run again.
set -euo pipefail

TARGET_USER="${1:-${SUDO_USER:-}}"
K3S_VERSION="${K3S_VERSION:-v1.37.2+k3s1}"   # pinned for reproducibility
HELM_VERSION="${HELM_VERSION:-v3.21.0}"

if [[ $EUID -ne 0 ]]; then echo "run as root (sudo)"; exit 1; fi
if [[ -z "$TARGET_USER" ]] || ! id "$TARGET_USER" >/dev/null 2>&1; then
  echo "usage: sudo $0 <existing-linux-user>"; exit 1
fi
USER_HOME="$(getent passwd "$TARGET_USER" | cut -d: -f6)"
log() { printf '\n==> %s\n' "$*"; }

log "Base packages"
apt-get update -y
apt-get install -y ca-certificates curl gnupg jq git make unzip

if grep -qi microsoft /proc/version; then
  log "WSL: do not append the Windows PATH (avoids picking up Docker Desktop's docker.exe / kubectl.exe)"
  if ! grep -q '^\[interop\]' /etc/wsl.conf 2>/dev/null; then
    printf '\n[interop]\nappendWindowsPath=false\n' >> /etc/wsl.conf
    echo "NOTE: run 'wsl --terminate <distro>' once afterwards for this to take effect"
  fi
fi

log "Docker Engine (official apt repository)"
# Check the package, not `command -v docker`: on WSL the Windows docker.exe can be on PATH.
if ! dpkg -s docker-ce >/dev/null 2>&1; then
  install -m 0755 -d /etc/apt/keyrings
  curl -fsSL https://download.docker.com/linux/ubuntu/gpg -o /etc/apt/keyrings/docker.asc
  chmod a+r /etc/apt/keyrings/docker.asc
  . /etc/os-release
  echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/ubuntu ${VERSION_CODENAME} stable" \
    > /etc/apt/sources.list.d/docker.list
  apt-get update -y
  apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
fi
systemctl enable --now docker
usermod -aG docker "$TARGET_USER"

log "k3s ${K3S_VERSION}"
# k3s reads /etc/rancher/k3s/config.yaml on every start.
# Feature gate: on k8s 1.37 with the systemd cgroup driver (seen on WSL2) the pod-level cgroup
# cpu.weight stays at the systemd default and the kubelet reports it as ~2.5 CPU per pod in
# pod status. The scheduler then sees the node as full and every pod with a CPU/memory request
# stays Pending with "Insufficient cpu". Disabling pod-level in-place resize reporting fixes it;
# per-container requests/limits keep working.
install -d -m 755 /etc/rancher/k3s
K3S_CONFIG_NEW="$(cat <<'EOF'
write-kubeconfig-mode: "0600"
kubelet-arg:
  - "feature-gates=InPlacePodLevelResourcesVerticalScaling=false"
kube-apiserver-arg:
  - "feature-gates=InPlacePodLevelResourcesVerticalScaling=false"
kube-scheduler-arg:
  - "feature-gates=InPlacePodLevelResourcesVerticalScaling=false"
kube-controller-manager-arg:
  - "feature-gates=InPlacePodLevelResourcesVerticalScaling=false"
EOF
)"
K3S_CONFIG_CHANGED=0
if [[ "$(cat /etc/rancher/k3s/config.yaml 2>/dev/null)" != "$K3S_CONFIG_NEW" ]]; then
  printf '%s\n' "$K3S_CONFIG_NEW" > /etc/rancher/k3s/config.yaml
  K3S_CONFIG_CHANGED=1
fi
if [[ ! -x /usr/local/bin/k3s ]]; then
  curl -sfL https://get.k3s.io | INSTALL_K3S_VERSION="$K3S_VERSION" sh -s -
elif [[ $K3S_CONFIG_CHANGED == 1 ]]; then
  systemctl restart k3s
fi
systemctl enable --now k3s

log "kubeconfig for ${TARGET_USER}"
install -d -m 700 -o "$TARGET_USER" -g "$TARGET_USER" "$USER_HOME/.kube"
install -m 600 -o "$TARGET_USER" -g "$TARGET_USER" /etc/rancher/k3s/k3s.yaml "$USER_HOME/.kube/config"
grep -q 'KUBECONFIG=' "$USER_HOME/.bashrc" || echo 'export KUBECONFIG=$HOME/.kube/config' >> "$USER_HOME/.bashrc"

log "Helm ${HELM_VERSION}"
if ! command -v helm >/dev/null || [[ "$(helm version --short 2>/dev/null)" != ${HELM_VERSION}* ]]; then
  tmp="$(mktemp -d)"
  curl -fsSL "https://get.helm.sh/helm-${HELM_VERSION}-linux-amd64.tar.gz" -o "$tmp/helm.tgz"
  curl -fsSL "https://get.helm.sh/helm-${HELM_VERSION}-linux-amd64.tar.gz.sha256sum" -o "$tmp/helm.sha256"
  (cd "$tmp" && echo "$(cut -d' ' -f1 helm.sha256)  helm.tgz" | sha256sum -c -)
  tar -xzf "$tmp/helm.tgz" -C "$tmp"
  install -m 0755 "$tmp/linux-amd64/helm" /usr/local/bin/helm
  rm -rf "$tmp"
fi

log "Waiting for the node to be Ready"
for _ in $(seq 1 60); do
  if k3s kubectl get nodes 2>/dev/null | grep -q ' Ready'; then break; fi
  sleep 5
done

log "Summary"
docker --version
k3s --version | head -1
helm version --short
k3s kubectl get nodes -o wide
echo
echo "Done. Open a NEW shell as ${TARGET_USER} (docker group + KUBECONFIG) and run: kubectl get pods -A"
