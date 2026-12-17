#!/usr/bin/env bash
# up.sh: build the 3-VM kubeadm lab cluster from nothing.
set -euo pipefail
umask 077   # any file this script creates is private to you

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CP=lab-cp
WORKERS=(lab-w1 lab-w2)
IMAGE=24.04            # named explicitly: Multipass's default "lts" is now 26.04
CPUS=2
CP_MEM=2G;  CP_DISK=10G
WORKER_MEM=2560M;  WORKER_DISK=15G
POD_CIDR=10.244.0.0/16
FLANNEL_VERSION=v0.28.11
FLANNEL_URL="https://github.com/flannel-io/flannel/releases/download/${FLANNEL_VERSION}/kube-flannel.yml"
KUBECONFIG_OUT="$HOME/.kube/k8s-reliability-lab.conf"
MIN_AVAIL_MIB=8000     # host memory gate (a judgment, not a measured limit)
MIN_FREE_GB=40

log() { printf '==> %s\n' "$*"; }
die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

log "preflight"
command -v kubectl >/dev/null || die "kubectl not found on the host"
for vm in "$CP" "${WORKERS[@]}"; do
  if multipass info "$vm" >/dev/null 2>&1; then
    die "$vm already exists; run down.sh first"
  fi
done
avail=$(awk '/MemAvailable/ {print int($2/1024)}' /proc/meminfo)
[ "$avail" -ge "$MIN_AVAIL_MIB" ] || die "only ${avail} MiB available, need ${MIN_AVAIL_MIB}; close the browsers"
free_gb=$(df -BG --output=avail / | tail -n 1 | tr -dc '0-9')
[ "$free_gb" -ge "$MIN_FREE_GB" ] || die "only ${free_gb} GB free on /, need ${MIN_FREE_GB}"

log "launching VMs"
multipass launch "$IMAGE" --name "$CP" --cpus "$CPUS" --memory "$CP_MEM" --disk "$CP_DISK"
for w in "${WORKERS[@]}"; do
  multipass launch "$IMAGE" --name "$w" --cpus "$CPUS" --memory "$WORKER_MEM" --disk "$WORKER_DISK"
done

for vm in "$CP" "${WORKERS[@]}"; do
  log "preparing $vm"
  # Wait for first-boot work; prep-node.sh also retries apt if the lock is held.
  multipass exec "$vm" -- cloud-init status --wait >/dev/null || true
  multipass transfer "$HERE/prep-node.sh" "$vm:/tmp/prep-node.sh"
  if ! multipass exec "$vm" -- sudo bash /tmp/prep-node.sh >"$TMP/prep-$vm.log" 2>&1; then
    tail -n 20 "$TMP/prep-$vm.log" >&2
    die "prep-node.sh failed on $vm"
  fi
  grep '^==>' "$TMP/prep-$vm.log"
done

CP_IP=$(multipass exec "$CP" -- ip -4 route get 1.1.1.1 | sed -n 's/.* src \([0-9.]*\).*/\1/p')
[ -n "$CP_IP" ] || die "could not determine the control-plane IP"

log "kubeadm init on $CP ($CP_IP)"
# Output goes to a private file on the VM and is never printed: it contains a token.
if ! multipass exec "$CP" -- sudo bash -c "umask 077; kubeadm init --apiserver-advertise-address=$CP_IP --pod-network-cidr=$POD_CIDR > /root/kubeadm-init.log 2>&1"; then
  multipass exec "$CP" -- sudo grep -i -E 'error|fail' /root/kubeadm-init.log | head -n 10 >&2 || true
  die "kubeadm init failed"
fi
multipass exec "$CP" -- sudo rm -f /root/kubeadm-init.log

log "writing the lab kubeconfig to $KUBECONFIG_OUT"
mkdir -p "$(dirname "$KUBECONFIG_OUT")"
multipass exec "$CP" -- sudo cat /etc/kubernetes/admin.conf > "$KUBECONFIG_OUT"
chmod 600 "$KUBECONFIG_OUT"
export KUBECONFIG="$KUBECONFIG_OUT"   # applies to this script only

log "installing Flannel ${FLANNEL_VERSION}"
curl -fsSL -o "$TMP/kube-flannel.yml" "$FLANNEL_URL"
grep -q "\"Network\": \"$POD_CIDR\"" "$TMP/kube-flannel.yml" || die "Flannel manifest network is not $POD_CIDR"
kubectl apply -f "$TMP/kube-flannel.yml" >/dev/null

log "joining workers"
multipass exec "$CP" -- sudo kubeadm token create --print-join-command > "$TMP/join.sh"
for w in "${WORKERS[@]}"; do
  multipass transfer "$TMP/join.sh" "$w:/tmp/join.sh"
  if ! multipass exec "$w" -- sudo bash -c 'umask 077; bash /tmp/join.sh > /root/join.log 2>&1; rc=$?; rm -f /tmp/join.sh; exit $rc'; then
    multipass exec "$w" -- sudo grep -i -E 'error|fail' /root/join.log | head -n 10 >&2 || true
    die "join failed on $w"
  fi
  multipass exec "$w" -- sudo rm -f /root/join.log
done

log "waiting for all nodes to be Ready"
kubectl wait --for=condition=Ready node --all --timeout=300s >/dev/null

log "deleting the bootstrap tokens (names only)"
for s in $(kubectl -n kube-system get secret --field-selector type=bootstrap.kubernetes.io/token -o name); do
  kubectl -n kube-system delete "$s" >/dev/null
done

log "done in ${SECONDS}s"
kubectl get nodes -o wide
