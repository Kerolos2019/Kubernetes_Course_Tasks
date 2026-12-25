#!/usr/bin/env bash
# Phase 0 - check the host (the EC2 machine) BEFORE creating the cluster.
# Usage: bash scripts/00-host-check.sh
set -u

echo "== GPU and driver (needs NVIDIA driver >= 580 for the CUDA 13 vLLM image)"
nvidia-smi --query-gpu=name,memory.total,driver_version --format=csv || echo "!! nvidia-smi failed: no GPU/driver"

echo; echo "== Docker can see the GPU through the NVIDIA Container Toolkit"
docker run --rm --gpus all ubuntu:24.04 nvidia-smi -L || echo "!! docker cannot use the GPU"

echo; echo "== Docker's default runtime configuration for NVIDIA"
grep -A3 '"nvidia"' /etc/docker/daemon.json 2>/dev/null || echo "!! nvidia runtime not in /etc/docker/daemon.json -> run: sudo nvidia-ctk runtime configure --runtime=docker && sudo systemctl restart docker"

echo; echo "== bpf_jit_harden must be 0 for Minikube GPU support"
sysctl net.core.bpf_jit_harden

echo; echo "== CPU, RAM, disk"
nproc; free -h | head -2; df -h / | tail -1

echo; echo "== Can this user run docker without sudo? (Minikube refuses to run as root)"
id -nG | grep -qw docker && echo "yes, in docker group" || echo "!! run: sudo usermod -aG docker \$USER && newgrp docker"
