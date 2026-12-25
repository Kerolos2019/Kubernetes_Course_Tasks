#!/usr/bin/env bash
# Cleanup.
#   bash scripts/99-cleanup.sh          -> delete the app objects, keep the cluster
#   bash scripts/99-cleanup.sh --all    -> also delete the whole Minikube cluster (and the model cache)
set -u
cd "$(dirname "$0")/.." || exit 1
kubectl delete -f manifests/troubleshooting/ --ignore-not-found
kubectl delete job gpu-burn-1 gpu-burn-2 -n ai-inference --ignore-not-found
kubectl delete -f manifests/common/50-ingress.yaml -f manifests/common/40-service.yaml --ignore-not-found
kubectl delete deploy vllm -n ai-inference --ignore-not-found
kubectl delete -f manifests/common/20-kueue-queues.yaml --ignore-not-found
kubectl delete -f manifests/common/10-storage.yaml -f manifests/common/00-namespace.yaml --ignore-not-found

if [ "${1:-}" = "--all" ]; then
  helm uninstall nvdp -n nvidia-device-plugin 2>/dev/null || true
  minikube delete
  echo
  echo "Cluster deleted. On AWS, now TERMINATE the EC2 instance and check that its EBS volume is gone:"
  echo "  EC2 -> Instances -> Terminate;  EC2 -> Volumes (must be empty);  Billing -> Bills."
fi
