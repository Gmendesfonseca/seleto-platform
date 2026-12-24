# 0002. A local registry and sources pinned by commit

Status: accepted

## Context

The service images are not published anywhere. The cluster has to run them from source that does not drift,
and the same manifests should work on a cluster that pulls from a registry.

## Decision

- **Images are built from pinned commits.** `scripts/sources.txt` lists each service with its repository,
  full commit SHA, optional build subdirectory and target. `scripts/images.sh` builds
  each repository's git URL with `#<sha>[:subdir]` appended directly, so no service code is vendored here
  and the build context is exactly that commit. The image tag is the seven-character SHA, which the charts
  use as the tag with `imagePullPolicy: IfNotPresent`.
- **Images go to a registry container, not into the node with `kind load`.** The registry (`registry:3`) runs
  as `seleto-registry` on `127.0.0.1:15500` and is attached to the kind network. Each node's containerd gets a
  `hosts.toml` for `localhost:15500` that points at the container, as in the kind local-registry recipe. The
  charts therefore reference `localhost:15500/seleto/<name>:<tag>`, a normal registry reference that works
  unchanged against any registry that serves the same path. `kind load` would copy images into one node's
  store: it is invisible to anything but that node, has to be repeated after a cluster re-create, and hides
  pull errors that a real cluster would hit.
- **Builds run in a dedicated BuildKit builder** (`seleto-builder`) that pushes straight to the registry, so
  the host Docker image store is not filled with intermediate images, and `scripts/down.sh` removes it.
- **Idempotent.** `scripts/images.sh` skips an image whose tag already exists in the registry, and the
  registry volume survives a cluster re-create, so a second `up.sh` rebuilds nothing.

## Consequences

- Building needs outbound access to GitHub and the base image registries, and several GB of disk.
- Bumping a service is a one-line change in `scripts/sources.txt` plus the matching image tag in its chart;
  `scripts/check-consistency.sh` fails when the two differ.
- The registry is plain HTTP on loopback; it is not a model for a shared registry.
