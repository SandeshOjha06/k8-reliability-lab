#!/usr/bin/env bash
# down.sh: delete the lab VMs and the lab kubeconfig. Usage: down.sh [-y]
set -euo pipefail

VMS=(lab-cp lab-w1 lab-w2)
KUBECONFIG_OUT="$HOME/.kube/k8s-reliability-lab.conf"

if [ "${1:-}" != "-y" ]; then
  read -r -p "Delete ${VMS[*]} and $KUBECONFIG_OUT? [y/N] " answer
  [ "$answer" = "y" ] || { echo "aborted"; exit 1; }
fi

for vm in "${VMS[@]}"; do
  if multipass info "$vm" >/dev/null 2>&1; then
    multipass delete --purge "$vm"
    echo "deleted $vm"
  else
    echo "$vm not present"
  fi
done
rm -f "$KUBECONFIG_OUT"
