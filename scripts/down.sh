#!/usr/bin/env bash
# Removes everything up.sh and images.sh created: the cluster, the registry container and its volume,
# and the build cache. PURGE_IMAGES=1 also removes the node and registry images that were pulled.
set -euo pipefail
# shellcheck source=scripts/lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

require_tools docker kind

log "deleting kind cluster $CLUSTER_NAME"
kind delete cluster --name "$CLUSTER_NAME"

log "removing registry $REGISTRY_NAME and volume $REGISTRY_VOLUME"
docker rm -f "$REGISTRY_NAME" >/dev/null 2>&1 || true
docker volume rm "$REGISTRY_VOLUME" >/dev/null 2>&1 || true

log "removing builder $BUILDER_NAME"
docker buildx rm --force "$BUILDER_NAME" >/dev/null 2>&1 || true
if [[ -f "${ROOT_DIR}/.cache/buildkit-pulled" ]]; then
  docker rmi "$BUILDKIT_IMAGE" >/dev/null 2>&1 || true
  rm -f "${ROOT_DIR}/.cache/buildkit-pulled"
fi

if [[ ${PURGE_IMAGES:-0} == 1 ]]; then
  node_image=$(sed -n 's/^ *image: *//p' "${ROOT_DIR}/kind/cluster.yaml" | head -n 1)
  log "removing pulled images"
  docker rmi "$REGISTRY_IMAGE" "$node_image" >/dev/null 2>&1 || true
fi
log "done"
