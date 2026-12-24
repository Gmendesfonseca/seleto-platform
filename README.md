# seleto-platform

[![CI](https://github.com/Gmendesfonseca/seleto-platform/actions/workflows/ci.yml/badge.svg)](https://github.com/Gmendesfonseca/seleto-platform/actions/workflows/ci.yml)

GitOps for Seleto on a local kind cluster: Helm charts for every service, deployed by Argo CD from this
repository using an app-of-apps. The services are built from pinned commits of their own repositories into a
local registry, so nothing is vendored here.

## How it fits together

```mermaid
flowchart LR
  src["service repos<br/>(pinned commits)"] -->|scripts/images.sh<br/>BuildKit| reg["seleto-registry<br/>127.0.0.1:15500"]
  reg -->|containerd hosts.toml| kind["kind cluster 'seleto'<br/>1 node"]
  git["this repo on GitHub<br/>(REVISION)"] -->|sync| argo["Argo CD"]
  subgraph kind
    argo -->|root app-of-apps| apps["Applications<br/>wave 0 databases, redis, floci<br/>wave 1 psp<br/>wave 2 api, notifications,<br/>marketplace, ledger<br/>wave 3 loki, tempo, prometheus<br/>wave 4 collector, grafana,<br/>dashboards"]
  end
```

| Chart | What it deploys |
| --- | --- |
| `charts/postgres` | one PostgreSQL StatefulSet per database (`api-db`, `notifications-db`, `marketplace-db`, `ledger-db`) |
| `charts/redis` | ephemeral Redis for the API |
| `charts/floci` | Floci AWS emulator and a post-install Job that creates the SQS queues and the ledger dead-letter queue |
| `charts/api` | API, schema migration (pre-sync hook) and demo seed (post-sync hook) |
| `charts/notifications` | notifications service (migrates on start) |
| `charts/marketplace` | marketplace, outbox relay Deployment and migration (pre-sync hook) |
| `charts/psp` | fake payment provider |
| `charts/ledger` | double-entry ledger (migrates on start) |
| `library/seleto` | library chart with the Deployment, Service and hook Job templates the service charts share |
| `observability/` | values for the collector, Loki, Tempo, Prometheus and Grafana, and the `dashboards` chart |

Design decisions: [ADR 0001](docs/adr/0001-kind-argocd-app-of-apps.md),
[ADR 0002](docs/adr/0002-local-registry-and-pinned-sources.md),
[ADR 0003](docs/adr/0003-otel-collector-pipeline.md).

## Observability

An OpenTelemetry Collector gathers container logs, kubelet and cluster metrics and the OTLP traces the API and
notifications export, and sends them to Loki, Prometheus and Tempo. Grafana reads all three, with three
dashboards: cluster consumption, Seleto services and logs. Each component is an Argo CD Application in the
`observability` namespace, from a pinned upstream chart plus a values file in `observability/`.

```sh
kubectl --context kind-seleto -n observability port-forward svc/grafana 15030:80
kubectl --context kind-seleto -n observability get secret grafana-admin -o jsonpath='{.data.admin-password}' | base64 -d
```

Open http://127.0.0.1:15030 and sign in as `admin`. The stack requests 816 MiB of memory (limits total 2432 MiB, summed from
the values files, not measured) and adds a few hundred megabytes of disk, with six-hour retention and no persistent volumes. See
[docs/observability.md](docs/observability.md) for the pipeline and what each signal shows.

## Prerequisites

| Tool | Version used |
| --- | --- |
| Docker (with buildx) | 28.x |
| kind | 0.32.0 |
| kubectl | 1.36 |
| Helm | 3.21 |
| curl, jq, ss | any |

Disk: plan for about 10 GB free for the registry, the kind node, pulled base images and the build cache, plus
about 1 GB of images for the observability stack. The scripts refuse to start below 8 GB free.

## Use

```sh
scripts/up.sh      # registry, cluster, images, Argo CD, root Application (idempotent)
scripts/verify.sh  # waits for every Application to be Synced and Healthy, then checks the stack
scripts/down.sh    # deletes the cluster, the registry and its volume, the builder
```

`scripts/check-consistency.sh` compares the strings that must match across files: image tags against
`scripts/sources.txt`, database settings against the database Applications, queue names against Floci, the PSP
webhook secret, and the service URLs the marketplace calls. `scripts/images.sh`, and so `scripts/up.sh`, runs it
before building anything.

Each service chart links `library/seleto` into its `charts/` directory with a relative symlink, so Helm and Argo CD
render it straight from git, with no `helm dependency build`.

Argo CD syncs from GitHub, so a revision has to be pushed. `REVISION=<branch> scripts/up.sh` syncs that branch
instead of `main`; `REPO_URL` overrides the repository.

`scripts/verify.sh` checks that all Applications are Synced and Healthy, that the API, marketplace and ledger
answer, the money path (gig, bid, accept, fund, release, then the ledger balances), and that scaling the ledger
to zero is reverted by Argo CD. It also asks Grafana for the ledger's logs, pod CPU and memory series, a
`seleto-backend` trace and each dashboard. It exits non-zero on any failure.

Argo CD UI:

```sh
kubectl --context kind-seleto -n argocd port-forward svc/argocd-server 15080:80
kubectl --context kind-seleto -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d
```

Then open http://127.0.0.1:15080 and sign in as `admin`.

## Ports

All on 127.0.0.1.

| Port | What | When |
| --- | --- | --- |
| 15500 | local registry | while the stack is up |
| 15080 | Argo CD UI | the port-forward above |
| 15000 | API | `scripts/verify.sh` port-forward |
| 15300 | marketplace | `scripts/verify.sh` port-forward |
| 15401 | ledger | `scripts/verify.sh` port-forward |
| 15030 | Grafana | the port-forward above, and `scripts/verify.sh` |

## Notes

- Demo credentials in the charts' `values.yaml` are demo-only and exist only on the local cluster.
- No mail catcher runs here, so the notifications service retries the emails it cannot send.
- Floci keeps queues in memory: if its pod restarts, re-sync the `floci` Application to recreate them.
