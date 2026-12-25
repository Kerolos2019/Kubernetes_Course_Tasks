#!/usr/bin/env bash
# The exact sequence run on KubeLabs (K3s Server "Large": 2 vCPU, 4 GB RAM, 16 GB disk, NO GPU).
# Run from the repo root. Each step can also be pasted on its own.
set -euo pipefail
NODE=$(kubectl get nodes -o jsonpath='{.items[0].metadata.name}')
NODE_IP=$(kubectl get node "$NODE" -o jsonpath='{.status.addresses[?(@.type=="InternalIP")].address}')
export KUBECONFIG=${KUBECONFIG:-/etc/rancher/k3s/k3s.yaml}   # helm needs it on K3s

# 1. Kueue
kubectl apply --server-side -f https://github.com/kubernetes-sigs/kueue/releases/download/v0.21.2/manifests.yaml
kubectl -n kueue-system rollout status deploy/kueue-controller-manager --timeout=300s

# 2. NGINX Ingress (bare-metal = NodePort, so it does not clash with K3s's Traefik on port 80)
kubectl apply -f https://raw.githubusercontent.com/kubernetes/ingress-nginx/controller-v1.15.1/deploy/static/provider/baremetal/deploy.yaml
kubectl -n ingress-nginx rollout status deploy/ingress-nginx-controller --timeout=180s
PORT=$(kubectl get svc -n ingress-nginx ingress-nginx-controller -o jsonpath='{.spec.ports[?(@.port==80)].nodePort}')

# 3. Simulated GPU: Fake GPU Operator (4 x Tesla-T4)
command -v helm >/dev/null || curl -fsSL https://raw.githubusercontent.com/helm/helm/main/scripts/get-helm-3 | bash
kubectl label node "$NODE" run.ai/simulated-gpu-node-pool=default --overwrite
kubectl create ns gpu-operator --dry-run=client -o yaml | kubectl apply -f -
kubectl label ns gpu-operator pod-security.kubernetes.io/enforce=privileged --overwrite
kubectl delete runtimeclass nvidia --ignore-not-found   # K3s pre-creates one; the chart needs its own (handler is immutable)
helm upgrade -i gpu-operator oci://ghcr.io/run-ai/fake-gpu-operator/fake-gpu-operator \
  -n gpu-operator --version 0.2.1 -f helm/fake-gpu-operator-values.yaml --wait --timeout 5m
kubectl get node "$NODE" -o jsonpath='{.status.capacity}'; echo

# 4. Namespace, PV/PVC, Kueue queues, Service, Ingress
kubectl apply -f manifests/common/00-namespace.yaml -f manifests/common/10-storage.yaml \
  -f manifests/common/20-kueue-queues.yaml -f manifests/common/40-service.yaml -f manifests/common/50-ingress.yaml

# 5. Qwen with llama.cpp (first start downloads the model into the PVC)
kubectl apply -f manifests/kubelabs/30-llamacpp-qwen-deployment.yaml
kubectl -n ai-inference rollout status deploy/vllm --timeout=600s

# 6. Inference through the Ingress
curl -s --resolve "vllm.local:$PORT:$NODE_IP" "http://vllm.local:$PORT/v1/chat/completions" \
  -H "Content-Type: application/json" \
  -d '{"model":"qwen","max_tokens":60,"messages":[{"role":"user","content":"In one sentence, what is Kubernetes?"}]}' \
  | python3 -c 'import json,sys; print(json.load(sys.stdin)["choices"][0]["message"]["content"])'

# 7. Persistence proof: forbid network access, restart, still Ready
kubectl patch deploy vllm -n ai-inference --type=json \
  -p '[{"op":"add","path":"/spec/template/spec/containers/0/args/-","value":"--offline"}]'
kubectl -n ai-inference rollout status deploy/vllm --timeout=300s

# 8. Kueue demo: quota 1 (demo only), two Jobs -> one admitted, one pending
kubectl scale deploy vllm -n ai-inference --replicas=0          # frees the quota the server uses
kubectl patch clusterqueue gpu-cluster-queue --type=json \
  -p '[{"op":"replace","path":"/spec/resourceGroups/0/flavors/0/resources/2/nominalQuota","value":1}]'
kubectl apply -f manifests/cpu/60-gpu-share-jobs.yaml
sleep 5; kubectl get workloads -n ai-inference
kubectl get -n ai-inference "$(kubectl get workloads -n ai-inference -o name | grep burn-2)" \
  -o jsonpath='{range .status.conditions[*]}{.type}: {.message}{"\n"}{end}' || true

# 9. Troubleshooting demo: scheduler-level Pending (5 GPUs requested, node has 4)
kubectl apply -f manifests/troubleshooting/too-many-gpus.yaml
sleep 5; kubectl describe pod too-many-gpus -n ai-inference | tail -4
