#!/usr/bin/env bash
# Phase 5 - call the OpenAI-compatible API THROUGH THE INGRESS (not port-forward).
# Usage: bash scripts/05-test-inference.sh "Your question"
set -euo pipefail
PROMPT=${1:-"In one sentence, what is Kubernetes?"}
IP=$(minikube ip)

echo "== Ingress address: $IP  (host header: vllm.local)"
kubectl get ingress -n ai-inference

echo; echo "== GET /v1/models"
curl -s --resolve "vllm.local:80:$IP" http://vllm.local/v1/models; echo

echo; echo "== POST /v1/chat/completions"
curl -s --resolve "vllm.local:80:$IP" http://vllm.local/v1/chat/completions \
  -H "Content-Type: application/json" \
  -d "{\"model\": \"qwen\", \"max_tokens\": 100, \"temperature\": 0.2,
       \"messages\": [{\"role\": \"user\", \"content\": \"$PROMPT\"}]}" \
  | python3 -m json.tool
