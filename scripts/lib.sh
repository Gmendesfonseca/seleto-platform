# shellcheck shell=bash
# shellcheck disable=SC2034
# Shared settings for the scripts in this directory. Sourced, not executed.
CLUSTER_NAME=seleto
KUBE_CONTEXT=kind-seleto
REGISTRY_NAME=seleto-registry
REGISTRY_VOLUME=seleto-registry-data
REGISTRY_HOST_PORT=15500
BUILDER_NAME=seleto-builder
BUILDKIT_IMAGE=moby/buildkit:v0.35.0
REGISTRY_IMAGE=registry:3.1.2
ARGOCD_CHART_VERSION=10.18.1
MIN_FREE_GB=8

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

log() { printf '==> %s\n' "$*"; }
die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

# kubectl and helm are always pinned to this cluster's context.
kc() { kubectl --context "$KUBE_CONTEXT" "$@"; }

require_tools() {
  local tool
  for tool in "$@"; do
    command -v "$tool" >/dev/null 2>&1 || die "missing required tool: $tool"
  done
}

check_disk() {
  local free_kb
  free_kb=$(df --output=avail -k "$HOME" | tail -n 1 | tr -d ' ')
  if ((free_kb < MIN_FREE_GB * 1024 * 1024)); then
    die "less than ${MIN_FREE_GB}GB free under \$HOME; free some space first"
  fi
}
