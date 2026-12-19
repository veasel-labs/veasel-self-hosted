# Kubernetes GitOps (ArgoCD & Flux)

Ready-to-customize GitOps manifests for deploying `deploy/helm/veasel` via ArgoCD or Flux v2.

## Single-Writer SQLite WAL Invariants

Both manifests explicitly enforce the single-writer constraints required by Veasel's embedded SQLite WAL database:

1. `server.replicas: 1` (never scale the server Deployment above 1).
2. `strategy.type: Recreate` (enforced in `deploy/helm/veasel/templates/deployment.yaml` so the old pod releases the WAL lock before the new pod starts).
3. `server.persistence.accessModes: ["ReadWriteOnce"]` PVC.

## Prerequisites

Create the out-of-band Secret in the `veasel` namespace before syncing:

```bash
kubectl create namespace veasel --dry-run=client -o yaml | kubectl apply -f -
kubectl -n veasel create secret generic veasel-secrets \
  --from-literal=VEASEL_API_TOKEN="$(openssl rand -hex 32)" \
  --from-literal=VEASEL_MASTER_KEY="$(openssl rand -hex 32)"
```

## ArgoCD

Update `server.selfHosted.*` and `server.ingress.host` in [`argocd/application.yaml`](./argocd/application.yaml), then apply:

```bash
kubectl apply -f deploy/gitops/argocd/application.yaml
```

## Flux v2

Update `values.server.selfHosted.*` and `values.server.ingress.host` in [`flux/helmrelease.yaml`](./flux/helmrelease.yaml), then apply:

```bash
kubectl apply -f deploy/gitops/flux/gitrepository.yaml
kubectl apply -f deploy/gitops/flux/helmrelease.yaml
```
