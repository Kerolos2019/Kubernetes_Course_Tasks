#!/usr/bin/env bash
# Phase 7 - one command per acceptance criterion, for screenshots and the video.
set -u
NS=ai-inference
NODE=$(kubectl get nodes -o jsonpath='{.items[0].metadata.name}')
hr(){ echo; echo "================ $* ================"; }

hr "1. GPU allocation: node allocatable"
kubectl get node "$NODE" -o jsonpath='{.status.allocatable}'; echo
kubectl describe node "$NODE" | grep -A8 "Allocated resources" | grep -E "Resource|nvidia"

hr "1. vLLM Pod requests nvidia.com/gpu"
kubectl get deploy vllm -n $NS -o jsonpath='{.spec.template.spec.containers[0].resources}'; echo

hr "2. Time-slicing: Pods using the GPU right now"
kubectl get pods -n $NS -o wide
kubectl get pods -n nvidia-device-plugin 2>/dev/null

hr "3. Inference through the Ingress"
bash "$(dirname "$0")/05-test-inference.sh" "Say hello in Arabic and English." | tail -25

hr "4. Service endpoints"
kubectl get endpointslices -n $NS -l kubernetes.io/service-name=vllm

hr "5. Storage"
kubectl get pv model-cache-pv; kubectl get pvc -n $NS
kubectl exec -n $NS deploy/vllm -- du -sh /root/.cache/huggingface/hub 2>/dev/null

hr "6. Probes"
kubectl get deploy vllm -n $NS -o jsonpath='{range .spec.template.spec.containers[0]}startup: {.startupProbe.httpGet.path}{"\n"}readiness: {.readinessProbe.httpGet.path}{"\n"}liveness: {.livenessProbe.httpGet.path}{"\n"}{end}'

hr "7. Kueue: queues and workloads"
kubectl get clusterqueue gpu-cluster-queue
kubectl get localqueue -n $NS
kubectl get workloads -n $NS
