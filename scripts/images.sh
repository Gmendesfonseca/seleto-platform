#!/usr/bin/env bash
# Builds each service image from its pinned git commit and pushes it to the local registry.
# The build runs in a dedicated BuildKit builder, so nothing lands in the host image store.
set -euo pipefail
# shellcheck source=scripts/lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

"$(dirname "${BASH_SOURCE[0]}")/check-consistency.sh"
require_tools docker curl
check_disk

REGISTRY_API="http://127.0.0.1:${REGISTRY_HOST_PORT}/v2"
PULLED_MARKER="${ROOT_DIR}/.cache/buildkit-pulled"

in_registry() { # name tag
  curl -fsI \
    -H 'Accept: application/vnd.oci.image.index.v1+json, application/vnd.oci.image.manifest.v1+json, application/vnd.docker.distribution.manifest.v2+json' \
    "${REGISTRY_API}/seleto/$1/manifests/$2" >/dev/null 2>&1
}

ensure_builder() {
  if docker buildx inspect "$BUILDER_NAME" >/dev/null 2>&1; then
    return
  fi
  log "creating BuildKit builder $BUILDER_NAME"
  if ! docker image inspect "$BUILDKIT_IMAGE" >/dev/null 2>&1; then
    mkdir -p "${ROOT_DIR}/.cache"
    : >"$PULLED_MARKER"
  fi
  docker buildx create --name "$BUILDER_NAME" --driver docker-container \
    --driver-opt "image=${BUILDKIT_IMAGE}" --driver-opt network=host >/dev/null
}

builder_ready=0
while read -r name repo sha subdir target dockerfile; do
  [[ -z ${name:-} || ${name:0:1} == "#" ]] && continue
  tag="${sha:0:7}"
  ref="localhost:${REGISTRY_HOST_PORT}/seleto/${name}:${tag}"
  if in_registry "$name" "$tag"; then
    log "$ref already in the registry"
    continue
  fi
  if ((builder_ready == 0)); then
    ensure_builder
    builder_ready=1
  fi
  context="https://github.com/Gmendesfonseca/${repo}.git#${sha}"
  [[ $subdir != "-" ]] && context="${context}:${subdir}"
  args=(--builder "$BUILDER_NAME" --provenance=false --file "$dockerfile" --tag "$ref" --push)
  [[ $target != "-" ]] && args+=(--target "$target")
  log "building $ref from $context"
  docker buildx build "${args[@]}" "$context"
  check_disk
done <"${ROOT_DIR}/scripts/sources.txt"
log "images ready"
