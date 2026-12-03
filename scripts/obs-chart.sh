#!/usr/bin/env bash
# Prints "<repo> <chart> <version>" for an observability component, read from its Argo CD Application so the
# pin has one source of truth.
#   scripts/obs-chart.sh loki
set -euo pipefail
# shellcheck source=scripts/lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

require_tools helm
component=${1:?usage: obs-chart.sh <component>}

app=$(helm template apps "${ROOT_DIR}/argocd/apps" --show-only "templates/obs-${component}.yaml")
repo=$(awk '/^    - repoURL:/ { print $3; exit }' <<<"$app")
chart=$(awk '/^      chart:/ { print $2; exit }' <<<"$app")
version=$(awk '/^      targetRevision:/ { gsub(/"/, "", $2); print $2; exit }' <<<"$app")
[[ -n $repo && -n $chart && -n $version ]] || die "could not read the chart source of obs-${component}"
echo "$repo $chart $version"
