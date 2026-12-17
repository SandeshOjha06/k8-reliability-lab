#!/usr/bin/env bash
# smoke-test.sh: pod-to-pod ping across the two workers (proves the overlay).
set -euo pipefail
export KUBECONFIG="${KUBECONFIG:-$HOME/.kube/k8s-reliability-lab.conf}"

TMP="$(mktemp -d)"
cleanup() {
  kubectl delete pod a-pod b-pod --ignore-not-found --wait=false >/dev/null 2>&1 || true
  rm -rf "$TMP"
}
trap cleanup EXIT

cat > "$TMP/nettest.yaml" <<'EOF'
apiVersion: v1
kind: Pod
metadata: {name: a-pod}
spec:
  nodeName: lab-w1
  containers: [{name: c, image: "busybox:1.36", command: ["sleep", "3600"]}]
---
apiVersion: v1
kind: Pod
metadata: {name: b-pod}
spec:
  nodeName: lab-w2
  containers: [{name: c, image: "busybox:1.36", command: ["sleep", "3600"]}]
EOF

kubectl apply -f "$TMP/nettest.yaml" >/dev/null
kubectl wait --for=condition=Ready pod/a-pod pod/b-pod --timeout=180s >/dev/null
B_IP=$(kubectl get pod b-pod -o jsonpath='{.status.podIP}')
echo "a-pod (lab-w1) -> b-pod (lab-w2) at $B_IP"
kubectl exec a-pod -- ping -c 3 "$B_IP" | tail -n 3
echo "PASS: cross-node ping"
