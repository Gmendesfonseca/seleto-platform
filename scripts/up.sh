#!/usr/bin/env bash
# Brings the whole stack up from nothing, and is safe to run again.
#   REVISION=<branch|tag|sha> scripts/up.sh   # which git revision Argo CD syncs (default: main)
set -euo pipefail
# shellcheck source=scripts/lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

REVISION="${REVISION:-main}"
REPO_URL="${REPO_URL:-https://github.com/Gmendesfonseca/seleto-platform.git}"

require_tools docker kind kubectl helm jq curl openssl
check_disk

log "registry $REGISTRY_NAME on 127.0.0.1:${REGISTRY_HOST_PORT}"
if [[ -z $(docker ps -aq --filter "name=^${REGISTRY_NAME}$") ]]; then
  docker run -d --restart=always --name "$REGISTRY_NAME" \
    -p "127.0.0.1:${REGISTRY_HOST_PORT}:5000" \
    -v "${REGISTRY_VOLUME}:/var/lib/registry" "$REGISTRY_IMAGE" >/dev/null
elif [[ $(docker inspect -f '{{.State.Running}}' "$REGISTRY_NAME") != true ]]; then
  docker start "$REGISTRY_NAME" >/dev/null
fi

log "kind cluster $CLUSTER_NAME"
if ! kind get clusters 2>/dev/null | grep -qx "$CLUSTER_NAME"; then
  kind create cluster --config "${ROOT_DIR}/kind/cluster.yaml"
fi

# Nodes resolve localhost:<port> through a hosts.toml that points at the registry container.
for node in $(kind get nodes --name "$CLUSTER_NAME"); do
  docker exec "$node" mkdir -p "/etc/containerd/certs.d/localhost:${REGISTRY_HOST_PORT}"
  docker exec -i "$node" sh -c "cat > /etc/containerd/certs.d/localhost:${REGISTRY_HOST_PORT}/hosts.toml" <<TOML
[host."http://${REGISTRY_NAME}:5000"]
TOML
done
if [[ $(docker inspect -f '{{json .NetworkSettings.Networks.kind}}' "$REGISTRY_NAME") == null ]]; then
  docker network connect kind "$REGISTRY_NAME"
fi
kc apply -f - >/dev/null <<YAML
apiVersion: v1
kind: ConfigMap
metadata:
  name: local-registry-hosting
  namespace: kube-public
data:
  localRegistryHosting.v1: |
    host: "localhost:${REGISTRY_HOST_PORT}"
    help: "https://kind.sigs.k8s.io/docs/user/local-registry/"
YAML

"${ROOT_DIR}/scripts/images.sh"

log "Argo CD chart ${ARGOCD_CHART_VERSION}"
helm repo add argo https://argoproj.github.io/argo-helm --force-update >/dev/null
helm --kube-context "$KUBE_CONTEXT" upgrade --install argocd argo/argo-cd \
  --version "$ARGOCD_CHART_VERSION" --namespace argocd --create-namespace \
  --values "${ROOT_DIR}/bootstrap/argocd-values.yaml" --wait --timeout 10m

# Generated once and kept across runs; the value is never printed and is not in git.
log "Grafana admin Secret"
kc create namespace observability --dry-run=client -o yaml | kc apply -f - >/dev/null
if ! kc -n observability get secret grafana-admin >/dev/null 2>&1; then
  kc -n observability create secret generic grafana-admin --from-literal=admin-user=admin \
    --from-file=admin-password=<(printf '%s' "$(openssl rand -hex 16)") >/dev/null
fi

log "root Application (repo ${REPO_URL}, revision ${REVISION})"
kc apply --dry-run=client -o json -f "${ROOT_DIR}/argocd/root.yaml" |
  jq --arg url "$REPO_URL" --arg rev "$REVISION" '
    .spec.source.repoURL = $url
    | .spec.source.targetRevision = $rev
    | .spec.source.helm.valuesObject.repoURL = $url
    | .spec.source.helm.valuesObject.revision = $rev' |
  kc apply -f -

log "done: run scripts/verify.sh to wait for every Application to be Synced and Healthy"
