#!/usr/bin/env bash
# prep-node.sh: prepare a fresh Ubuntu 24.04 VM as a Kubernetes node.
# Versions are pinned from the M1 build log, not "latest".
set -euo pipefail

apt_retry() {
  local n
  for n in $(seq 1 20); do
    if apt-get "$@"; then
      return 0
    fi
    echo "apt-get $1 failed (attempt $n), waiting"
    sleep 10
  done
  return 1
}

CONTAINERD_VERSION=2.3.8
RUNC_VERSION=1.6.0
RUNC_SHA256=84da88622bbfa6dcccf52262ef52e81847ff5831190be71fdc7db1358bd199a4
K8S_MINOR=v1.37
K8S_PKG_VERSION=1.37.4-1.1

echo "==> kernel modules and sysctl"
printf 'overlay\nbr_netfilter\n' > /etc/modules-load.d/k8s.conf
modprobe overlay
modprobe br_netfilter
printf 'net.bridge.bridge-nf-call-iptables = 1\nnet.bridge.bridge-nf-call-ip6tables = 1\nnet.ipv4.ip_forward = 1\n' > /etc/sysctl.d/k8s.conf
sysctl --system > /dev/null

echo "==> prerequisite packages"
export DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=a
apt_retry update
apt_retry install -y apt-transport-https ca-certificates curl gpg

echo "==> containerd ${CONTAINERD_VERSION}"
cd /tmp
curl --retry 10 --retry-delay 5 --retry-all-errors -fLO "https://github.com/containerd/containerd/releases/download/v${CONTAINERD_VERSION}/containerd-${CONTAINERD_VERSION}-linux-amd64.tar.gz"
curl --retry 10 --retry-delay 5 --retry-all-errors -fLO "https://github.com/containerd/containerd/releases/download/v${CONTAINERD_VERSION}/containerd-${CONTAINERD_VERSION}-linux-amd64.tar.gz.sha256sum"
sha256sum -c "containerd-${CONTAINERD_VERSION}-linux-amd64.tar.gz.sha256sum"
tar -xzf "containerd-${CONTAINERD_VERSION}-linux-amd64.tar.gz" -C /usr/local
mkdir -p /usr/local/lib/systemd/system
curl --retry 10 --retry-delay 5 --retry-all-errors -fL -o /usr/local/lib/systemd/system/containerd.service "https://raw.githubusercontent.com/containerd/containerd/v${CONTAINERD_VERSION}/containerd.service"

echo "==> runc ${RUNC_VERSION}"
curl --retry 10 --retry-delay 5 --retry-all-errors -fLO "https://github.com/opencontainers/runc/releases/download/v${RUNC_VERSION}/runc.amd64"
echo "${RUNC_SHA256}  runc.amd64" | sha256sum -c
install -m 755 runc.amd64 /usr/local/sbin/runc

echo "==> containerd config (SystemdCgroup = true)"
mkdir -p /etc/containerd
containerd config default > /etc/containerd/config.toml
sed -i 's/SystemdCgroup = false/SystemdCgroup = true/' /etc/containerd/config.toml
grep -c 'SystemdCgroup = true' /etc/containerd/config.toml
systemctl daemon-reload
systemctl enable --now containerd

echo "==> kubernetes packages ${K8S_PKG_VERSION}"
mkdir -p -m 755 /etc/apt/keyrings
curl --retry 10 --retry-delay 5 --retry-all-errors -fsSL "https://pkgs.k8s.io/core:/stable:/${K8S_MINOR}/deb/Release.key" | gpg --dearmor --yes -o /etc/apt/keyrings/kubernetes-apt-keyring.gpg
echo "deb [signed-by=/etc/apt/keyrings/kubernetes-apt-keyring.gpg] https://pkgs.k8s.io/core:/stable:/${K8S_MINOR}/deb/ /" > /etc/apt/sources.list.d/kubernetes.list
apt_retry update
apt_retry install -y "kubelet=${K8S_PKG_VERSION}" "kubeadm=${K8S_PKG_VERSION}" "kubectl=${K8S_PKG_VERSION}"
apt-mark hold kubelet kubeadm kubectl
systemctl enable kubelet

echo "==> done"
