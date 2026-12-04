# Task 3 & 4 — MySQL Read Replicas, RBAC, NetworkPolicy & Helm

The Task 2 guestbook, grown up:

- MySQL is split into **`mysql-write`** (1 replica, takes all writes) and **`mysql-read`**
  (2 replicas, read-only copies kept in sync by GTID replication).
- The app (`task3` image) sends writes to `mysql-write` and reads to `mysql-read`.
- Everything is deployed by a new cluster user, **`dev-user`**, whose rights are limited to the
  `webapp-stack` namespace (plus PVs).
- A **NetworkPolicy** allows MySQL traffic only from the app and from the MySQL Pods themselves.
- The whole stack is one **Helm chart**, `webapp-stack`, installed as release `webapp`.

```text
dev-user ── helm install ──►  namespace webapp-stack
                               Ingress (/) ─► Service webapp-api:80 ─► webapp-api x2 (:8000)
                                                                         │ writes        │ reads
                                                                         ▼               ▼
                                                     Service mysql-write:3306   Service mysql-read:3306
                                                                 │                        │
                                                        mysql-write x1  ──replication──►  mysql-read x2
                                                                 └────── one PVC ─────────┘
                                                  hostPath /data/webapp-mysql on node-01: write/  read/<pod-name>/
```

## Environment

The course uses minikube with Calico. I used a **KubeLabs** kubeadm cluster:
Kubernetes **v1.37.2**, 1 control plane + 2 workers (Small: 1 vCPU, 2 GB), containerd, **flannel**,
kernel **6.1.141**. Commands run from the KubeLabs `dev-machine`.

| Course (minikube) | Mine (KubeLabs) | Why |
|---|---|---|
| Calico CNI | flannel (Canal attempted, see [NetworkPolicy](#networkpolicy-and-the-kubelabs-kernel)) | KubeLabs ships flannel; its kernel can't run Calico |
| `minikube image load` | Docker Hub: `kerolosssss/webapp-api:task3`, `kerolosssss/webapp-mysql:task3` | nodes pull from a registry |
| `minikube-m02` | `node-01` | first worker, used in the PV's nodeAffinity |
| context `minikube`, CA `~/.minikube/ca.crt` | context `kubernetes-admin@kubernetes` (saved as `$ADMIN_CTX`), CA taken from the kubeconfig | kubeadm names |
| `minikube ssh -n minikube-m02` | KubeLabs terminal on `node-01` | reach the node's disk |
| — | chart value `mysql.extraArgs`: `--performance-schema=OFF`, `--innodb-buffer-pool-size=64M` | all 3 MySQL servers share node-01 (2 GB RAM) |

Docker and Helm were installed on the dev-machine (Docker 29.10.1, Helm v3.22.1).

![nodes](screenshots/01a-nodes.png)
![docker and helm](screenshots/01b-docker-helm.png)

## Files

```text
Task-3/
├── webapp/  mysql/              # course source for the task3 images (unchanged)
├── user/
│   ├── dev-user-csr.yaml        # CertificateSigningRequest for dev-user
│   └── rbac.yaml                # Role + RoleBinding (webapp-stack), ClusterRole + ClusterRoleBinding (PVs)
├── webapp-stack/                # Helm chart
│   ├── Chart.yaml               # name webapp-stack, version 0.1.0, appVersion task3
│   ├── values.yaml              # replicas, images, passwords, storage, ingress class
│   └── templates/
│       ├── secret.yaml          # mysql-secret: root/app/replication passwords
│       ├── configmap.yaml       # webapp-config: MYSQL_WRITE_HOST, MYSQL_READ_HOST, ...
│       ├── pv.yaml  pvc.yaml    # 2Gi hostPath PV pinned to node-01, PVC mysql-pvc
│       ├── mysql-write.yaml     # Deployment (1, Recreate, subPath write) + Service
│       ├── mysql-read.yaml      # Deployment (2, subPathExpr read/$(POD_NAME)) + Service
│       ├── webapp.yaml          # Deployment (2) + Service 80 -> 8000
│       ├── networkpolicy.yaml   # mysql-allow-app
│       ├── ingress.yaml         # path / -> webapp-api:80
│       └── NOTES.txt
└── screenshots/
```

The private key `dev-user.key` and its certificate were kept in `~/dev-user/` on the dev-machine,
outside this folder, so they never reach GitHub.

## 1. Admin preparation

```bash
kubectl create namespace webapp-stack
kubectl apply -f https://raw.githubusercontent.com/kubernetes/ingress-nginx/controller-v1.12.1/deploy/static/provider/baremetal/deploy.yaml
```
The namespace is created by the admin, not by the chart: dev-user may work only *inside* it.

![ingress controller](screenshots/03-namespace-ingress.png)
![namespace](screenshots/03b-namespace.png)

## 2. Images

```bash
docker build -t kerolosssss/webapp-api:task3   ./webapp
docker build -t kerolosssss/webapp-mysql:task3 ./mysql
docker push kerolosssss/webapp-api:task3
docker push kerolosssss/webapp-mysql:task3
```
The `task2` tags stay on Docker Hub, so the old version can always be deployed again.
Check 6 below shows the cluster running the `task3` images.

## 3. dev-user: certificate

Kubernetes has no user database: a user is anyone with a client certificate signed by the cluster CA.
`CN` becomes the user name, `O` the group.

```bash
openssl genrsa -out dev-user.key 2048
openssl req -new -key dev-user.key -out dev-user.csr -subj "/CN=dev-user/O=webapp-devs"
sed "s#REQUEST_BASE64#$(base64 < dev-user.csr | tr -d '\n')#" user/dev-user-csr.yaml | kubectl apply -f -
kubectl certificate approve dev-user
kubectl get csr dev-user -o jsonpath='{.status.certificate}' | base64 -d > dev-user.crt
```
Signer `kubernetes.io/kube-apiserver-client`, 30 days, `client auth`.
Result: `subject=O = webapp-devs, CN = dev-user`, `issuer=CN = kubernetes`, valid until 3 Jan 2027.

![csr approved](screenshots/04-csr-approved.png)

## 4. dev-user: RBAC

| Object | Scope | Grants |
|---|---|---|
| Role `webapp-developer` | `webapp-stack` | `*` on pods, services, configmaps, secrets, PVCs, deployments, replicasets, networkpolicies, ingresses; `get` on pods/log; `get,create` on pods/exec, attach, portforward; read events, endpoints, endpointslices |
| RoleBinding `webapp-developer-binding` | `webapp-stack` | the Role → User `dev-user` |
| ClusterRole `pv-manager` | cluster | `*` on persistentvolumes |
| ClusterRoleBinding `pv-manager-binding` | cluster | the ClusterRole → User `dev-user` |

- **Secrets** are needed because Helm stores every release revision as a Secret (`sh.helm.release.v1.webapp.v1`).
- **PVs have no namespace**, so a Role can't cover them: that's what the ClusterRole is for.
- EndpointSlices are an addition: `v1 Endpoints` is deprecated since Kubernetes 1.33.

```bash
kubectl auth can-i create deployments -n webapp-stack --as dev-user   # yes
kubectl auth can-i create persistentvolumes --as dev-user             # yes
kubectl auth can-i create deployments -n default --as dev-user        # no
kubectl auth can-i get nodes --as dev-user                            # no
```

![can-i](screenshots/05-rbac-can-i.png)
![rbac objects](screenshots/05b-rbac-objects.png)

## 5. dev-user: kubeconfig context

```bash
kubectl config set-cluster k8s-lab --server=https://172.16.0.22:6443 --certificate-authority=ca.crt --embed-certs=true
kubectl config set-credentials dev-user --client-certificate=dev-user.crt --client-key=dev-user.key --embed-certs=true
kubectl config set-context dev-user@k8s-lab --cluster=k8s-lab --user=dev-user --namespace=webapp-stack
kubectl config use-context dev-user@k8s-lab
```
`kubectl auth whoami` → `Username dev-user`, `Groups [webapp-devs system:authenticated]`.
`kubectl get nodes` → `Forbidden`. From here on, every `kubectl`/`helm` command runs as dev-user;
admin-only commands use `--context $ADMIN_CTX`.

![server and ca](screenshots/06a-server-ca.png)
![dev-user context](screenshots/06b-dev-user-context.png)

## 6. Helm: lint, render, install (as dev-user)

```bash
helm lint webapp-stack                          # 1 chart(s) linted, 0 chart(s) failed
helm template webapp webapp-stack -n webapp-stack
helm install webapp webapp-stack -n webapp-stack
```
All 12 objects render, with `replicas: 2 / 1 / 2` and the `task3` images.

![lint and template](screenshots/07a-helm-lint-template.png)
![helm install](screenshots/07b-helm-install.png)

All 5 Pods were ready after 84 s with 0 restarts. The 3 MySQL Pods run on **node-01** (the PV's
nodeAffinity); the 2 app replicas are spread over node-01 and node-02.

The replica log shows the init script in replica mode and the connection to the source:
```text
[Entrypoint]: Role: replica (read). server_id=1263, source=mysql-write
[Repl] Replica receiver thread for channel '': connected to source 'repl@mysql-write:3306' ... server_id=1. Starting GTID-based replication.
```
`server_id=1263` comes from the Pod IP `10.244.1.7` passed in through the Downward API:
`1000 + 1×256 + 7 = 1263`.

![pods and replication](screenshots/08a-pods-replication.png)
![all ready](screenshots/08b-all-ready.png)

## 7. Checks

### 5 + 6 · Objects, replicas, images

- Secret `mysql-secret` has **4** keys (Task 2's 3 + `replication-password`).
- ConfigMap `webapp-config` has **6** keys: `MYSQL_HOST` is gone; `MYSQL_WRITE_HOST`, `MYSQL_READ_HOST` are new.
- PVC `mysql-pvc` is Bound to `mysql-pv` (2Gi, RWO, `manual`).
- Ingress ADDRESS `172.16.0.24`; NetworkPolicy `mysql-allow-app` selects `app=mysql`.
- `mysql-read` 2/2, `mysql-write` 1/1, `webapp-api` 2/2, all `kerolosssss/…:task3`.

![objects](screenshots/09-objects.png)

### 7 · One volume, one folder per server (on node-01)

```text
root@node-01:~# ls /data/webapp-mysql /data/webapp-mysql/read
/data/webapp-mysql:
read  write
/data/webapp-mysql/read:
mysql-read-7b9cdfb445-9pj2j  mysql-read-7b9cdfb445-bp5tg
```
`mysql-write` mounts `subPath: write`; each read Pod mounts `subPathExpr: read/$(POD_NAME)`,
so the folder names are exactly the read Pods' names. No two MySQL servers share a data folder.

![folders](screenshots/10-folders.png)

### 2, 8, 9 · Rights, replication, read-only replica

| Output | Check |
|---|---|
| `yes`, `yes` | 2: dev-user may create Ingresses in `webapp-stack` and PVs |
| `Source_Host: mysql-write`, `Replica_IO_Running: Yes`, `Replica_SQL_Running: Yes`, `Seconds_Behind_Source: 0`, empty `Last_IO_Error` | 8: replication runs with no lag |
| `ERROR 1290 (HY000) ... --super-read-only option so it cannot execute this statement` | 9: even root can't write on a replica |

![replica read-only](screenshots/11a-replica-readonly.png)

### 10 · App configuration

`MYSQL_WRITE_HOST=mysql-write`, `MYSQL_READ_HOST=mysql-read`, `APP_VERSION=task3`, and no `MYSQL_HOST=` line.

![app env](screenshots/11c-app-env.png)

### 11 + 12 · Write to one server, read from another (through the Ingress)

```bash
kubectl --context $ADMIN_CTX port-forward -n ingress-nginx svc/ingress-nginx-controller 8080:80
curl -s localhost:8080/api/info
curl -s -X POST localhost:8080/api/messages -H "Content-Type: application/json" -d '{"author":"kerolos","content":"hello from task3"}'
curl -s localhost:8080/api/messages
```

| Output | Shows |
|---|---|
| `"version":"task3"`, `"environment":"dev"`, `write_host` / `read_host` | the new image and ConfigMap |
| `"write_db":{"server":"mysql-write-64c6c8c8fb-nvp49","read_only":0}` | writes go to the source |
| `"read_db":{"server":"mysql-read-…","read_only":1}` | reads go to a replica |
| `{"id":3,"written_to":"mysql-write-64c6c8c8fb-nvp49"}` | the INSERT went only to `mysql-write` |
| `"served_by":"mysql-read-7b9cdfb445-9pj2j"` with message `id 3` first | a replica that never received the INSERT returns it: it arrived by **replication** |

The two `/api/info` calls show different read Pods (`bp5tg`, `9pj2j`): the `mysql-read` Service
balances reads across both replicas.

![api info](screenshots/12a-api-info.png)
![write and read](screenshots/12b-api-write-read.png)

### 13 + 14 · NetworkPolicy

```bash
kubectl exec -n webapp-stack deploy/webapp-api -- python -c "import socket; socket.create_connection(('mysql-write', 3306), 3); print('connected')"
kubectl run nettest -n webapp-stack --rm -it --restart=Never --image=busybox:1.36 -- nc -zv -w 3 mysql-write 3306
```
- Check 13 ✅ `connected`: the app (`app=webapp-api`) is allowed.
- Check 14 ⚠️ `mysql-write (10.102.231.187:3306) open`: the policy exists but is **not enforced**
  on this cluster. On Calico the same command times out. See the next section.

![networkpolicy](screenshots/13-networkpolicy.png)

### 15 · Helm values: upgrade and rollback

```bash
helm upgrade webapp ./webapp-stack -n webapp-stack --set app.replicaCount=3   # REVISION 2, webapp-api 3/3
helm rollback webapp 1 -n webapp-stack                                       # REVISION 3, webapp-api 2/2
```
A rollback doesn't erase history: it creates **revision 3** ("Rollback to 1") with revision 1's values.

![upgrade](screenshots/14a-helm-upgrade.png)
![history and rollback](screenshots/14b-helm-history-rollback.png)

## NetworkPolicy and the KubeLabs kernel

The policy `mysql-allow-app` is correct and installed:

```yaml
podSelector: { matchLabels: { app: mysql } }   # all 3 MySQL Pods
policyTypes: [Ingress]                          # incoming traffic: deny unless allowed
ingress:
  - from:                                       # two items = OR
      - podSelector: { matchLabels: { app: webapp-api } }   # the app
      - podSelector: { matchLabels: { app: mysql } }        # replicas -> mysql-write
    ports: [{ protocol: TCP, port: 3306 }]
```

The API server only **stores** NetworkPolicies; the CNI plugin has to **enforce** them.
KubeLabs uses flannel, which ignores them. To enforce the policy I tried replacing flannel with
**Canal** (Calico's policy engine on top of flannel) on a first cluster. All evidence is in
[`screenshots/evidence-canal/`](screenshots/evidence-canal/):

| Attempt | Result | Evidence |
|---|---|---|
| Canal, Calico iptables mode | `calico-node` never ready (1/2, probe 503). Felix fails on its anti-spoofing rule: `Warning: Extension rpfilter revision 0 not supported, missing kernel module?` New Pods had no network (`nslookup` timed out) | `3-canal-1of2.png`, `4-felix-rpfilter-log.txt` |
| Load the module | Impossible: the kernel has no loadable-module support (`/proc/modules` doesn't exist) | `7-kernel-tests.txt` |
| Calico nftables mode (uses nftables `fib` instead of `rpfilter`) | The kernel accepts the `fib` rule (`FIB-OK`), and Calico's docs require kube-proxy in nftables mode too | `7-kernel-tests.txt` |
| kube-proxy nftables mode | `nftables sync failed`: the kernel lacks nftables **`numgen`**, which kube-proxy uses to load-balance Services. Reverted to iptables | `7-kernel-tests.txt` |
| Calico nftables + kube-proxy iptables (an unsupported mix) | `calico-node` 2/2, but new CoreDNS Pods couldn't reach anything outside the node (`i/o timeout`) | `5-canal-nftables-2of2.png`, `6-coredns-stuck.png` |

**Conclusion:** every way to run Calico on this kernel needs a feature it was built without
(`rpfilter` or `numgen`), and modules can't be added. I recreated the cluster with the default
flannel CNI so that everything else works. The chart and its NetworkPolicy are unchanged and
ready: on a Calico cluster (the course's minikube setup) check 14 times out as intended.

## Design notes

- **Why separate write and read Services:** most apps read far more than they write. One server
  takes all writes; reads spread over several copies. The cost is **replication lag**: a write
  reaches the replicas a few milliseconds later (`Seconds_Behind_Source: 0` here).
- **Why `role: write` in the `mysql-write` Service selector:** all 3 MySQL Pods have `app: mysql`.
  Without `role: write`, writes could be sent to a read-only replica and fail.
- **Why `subPath` for write but `subPathExpr` for read:** there is one write Pod, so a fixed folder
  is enough. The 2 read Pods come from one template, and each needs its own folder, so the name is
  built from `$(POD_NAME)` (Downward API). A replaced read Pod gets a new, empty folder and simply
  re-copies everything from the source.
- **Why `mysql-write` uses `Recreate`:** two servers on one data folder corrupt it; `Recreate`
  stops the old Pod before starting the new one.
- **Why the replica never runs `schema.sql`:** it gets the database, users, table and rows by
  replaying the source's GTIDs (`SOURCE_AUTO_POSITION=1`).
- **Memory:** the PV pins all 3 MySQL servers to node-01 (2 GB). The two `mysql.extraArgs` flags
  save about 200 MB per server; they are a chart value and can be removed with `--set mysql.extraArgs=null`.

## Verification

| # | Check | Result |
|---|---|---|
| 1 | Logged in as dev-user | ✅ `Username dev-user`, `Groups [webapp-devs system:authenticated]` |
| 2 | Rights inside | ✅ ingresses in webapp-stack: yes; persistentvolumes: yes |
| 3 | Rights outside | ✅ `get nodes` → Forbidden |
| 4 | Helm release | ✅ `webapp`, deployed, `webapp-stack-0.1.0`, app version task3 |
| 5 | Objects | ✅ 3 Deployments, 3 Services, PVC Bound, Secret, ConfigMap, Ingress, NetworkPolicy |
| 6 | Replicas and images | ✅ read 2/2, write 1/1, app 2/2, all `:task3` |
| 7 | Separate folders | ✅ `write/` and `read/<pod-name>/` on node-01 |
| 8 | Replication running | ✅ IO Yes, SQL Yes, 0 s behind |
| 9 | Replica read-only | ✅ ERROR 1290 super-read-only |
| 10 | App config | ✅ write/read hosts set, no `MYSQL_HOST` |
| 11 | App info | ✅ write_db read_only 0, read_db read_only 1 |
| 12 | Write then read | ✅ written to mysql-write, returned by mysql-read |
| 13 | App → MySQL allowed | ✅ connected |
| 14 | Other Pod → MySQL blocked | ⚠️ `open`: policy stored but not enforced by flannel; Calico can't run on the KubeLabs kernel (see above) |
| 15 | Helm values | ✅ upgrade to 3/3 (rev 2), rollback to 2/2 (rev 3) |
