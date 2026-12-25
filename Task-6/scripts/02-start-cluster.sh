#!/usr/bin/env bash
# Phase 2 - start Minikube, enable NGINX Ingress, expose the GPU with time-slicing.
#
# Usage:  MODE=gpu bash scripts/02-start-cluster.sh     (default, real NVIDIA GPU)
#         MODE=cpu bash scripts/02-start-cluster.sh     (fallback, simulated GPU resource)
set -euo pipefail
MODE=${MODE:-gpu}
cd "$(dirname "$0")/.."

if [ "$MODE" = gpu ]; then
  # --gpus all: Minikube passes the host GPU into its node container (docker driver only)
  minikube start --driver=docker --container-runtime=docker --gpus=all --cpus=4 --memory=12g --disk-size=80g
  # Minikube auto-enables its own device plugin, which has no time-slicing option.
  # Turn it off and install NVIDIA's Helm chart instead.
  minikube addons disable nvidia-device-plugin || true
else
  minikube start --driver=docker --container-runtime=docker --cpus=4 --memory=10g --disk-size=60g
fi

minikube addons enable ingress            # ingress-nginx controller (namespace ingress-nginx)

NODE=$(kubectl get nodes -o jsonpath='{.items[0].metadata.name}')

if [ "$MODE" = gpu ]; then
  kubectl label node "$NODE" nvidia.com/gpu.present=true --overwrite   # chart's node affinity needs it
  helm repo add nvdp https://nvidia.github.io/k8s-device-plugin >/dev/null 2>&1 || true
  helm repo update nvdp
  helm upgrade -i nvdp nvdp/nvidia-device-plugin \
    --namespace nvidia-device-plugin --create-namespace \
    --version 0.20.2 -f helm/nvidia-device-plugin-values.yaml --wait
else
  # SIMULATION: advertise 4 "nvidia.com/gpu" on the node without a device plugin
  # (Kubernetes "extended resource"). Nothing real stands behind it.
  kubectl patch node "$NODE" --subresource=status --type=json \
    -p '[{"op":"add","path":"/status/capacity/nvidia.com~1gpu","value":"4"}]'
fi

kubectl -n ingress-nginx rollout status deploy/ingress-nginx-controller --timeout=180s
echo; echo "== allocatable on $NODE (expect nvidia.com/gpu: 4)"
sleep 10
kubectl get node "$NODE" -o jsonpath='{.status.allocatable}'; echo
