# webapp-gitops

GitOps repository for the MLOps MENA Community Kubernetes course (Task 5).
Argo CD watches this repository and keeps the cluster equal to it.

```text
charts/webapp-stack/        Helm chart: app, MySQL write + 2 read replicas, probes, PDB, NetworkPolicy, Ingress
environments/dev/values.yaml  what differs for dev (the image tag and the readiness path)
argocd/application.yaml     the Argo CD Application "webapp" (namespace argocd)
```

- **Release** = change `environments/dev/values.yaml`, commit, push.
- **Rollback** = `git revert` the release commit, push.
- **Manual changes** in the cluster are undone by Argo CD (`selfHeal: true`).

The chart's Secret uses the course's test passwords. In a real project, use Sealed Secrets or
External Secrets instead of passwords in Git.
