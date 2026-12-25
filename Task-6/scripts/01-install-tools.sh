#!/usr/bin/env bash
# Phase 1 - install minikube, kubectl and helm (pinned versions).
# Usage: bash scripts/01-install-tools.sh
set -euo pipefail

MINIKUBE_VERSION=v1.39.0
cd /tmp

if ! command -v minikube >/dev/null; then
  curl -fsSLo minikube "https://github.com/kubernetes/minikube/releases/download/${MINIKUBE_VERSION}/minikube-linux-amd64"
  sudo install minikube /usr/local/bin/minikube && rm minikube
fi

if ! command -v kubectl >/dev/null; then
  KVER=$(curl -fsSL https://dl.k8s.io/release/stable.txt)
  curl -fsSLo kubectl "https://dl.k8s.io/release/${KVER}/bin/linux/amd64/kubectl"
  sudo install kubectl /usr/local/bin/kubectl && rm kubectl
fi

if ! command -v helm >/dev/null; then
  curl -fsSL https://raw.githubusercontent.com/helm/helm/main/scripts/get-helm-3 | bash
fi

minikube version --short
kubectl version --client
helm version --short
