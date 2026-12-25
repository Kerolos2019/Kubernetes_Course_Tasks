# GPU-Powered AI Inference on Kubernetes

> 🎥 **Explanation video:** **TODO: paste the Google Drive / YouTube (unlisted) link here, shared as "anyone with the link"**

A Kubernetes AI inference platform: a **Qwen Instruct** model served through an OpenAI-compatible API behind **NGINX Ingress**, with the model cached on a **PersistentVolume**, GPU admission and quotas controlled by **Kueue**, and **readiness / liveness / startup probes**.

> ⚠️ **Read this first: what ran, and what is simulated.**
> I had **no NVIDIA GPU** available before the deadline (AWS GPU quota pending), and the instructor said CPU may be used. The platform therefore ran on a **KubeLabs K3s node (2 vCPU, 4 GB RAM, 16 GB disk, no GPU)**:
>
> | Brief asks for | What actually ran | Status |
> |---|---|---|
> | NVIDIA device plugin, `nvidia.com/gpu` | **Run:ai Fake GPU Operator**: a *simulated* device plugin advertising 4 × Tesla-T4 | 🟡 simulated |
> | Time-slicing, 2 Pods on 1 physical GPU | 2 Pods running at the same time on *simulated* GPUs (two different fake GPUs, not real time-slicing) | 🟡 simulated |
> | vLLM serving Qwen Instruct | **llama.cpp** serving **Qwen2.5-0.5B-Instruct** (official Qwen GGUF, 4-bit): **real inference** on CPU. vLLM's CPU image (8+ GB) did not fit the lab (see Troubleshooting) | 🟡 real model, different engine |
> | Service + NGINX Ingress | ✅ real | ✅ |
> | PV/PVC model cache, no re-download | ✅ real, proven with an **offline** restart | ✅ |
> | Kueue ClusterQueue + LocalQueue, admitted + pending | ✅ real (quota on the simulated `nvidia.com/gpu`) | ✅ |
> | Probes + real troubleshooting | ✅ real | ✅ |
>
> The repo also contains the **real-GPU version** (vLLM on an NVIDIA T4 with the official device plugin and time-slicing) in `manifests/gpu/`, `helm/nvidia-device-plugin-values.yaml` and `scripts/0*.sh`. It is prepared and validated, but **not yet run on a GPU**.

---

## 1. Architecture

### What ran (KubeLabs, K3s, no GPU)

```mermaid
flowchart LR
    client["Client<br/>curl (OpenAI API)"]
    subgraph node["K3s node task6: 2 vCPU, 4 GB, no GPU"]
        subgraph ingns["ns: ingress-nginx"]
            ing["NGINX Ingress<br/>NodePort 31056<br/>host: vllm.local"]
        end
        subgraph gpuop["ns: gpu-operator (SIMULATED GPU)"]
            fdp["Fake device plugin<br/>4 x Tesla-T4 15360 MiB"]
        end
        subgraph kq["ns: kueue-system"]
            kueue["Kueue v0.21.2"]
        end
        cq["ClusterQueue gpu-cluster-queue<br/>quota: 2 x nvidia.com/gpu"]
        subgraph ai["ns: ai-inference"]
            lq["LocalQueue ai-queue"]
            svc["Service vllm<br/>:80 -> :8000"]
            llm["Pod 'vllm'<br/>llama.cpp + Qwen2.5-0.5B-Instruct<br/>nvidia.com/gpu: 1 (simulated)"]
            pvc[("PVC model-cache<br/>PV hostPath /data/hf-cache")]
        end
    end
    hf[("Hugging Face Hub")]

    client -- "POST /v1/chat/completions" --> ing --> svc --> llm
    llm -- "queue-name: ai-queue" --> lq --> cq
    kueue -- "admits / holds" --> cq
    llm -. "requests nvidia.com/gpu" .-> fdp
    hf -- "first start only" --> pvc
    pvc -- "mounted at /models" --> llm
```

### Target design (real GPU, prepared in this repo)

```mermaid
flowchart LR
    client["Client"] --> ing["NGINX Ingress"] --> svc["Service vllm"] --> vllm["vLLM Pod<br/>Qwen2.5-1.5B-Instruct"]
    vllm -. "nvidia.com/gpu: 1" .-> dp["NVIDIA device plugin<br/>time-slicing x4"] --> gpu[("NVIDIA T4")]
    vllm --> lq["LocalQueue"] --> cq["ClusterQueue"]
    hf[("Hugging Face")] --> pvc[("PVC")] --> vllm
```

### How the components interact

| Path | Flow |
|---|---|
| **Request path** | Client → NGINX Ingress (host `vllm.local`) → Service `vllm` → the model Pod's port 8000. Only **Ready** Pods are Service endpoints |
| **Admission path** | The Deployment carries `kueue.x-k8s.io/queue-name: ai-queue`. Kueue holds each Pod (scheduling gate) until the ClusterQueue has quota, then admits it |
| **GPU allocation** | A device plugin (simulated here) registers `nvidia.com/gpu` with the kubelet; the scheduler places Pods only where a GPU is free |
| **Model storage** | First start: Hugging Face → PVC. Every later start reads from the PVC, so it works even with `--offline` |

---

## 2. Repository layout

```
manifests/common/      namespace, PV/PVC, Kueue queues, Service, Ingress      (used in both versions)
manifests/kubelabs/    30-llamacpp-qwen-deployment.yaml   <- what ran
                       stand-in-api.yaml                  first test of PVC/probes/Ingress
                       vllm-cpu-attempt-failed.yaml       vLLM CPU attempt (failed: disk)
manifests/cpu/         Kueue demo Jobs (60-gpu-share-jobs.yaml), vLLM CPU version
manifests/gpu/         real-GPU vLLM Deployment + Jobs (prepared, not run)
manifests/troubleshooting/too-many-gpus.yaml
helm/fake-gpu-operator-values.yaml        simulated 4 x Tesla-T4   <- what ran
helm/nvidia-device-plugin-values.yaml     real time-slicing config (prepared)
scripts/kubelabs/run-on-kubelabs.sh       the exact sequence that ran
scripts/00..06, 99                        real-GPU / Minikube version (prepared)
screenshots/                              evidence, numbered
```

---

## 3. Prerequisites

| Item | Used |
|---|---|
| Kubernetes | KubeLabs **K3s v1.37.0+k3s1**, single node, 2 vCPU / 4 GB / 16 GB disk |
| kubectl, Helm | K3s kubectl; Helm v3.22.2 (needs `KUBECONFIG=/etc/rancher/k3s/k3s.yaml`) |
| Kueue | v0.21.2 |
| Ingress | ingress-nginx controller v1.15.1 (bare-metal, NodePort) |
| Simulated GPU | Run:ai Fake GPU Operator chart 0.2.1 |
| Model server | `ghcr.io/ggml-org/llama.cpp:server` |
| Model | `Qwen/Qwen2.5-0.5B-Instruct-GGUF:Q4_K_M` (public, **no Hugging Face token**) |

![node](screenshots/01-k3s-node-and-system-pods.png)
![versions](screenshots/28-versions.png)

---

## 4. Setup: the commands I ran

All steps are in [`scripts/kubelabs/run-on-kubelabs.sh`](scripts/kubelabs/run-on-kubelabs.sh), in order:

```bash
# Kueue
kubectl apply --server-side -f https://github.com/kubernetes-sigs/kueue/releases/download/v0.21.2/manifests.yaml
# NGINX Ingress (NodePort; K3s's Traefik keeps port 80)
kubectl apply -f https://raw.githubusercontent.com/kubernetes/ingress-nginx/controller-v1.15.1/deploy/static/provider/baremetal/deploy.yaml
# Simulated GPU
kubectl label node task6 run.ai/simulated-gpu-node-pool=default
kubectl create ns gpu-operator && kubectl label ns gpu-operator pod-security.kubernetes.io/enforce=privileged
kubectl delete runtimeclass nvidia
helm upgrade -i gpu-operator oci://ghcr.io/run-ai/fake-gpu-operator/fake-gpu-operator -n gpu-operator \
  --version 0.2.1 -f helm/fake-gpu-operator-values.yaml --wait
# Platform
kubectl apply -f manifests/common/
kubectl apply -f manifests/kubelabs/30-llamacpp-qwen-deployment.yaml
# Test through the Ingress
curl -s --resolve vllm.local:31056:172.16.0.10 http://vllm.local:31056/v1/chat/completions \
  -H "Content-Type: application/json" \
  -d '{"model":"qwen","max_tokens":60,"messages":[{"role":"user","content":"In one sentence, what is Kubernetes?"}]}'
```

Kueue and NGINX Ingress installed:

![kueue installed](screenshots/02-kueue-installed.png)
![ingress installed](screenshots/11-ingress-nginx-installed.png)

---

## 5. Configuration decisions

| Decision | Why |
|---|---|
| llama.cpp + 4-bit Qwen2.5-0.5B instead of vLLM | On this node: the image is ~0.2 GB instead of 8+ GB, and the model takes ~0.5 GB of RAM instead of ~3.3 GB. Same OpenAI API, so the Service, Ingress and clients don't change |
| Deployment still named `vllm`, model alias `qwen` | The Service, Ingress and Kueue objects are identical to the real-GPU version |
| `strategy: Recreate` | One model server per GPU: the old Pod frees its GPU before the new one starts |
| startupProbe `/health`, 5 s × 120 | llama.cpp's `/health` returns **503 "Loading model"** until the model is loaded; gives up to 10 min for the first download |
| readinessProbe `/health`, livenessProbe `/health` (15 s × 3) | Traffic only when loaded; restart if it stops answering |
| PV `hostPath /data/hf-cache`, `Retain`, `storageClassName: manual` | Model files survive Pod restarts and PVC deletion |
| `LLAMA_CACHE=/models/llama-cache` on the PVC | Where llama.cpp stores the downloaded model |
| CPU request 300m | 2 vCPU were fully *requested* after the fake GPU operator was added (see Troubleshooting) |
| ClusterQueue GPU quota **2** (node advertises **4**) | Shows that Kueue's limit is the *team quota*, not the hardware |
| Ingress `proxy-read-timeout: 300` | LLM answers can exceed NGINX's 60 s default, especially on CPU |
| Fake GPU Operator: 4 × Tesla-T4, 15360 MiB | Imitates 1 T4 time-sliced 4 ways, matching the real-GPU plan |

---

## 6. Testing evidence

### GPU allocatable (simulated)

The node first advertised `nvidia.com/gpu: 4` through a hand-made **extended resource**, then through the **Fake GPU Operator's device plugin**, the same mechanism a real NVIDIA plugin uses:

![allocatable via extended resource](screenshots/03-gpu-allocatable-extended-resource.png)
![allocatable via fake device plugin](screenshots/04-gpu-allocatable-fake-device-plugin.png)

Inside a GPU Pod, a simulated `nvidia-smi` shows a Tesla-T4 with 15360 MiB (driver 470 and the process list are fake):

![nvidia-smi](screenshots/05-nvidia-smi-in-pod-simulated-t4.png)

### Two GPU Pods running together (simulated)

Two Pods, each with `nvidia.com/gpu: 1`, running at the same time; the node shows 2 GPUs allocated. Honest note: the fake operator gave them **GPU 0 and GPU 1** (two simulated GPUs). This is **not** time-slicing, where both would show the same physical GPU.

![two GPU pods](screenshots/06-two-gpu-pods-running-together.png)

### Inference through the Ingress (real model)

Real Qwen answers via NGINX Ingress → Service → Pod. Speed on 2 vCPU: **~38 tokens/s** generation, 37 prompt tokens in 0.38 s.

![pod ready](screenshots/13-qwen-pod-ready.png)
![inference json](screenshots/14-inference-through-ingress-json.png)
![inference answer](screenshots/15-inference-through-ingress-answer.png)

### PVC Bound + model reused after restart

![pvc bound](screenshots/12-pvc-bound.png)

| Start | Time to `1/1` | Why |
|---|---|---|
| First | ~31 s | image pull + **download** of Qwen (469 MB in `/models/llama-cache` on the PVC) |
| Restart with **`--offline`** (network to Hugging Face forbidden) | ~11 s | model read from the PVC; `model loaded` after **0.45 s** |

![offline restart](screenshots/16-restart-offline-from-pvc.png)
![offline answer and args](screenshots/17-offline-answer-and-args.png)

### Kueue: admitted and pending

For this demo the GPU quota was set to **1** and two Jobs were submitted: one **admitted** (Running), one **pending** (Suspended, no Pod).

![kueue](screenshots/07-kueue-admitted-and-pending.png)

Kueue's reason, in its own words: `QuotaReserved: couldn't assign flavors to pod set main: insufficient unused quota for nvidia.com/gpu in flavor default-flavor, 1 more needed`.

![kueue reason](screenshots/08-kueue-pending-reason.png)

When the admitted Job was deleted, Kueue admitted the waiting one **by itself** within seconds:

![auto admit](screenshots/09-kueue-auto-admit-after-quota-freed.png)

Kueue admitting the model server itself (`pod-vllm-…  True`), with 3 of 4 (simulated) GPUs allocated, and a real answer through the Ingress:

![all together](screenshots/20-qwen-kueue-admitted-gpu-allocated-ingress.png)

### Probes

![probes](screenshots/18-probes.png)

The probes at work in the stand-in API's log (first test of the platform): `/health` (startup, then liveness) and `/v1/models` (readiness) answered `200` only after the simulated 30 s model download:

![probe requests](screenshots/19-probe-requests-in-logs.png)

### Platform overview

![overview](screenshots/21-platform-overview.png)

---

## 7. Troubleshooting (real problems, diagnosed with kubectl)

### 7.1 Scheduler vs Kueue: two kinds of "Pending"

`too-many-gpus` asks for 5 GPUs on a node with 4, without a queue label, so Kueue ignores it and the **scheduler** rejects it: `0/1 nodes are available: 1 Insufficient nvidia.com/gpu`. `gpu-burn-2` was also "pending", but held back by **Kueue's quota** (`WaitingForQuota`). Same word, different layer.

![insufficient gpu](screenshots/10-troubleshooting-insufficient-gpu.png)

### 7.2 vLLM's image filled the disk → evictions → webhook outage

The main incident. Chain of events:

1. Deploying vLLM's CPU image (`vllm/vllm-openai-cpu:v0.35.0`). The node only has AVX2 (no AVX-512) and 2.2 GB of free RAM, so it would not have fit in memory either.
2. `df -h /` went from 5.4 GB to **14 GB used (91%)** while the image was still pulling:
   ![disk](screenshots/22-troubleshoot-disk-filling.png)
3. The vLLM Pod went to **Error** and its replacement stayed **Pending**:
   ![evicted](screenshots/23-troubleshoot-vllm-evicted.png)
4. `kubectl describe node`: **`DiskPressure True`** and taint **`node.kubernetes.io/disk-pressure:NoSchedule`**:
   ![taint](screenshots/24-troubleshoot-disk-pressure-taint.png)
5. After freeing the disk (`k3s crictl rmi --prune` → 41% used), the taint stayed for 5 minutes (kubelet's pressure transition period). Then creating a Deployment failed: **`failed calling webhook "mdeployment.kb.io" … no endpoints available for service "kueue-webhook-service"`**:
   ![webhook](screenshots/25-troubleshoot-webhook-no-endpoints.png)
6. Events gave the root cause. The kubelet had **evicted** NGINX and Kueue (`The node was low on resource: ephemeral-storage. Threshold quantity: 836494758, available: 841880Ki`). With Kueue's webhook gone, the ReplicaSet couldn't recreate Pods (**`FailedCreate … mpod.kb.io`**):
   ![root cause](screenshots/26-troubleshoot-root-cause-events.png)

**Fix:** free the disk → wait for the `DiskPressure` taint to clear → Kueue's Deployment recreates its Pod → `kubectl rollout restart deploy/ingress-nginx-controller` to skip the ReplicaSet's backoff → deploy the lighter llama.cpp server.
**Lesson:** a webhook with `failurePolicy: Fail` makes its controller a dependency of the whole cluster. And image size matters: the vLLM CPU image alone is larger than half this node's disk.

### 7.3 Installing the Fake GPU Operator

| Symptom | Cause | Fix |
|---|---|---|
| `Kubernetes cluster unreachable … localhost:8080` | Helm doesn't read K3s's kubeconfig | `export KUBECONFIG=/etc/rancher/k3s/k3s.yaml` |
| `RuntimeClass "nvidia" exists and cannot be imported` | K3s pre-creates a RuntimeClass `nvidia` | Tried adding Helm ownership labels… |
| `RuntimeClass … handler: field is immutable` | …but `handler` can't be changed | `kubectl delete runtimeclass nvidia` (no real NVIDIA runtime on this node) |
| `status-updater` **Pending**, `0/1 nodes are available: 1 Insufficient cpu`; `cpu 2 (100%)` requested | 2 vCPU fully *requested* (scheduling uses requests, not real usage) | Scale the model server to 0, later lower its request to 300m |
| Helm release `failed` though everything ran | `--wait` timed out before the CPU was freed | `helm upgrade --reuse-values` → `deployed` |

![insufficient cpu](screenshots/27-troubleshoot-insufficient-cpu.png)
![operator deployed](screenshots/29-fake-gpu-operator-deployed.png)

---

## 8. Limitations

- **No real GPU:** the GPU parts are **simulated**. The fake device plugin and `nvidia-smi` imitate a Tesla-T4; nothing computes on it. Time-slicing could not be shown.
- **Not vLLM:** the inference engine is llama.cpp. vLLM's CPU image (8+ GB) and memory needs (~3.3 GB in float32 on an AVX2-only CPU) don't fit a 4 GB / 16 GB lab node.
- **Model size:** Qwen2.5-**0.5B** in 4-bit. It answers simple questions well, but follows instructions loosely and failed at Arabic (`مرحبا` came out as nonsense). The real-GPU plan uses 1.5B.
- **Throughput:** ~38 tokens/s on 2 vCPU, one request at a time (`-np 1`).
- **Single node, hostPath storage:** no high availability; the model cache lives on one node.
- **Time-slicing (real GPUs):** no memory or fault isolation between Pods, which is why the GPU plan limits vLLM to 60% of GPU memory.
- **ingress-nginx is retired** (March 2026). It's used because the course requires it.
- **Kueue + Deployments:** each Pod is a separate workload; rolling updates need spare quota, hence `Recreate`.

---

## 9. Cleanup

```bash
kubectl delete -f manifests/troubleshooting/ -f manifests/cpu/60-gpu-share-jobs.yaml --ignore-not-found
kubectl delete -f manifests/kubelabs/30-llamacpp-qwen-deployment.yaml -f manifests/common/50-ingress.yaml \
  -f manifests/common/40-service.yaml -f manifests/common/20-kueue-queues.yaml --ignore-not-found
kubectl delete -f manifests/common/10-storage.yaml -f manifests/common/00-namespace.yaml --ignore-not-found
helm uninstall gpu-operator -n gpu-operator
kubectl delete -f https://github.com/kubernetes-sigs/kueue/releases/download/v0.21.2/manifests.yaml
k3s crictl rmi --prune
```

The KubeLabs machine was then deleted. No tokens, keys or kubeconfig files are in this repository (see `.gitignore`).
