# Task Session 5: Probes, Zero-Downtime Releases and GitOps with Argo CD

**GitOps repository:** https://github.com/ibrahimkerolos97-blip/webapp-gitops

The Task 3 `webapp-stack` Helm chart now lives in its own Git repository, and Argo CD deploys it from there.
A `git push` is a release, a `git revert` is a rollback, and Argo CD undoes any manual change made to the cluster.
The app was released from `webapp-api:task3` to `webapp-api:task5`, rolled back, and released again, all through Git.
**Not one request failed** during any of the three.

Environment: KubeLabs kubeadm cluster (`cplane-01`, `node-01`, `node-02`, Kubernetes v1.37.2, flannel), Helm v3.22.2, Argo CD chart `argo/argo-cd` 10.20.9 (Argo CD v3.6.6).

---

## 1. What changed compared to Task 3

| Part | Task 3 | Task 5 |
|---|---|---|
| App probes | readiness + liveness, both `/health` | **startup** + liveness on `/health`, **readiness on `/ready`** (checks both MySQL servers with `SELECT 1`) |
| MySQL probes | `mysqladmin ping` | startup + liveness `mysqladmin ping`, readiness `SELECT 1`, both with the root password |
| Rolling update | defaults | `maxSurge: 1`, `maxUnavailable: 0`, `preStop: sleep 5`, `terminationGracePeriodSeconds: 30` |
| Disruptions | nothing | `PodDisruptionBudget webapp-api`, `minAvailable: 1` |
| Who deploys | me, `helm install` | **Argo CD**, from the `webapp-gitops` repo (automated sync, `prune`, `selfHeal`) |
| Release / rollback | `helm upgrade` / `helm rollback` | `git push` / `git revert` + `git push` |
| App image | `webapp-api:task3` | `webapp-api:task5` (MySQL stays `task3`) |

### Files in this folder

| File | What it is |
|---|---|
| `webapp-gitops/` | Snapshot of the GitOps repo as it is on GitHub after the final release |
| `webapp-gitops/charts/webapp-stack/templates/webapp.yaml` | **changed**: startup/liveness/readiness probes, rolling-update strategy, `preStop`, `APP_VERSION` from the image tag |
| `webapp-gitops/charts/webapp-stack/templates/mysql-write.yaml`, `mysql-read.yaml` | **changed**: startup + liveness + readiness probes, with password, `sh -c` so `$MYSQL_ROOT_PASSWORD` is expanded |
| `webapp-gitops/charts/webapp-stack/templates/pdb.yaml` | **new**: PodDisruptionBudget |
| `webapp-gitops/charts/webapp-stack/values.yaml` | **changed**: tag `task5`, `readinessPath: /ready`, `pdb.minAvailable: 1`; chart `0.2.0` |
| `webapp-gitops/environments/dev/values.yaml` | **new**: the dev environment overrides. **This is the file that gets edited to release.** |
| `webapp-gitops/argocd/application.yaml` | **new**: the Argo CD `Application` |
| `argocd-values.yaml` | Values I used to install Argo CD on KubeLabs (lab-only settings, see section 2) |
| `screenshots/` | All screenshots referenced below |

### Why the probes are split this way

- **startupProbe `/health`** (every 2 s, up to 30 tries): gives the app up to 60 s to boot. Liveness and readiness don't start until it passes, so a slow start can't get the container killed.
- **livenessProbe `/health`**: "is the process alive?". It **never checks the database**. If MySQL were down, restarting the app wouldn't fix it; it would only add a restart loop on top of the outage.
- **readinessProbe `/ready`**: "can I serve traffic right now?". It returns 200 only when both `mysql-write` and `mysql-read` answer `SELECT 1`. A Pod that is not Ready is removed from the Service, and with `maxUnavailable: 0` the rollout waits for it.
- **`preStop: sleep 5`**: when a Pod is being stopped, Kubernetes removes it from the Service endpoints and sends SIGTERM *at the same time*. The 5-second pause lets every node stop routing to it before the app starts shutting down, so in-flight requests still get answered.

---

## 2. KubeLabs differences (and why)

| Course says | I did | Why |
|---|---|---|
| Use the running Task 3 cluster | Fresh KubeLabs environment, reinstalled Docker, Helm, git, ingress-nginx | The Task 3 environment had been deleted |
| `minikube image load` | `docker push kerolosssss/webapp-api:task5` | Multi-node kubeadm cluster, images come from Docker Hub |
| Calico | flannel | Task 3 showed Calico can't run on this kernel; Task 5 doesn't need NetworkPolicy enforcement |
| Open Argo CD at `https://localhost:8443` | `port-forward svc/argocd-server 8081:80`, opened through the IDE's PORTS → Preview in Editor | KubeLabs only exposes forwarded ports inside the IDE, at `https://<vm>-ide.kube-labs.net/proxy/8081/` |
| Default Argo CD install | `argocd-values.yaml`: Argo CD pinned to `node-02`, Dex and notifications off, plus the settings below | `node-01` already runs the 3 MySQL Pods on 2 GB RAM |
| Log in to Argo CD | `server.basehref: /proxy/8081/`, `server.content.security.policy: frame-ancestors *`, `server.disable.auth: true` | The IDE serves the UI under a path prefix and inside an iframe; the iframe blocks Argo CD's login cookie (third-party cookie), so the login looped |
| Check 15 "your Task 3 messages are still there" | Posted message **id 3** "written on task3, before the release" | Same idea on the new cluster |
| Drain the node without MySQL | `node-02`. Before draining I moved the ingress-nginx controller to `node-01` | The ingress controller was on `node-02`; draining it would have broken the test loop's entry point, not the app |

> ⚠️ **Lab only.** `server.insecure`, `server.disable.auth` and `frame-ancestors *` turn off Argo CD's TLS, login and click-jacking protection.
> They were acceptable here only because the UI was reachable just through a private port-forward on a throwaway cluster.
> **They must never be used in production.** The Secret in the chart also holds the public course test passwords; real projects use Sealed Secrets or External Secrets.

Security notes: GitHub pushes used a **fine-grained token** limited to the `webapp-gitops` repo (Contents: read/write, 7-day expiry), cached in memory only (`credential.helper 'cache --timeout=7200'`). Commits use the GitHub **noreply** email. The Docker Hub token was short-lived, with `docker logout` after the push.

---

## 3. Walkthrough with screenshots

### Phase 0: cluster and tools

| | |
|---|---|
| ![](screenshots/01a-nodes.png) | 3 nodes Ready |
| ![](screenshots/01b-tools.png) | Helm v3.22.2, git 2.43.0, Docker 29.10.2 |
| ![](screenshots/01c-ingress.png) | ingress-nginx controller ready |

### Phase 1: chart changes, validated

`helm lint` passes, and `helm template` shows the new probes, rolling-update settings, `preStop`, and the PDB.

![](screenshots/02a-lint-pdb.png)
![](screenshots/02b-helm-template.png)

### Phase 2: the GitOps repository

The first commit puts dev on **task3** on purpose, so that releasing task5 later is a real change in Git.

![](screenshots/03a-git-commit.png)
![](screenshots/03b-github-repo.png)
![](screenshots/03c-git-push.png)

### Phase 3: Argo CD

All Argo CD Pods Running on `node-02`:

![](screenshots/04a-argocd-pods.png)
![](screenshots/04b-argocd-login.png)
![](screenshots/04c-argocd-ui-empty.png)

### Phase 4: the Application, Synced + Healthy

`kubectl apply -f argocd/application.yaml`: Argo CD pulls the repo, renders the chart with the dev values and creates everything in `webapp-stack`.
It goes `OutOfSync` → `Synced Progressing` → **`Synced Healthy`**.

![](screenshots/05a-application-synced.png)
![](screenshots/05b-argocd-tile.png)
![](screenshots/05c-argocd-app-status.png)

### Phase 5: app on task3, the data marker, no Helm release

`version: task3`, writes go to `mysql-write` (`read_only 0`), reads to `mysql-read` (`read_only 1`).
Message **id 3** "written on task3, before the release" is the marker for check 15.
`helm list -n webapp-stack` is **empty**: Argo CD renders the chart and applies plain manifests, so there is no Helm release to manage.

![](screenshots/06-app-task3.png)

### Phase 6: the release (`task3` → `task5`) through Git

The image was on Docker Hub, and the loop was running before the commit (`curl /api/info` twice a second, prints `FAILED` on any error or 2-second timeout):

![](screenshots/07-task5-image-on-dockerhub.png)
![](screenshots/07b-loop-before-release.png)

The whole release is a 2-line change in one file:

![](screenshots/07c-release-git-diff.png)

`git push`, then Argo CD syncs. The rollout, as `kubectl get pods -w` showed it:

![](screenshots/07d-rolling-update-pods.png)
![](screenshots/07e-rolling-update-complete.png)

How to read the rollout: the new Pod `wgdzc` sits at `0/1 Running` until its readiness probe (`/ready`) passes. **Only after it is `1/1`** does the first old Pod start `Terminating` (`maxUnavailable: 0`).
Then the same thing happens for the second Pod (`2lfs8`). The old Pods end as `Completed`: a clean exit after the `preStop` pause and SIGTERM.

The events showed one `Startup probe failed … connection refused` on the new Pod. That's expected: the app wasn't listening yet, and the startup probe simply tried again 2 s later.

Result: `version task5`, commit `7089640` on top of `fbf4c42`, both app Pods `1/1` on different nodes, all Deployments Ready:

![](screenshots/07f-app-task5-git-log.png)
![](screenshots/07g-pods-after-release.png)
![](screenshots/07h-deployments-after-release.png)

**Zero downtime.** The loop switches task3 → mixed → task5 at 13:42:12 UTC.
The terminal search for `FAILED` finds **`1 of 1`**: the only match is the word in the loop command itself, so there was not one failed request.

![](screenshots/07i-loop-switch-part1.png)
![](screenshots/07j-loop-switch-part2-all-task5.png)
![](screenshots/07k-zero-failed-search.png)

### Phase 7: self-heal

`kubectl scale deploy webapp-api --replicas=5` changes the cluster but not Git.
Argo CD reverted it before the watch even started:

![](screenshots/08a-selfheal-scale-5.png)

Argo CD's own events prove it. Within **2 seconds**: `Synced -> OutOfSync`, then `Initiated automated sync to '7089640…'`, then `Partial sync operation … succeeded` (only the drifted Deployment was re-applied), then `Synced` / `Healthy`.

![](screenshots/08b-selfheal-argocd-events.png)

### Phase 8: rollback with `git revert`, then re-release

`git revert --no-edit HEAD` adds a new commit `1f53692` that undoes the release. History is kept, nothing is force-pushed.

![](screenshots/09a-git-revert-push.png)

The loop goes task5 → mixed (13:51:13–14) → task3, about 25 s after the push. The search for `FAILED` finds **no results** in the whole scrollback, which covers the rollback.

![](screenshots/09b-loop-rollback-switch.png)
![](screenshots/09c-loop-after-rollback-task3.png)
![](screenshots/09d-rollback-zero-failed.png)

Re-release by reverting the revert. Git 2.43 names it `Reapply "release task5…"` (`ad4ada3`).
For this step the loop was also written to a file with `tee`, and `grep -c FAILED /tmp/loop.log` prints **`0`**.
The app is on task5 and the Application is `Synced Healthy`.

![](screenshots/09e-rerelease-git-log.png)
![](screenshots/09f-rerelease-task5-zero-failed.png)

Final Git history (the audit trail of every production change):

```
ad4ada3  Reapply "release task5: image task5, readiness /ready"   → task5
1f53692  Revert "release task5: image task5, readiness /ready"    → task3
7089640  release task5: image task5, readiness /ready             → task5
fbf4c42  webapp-stack chart, dev on task3                         → task3
```

### Phase 9: drain preparation

Pods on `node-02` before the drain: one `webapp-api` replica, the Argo CD Pods, flannel and kube-proxy (DaemonSets, skipped by `--ignore-daemonsets`), **and the ingress-nginx controller**.
PDB `webapp-api`: `MIN AVAILABLE 1`, **`ALLOWED DISRUPTIONS 1`**, so the drain may evict one app Pod but never both.

![](screenshots/10a-node02-pods-before-drain.png)

Because the test loop enters through ingress-nginx, I pinned the controller to `node-01` first. In production you would run 2+ ingress replicas spread across nodes instead.

![](screenshots/10b-move-ingress-to-node01.png)

**The KubeLabs session's 1-hour limit ended while the ingress controller was moving, before `kubectl drain` ran.** See check 14 below.

---

## 4. The 15 checks

| # | Check | Expected | Result | Evidence |
|---|---|---|---|---|
| 1 | Argo CD Pods | all Running | ✅ | `04a` |
| 2 | Application | Synced, Healthy | ✅ | `05a`, `05c`, `09f` |
| 3 | No Helm release | `helm list` empty | ✅ | `06` |
| 4 | App probes | readiness `/ready`, liveness `/health` | ✅ | `02b` (rendered manifest), `07c` (dev values on `/ready`), `07d` (Pods wait at `0/1` until `/ready` passes) |
| 5 | MySQL probes | startup, liveness, readiness, exec | ✅ | `mysql-write.yaml`, `mysql-read.yaml`; MySQL Pods `1/1` Ready with 0 restarts (`07g`) |
| 6 | Rollout settings | `maxSurge 1`, `maxUnavailable 0` | ✅ | `02b`; behavior in `07d`/`07e` (old Pod terminates only after the new one is `1/1`) |
| 7 | preStop | `["sleep","5"]` | ✅ | `02b` |
| 8 | Ready endpoint | `/ready` returns 200 | ✅ | `07d`: task5 Pods reached `1/1`, which only happens when `/ready` returns 200 |
| 9 | Version | `task5` | ✅ | `07f`, `09f` |
| 10 | Zero downtime | no FAILED | ✅ | release `07i`–`07k`, rollback `09b`–`09d`, re-release `09f` (`grep -c FAILED` = 0) |
| 11 | Self-heal | back to 2/2 | ✅ | `08a`, `08b` |
| 12 | Rollback in Git | release + Revert | ✅ | `09a`, `09e` |
| 13 | PDB | MIN AVAILABLE 1, ALLOWED 1 | ✅ | `10a`, `10b` |
| 14 | Drain | all nodes Ready after uncordon | ⏳ not run | Lab time ran out right before `kubectl drain`; preparation in `10a`/`10b` |
| 15 | Data kept | message id 3 still there | ◑ | Message id 3 written on task3 (`06`); the same `mysql-write-7d4b8bc89f-9dt2v` Pod (0 restarts, hostPath PV on node-01) served writes through all three releases (`07f`, `07g`, `09f`). `/api/messages` was not re-read before the lab ended |

### What the drain would have shown (plan for check 14)

```bash
kubectl drain node-02 --ignore-daemonsets --delete-emptydir-data
kubectl get pods -n webapp-stack -o wide        # both app Pods on node-01
kubectl uncordon node-02
kubectl get nodes                                # all Ready, no SchedulingDisabled
```

Expected: the drain evicts the app Pod on `node-02`. The PDB allows that one eviction, because the other replica on `node-01` stays Ready.
The Deployment creates a replacement on `node-01`. If the drain tried to evict a second app Pod while only one was Ready, it would print `Cannot evict pod as it would violate the pod's disruption budget` and retry every 5 s.
The Argo CD Pods are pinned to `node-02`, so they stay `Pending` until `uncordon`. The app keeps serving without Argo CD; only new syncs wait.

---

## 5. What I learned

- **Probes have different jobs.** Startup protects slow boots, liveness restarts a stuck process, and readiness controls traffic. Liveness must not depend on the database.
- **`maxUnavailable: 0` + readiness + `preStop`** is what makes a rolling update truly zero-downtime: new Pods must prove they're ready before old ones leave, and old ones get a few seconds to finish in-flight requests.
- **GitOps is a pull model.** I never ran `kubectl apply` or `helm upgrade` for the app. Git is the single source of truth, and Argo CD keeps pulling the cluster back to it, like a thermostat pulls a room back to its set temperature.
- **`git revert` beats `git reset` for rollbacks.** It is a new, visible commit, needs no force-push, and leaves a complete audit trail.
- **Check what lives on a node before draining it.** Here the ingress controller would have taken the test's entry point down with it.
