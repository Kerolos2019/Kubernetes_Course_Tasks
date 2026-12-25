#!/usr/bin/env bash
# Phase 3 - install Kueue (pinned release).
# --server-side: Kueue's CRDs are too large for a normal client-side apply.
set -euo pipefail
KUEUE_VERSION=v0.21.2
kubectl apply --server-side -f "https://github.com/kubernetes-sigs/kueue/releases/download/${KUEUE_VERSION}/manifests.yaml"
kubectl -n kueue-system rollout status deploy/kueue-controller-manager --timeout=300s
# The webhook needs a few seconds after the Pod is Ready before it accepts requests
sleep 15
kubectl get pods -n kueue-system
