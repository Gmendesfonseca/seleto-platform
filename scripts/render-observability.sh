#!/usr/bin/env bash
# Renders every observability component against the exact upstream chart version its Argo CD Application pins,
# using the values file kept in this repository. Output: <outdir>/obs-<component>.yaml
#   scripts/render-observability.sh <outdir>
set -euo pipefail
# shellcheck source=scripts/lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

require_tools helm
outdir=${1:?usage: render-observability.sh <outdir>}
mkdir -p "$outdir"

rendered=0
for template in "${ROOT_DIR}"/argocd/apps/templates/obs-*.yaml; do
  component=$(basename "$template" .yaml)
  component=${component#obs-}
  [[ $component == dashboards ]] && continue

  read -r repo chart version < <("${ROOT_DIR}/scripts/obs-chart.sh" "$component")
  log "${component}: ${chart} ${version} from ${repo}"
  helm template "$component" "$chart" --repo "$repo" --version "$version" --namespace observability \
    --values "${ROOT_DIR}/observability/${component}/values.yaml" >"${outdir}/obs-${component}.yaml"
  rendered=$((rendered + 1))
done
((rendered > 0)) || die "no observability component was rendered"
