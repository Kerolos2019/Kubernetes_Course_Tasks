#!/usr/bin/env bash
# Phase 4 - deploy namespace, storage, Kueue queues, vLLM, Service, Ingress.
# Usage: MODE=gpu bash scripts/04-deploy.sh   (or MODE=cpu)
set -euo pipefail
MODE=${MODE:-gpu}
cd "$(dirname "$0")/.."

kubectl apply -f manifests/common/00-namespace.yaml
kubectl apply -f manifests/common/10-storage.yaml
kubectl apply -f manifests/common/20-kueue-queues.yaml
kubectl apply -f "manifests/$MODE/30-vllm-deployment.yaml"
kubectl apply -f manifests/common/40-service.yaml
kubectl apply -f manifests/common/50-ingress.yaml

kubectl get pv,pvc -n ai-inference
echo
echo "vLLM is starting. The first start downloads the image and the model (several minutes)."
echo "Watch it with:  kubectl get pods -n ai-inference -w"
echo "Logs:           kubectl logs -n ai-inference deploy/vllm -f"
