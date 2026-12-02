# 0001. kind, Argo CD and an app-of-apps

Status: accepted

## Context

Seleto is four independently built services (API, notifications, marketplace with its fake PSP, ledger) plus
their databases and an AWS emulator. This repository should show them running on Kubernetes the way a team
would operate them, on one laptop, with a deployment story that is GitOps rather than `kubectl apply`.

## Decision

- **Cluster: kind, one node.** kind runs Kubernetes in a single container, pins the node image by digest, and
  has a documented local-registry recipe. k3d is equally light but uses its own k3s distribution and its own
  registry wiring; minikube is heavier (VM or large container) and its image workflow leans on `minikube
  image load`. kind gives upstream Kubernetes, which keeps the charts honest for a real cluster.
- **Argo CD installed once by Helm, everything else by Argo CD.** `scripts/up.sh` is the only imperative step:
  it installs the Argo CD chart and applies `argocd/root.yaml`. From there Argo CD owns the cluster.
- **App-of-apps.** The root Application points at `argocd/apps`, a small Helm chart with one Application
  template per component. Sync waves on those Applications order databases and Floci, then the fake PSP, then
  the services; each service chart runs its migration as a pre-sync hook, so a migration lands before its
  service. Automated sync with prune and self-heal means a hand-edited cluster converges back to Git, which
  `scripts/verify.sh` proves by scaling the ledger to zero.
- **Argo CD syncs from GitHub, not from the working tree.** The root chart takes `repoURL` and `revision`
  values (default `main`). `REVISION=<branch> scripts/up.sh` points the whole tree at a branch, so a change
  can be exercised on a real cluster before it merges.

## Consequences

- The cluster needs outbound access to GitHub for the Argo CD repo server, and a pushed revision to sync.
- Uncommitted chart edits are not visible to Argo CD; push first.
- Demo credentials live in chart values files marked demo-only. A real environment would replace them with a
  secrets manager and would not use a local registry.
