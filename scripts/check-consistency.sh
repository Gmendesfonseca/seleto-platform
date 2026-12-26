#!/usr/bin/env bash
# Checks the strings that have to match across files and that no render would reject:
#   - each image in scripts/sources.txt is the one its chart deploys, tagged with the pinned commit
#   - database URLs and settings match what the database Applications create
#   - queue URLs name a queue that Floci creates
#   - the marketplace and the fake PSP share the webhook secret
#   - the URLs between the marketplace, the fake PSP and the ledger use the ports their charts serve
set -euo pipefail
# shellcheck source=scripts/lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

failures=0
expect() { # description expected actual
  [[ $2 == "$3" ]] && return
  printf 'FAIL  %s: expected "%s", got "%s"\n' "$1" "$2" "$3" >&2
  failures=$((failures + 1))
}

value_of() { # file key -> the first value of that key at any depth, unquoted
  awk -v key="$2:" '$1 == key { gsub(/"/, "", $2); print $2; exit }' "$1"
}

db_setting() { # database-release key -> the value its Application passes to the postgres chart
  local app="${ROOT_DIR}/argocd/apps/templates/$1.yaml"
  [[ -f $app ]] || return 0
  sed -n "s/.*\"$2\" \"\([^\"]*\)\".*/\1/p" "$app"
}

pins=0
while read -r name _ sha _; do
  [[ -z ${name:-} || ${name:0:1} == "#" ]] && continue
  values="${ROOT_DIR}/charts/${name}/values.yaml"
  expect "charts/${name} image.repository" "localhost:${REGISTRY_HOST_PORT}/seleto/${name}" "$(value_of "$values" repository)"
  expect "charts/${name} image.tag (scripts/sources.txt)" "${sha:0:7}" "$(value_of "$values" tag)"
  pins=$((pins + 1))
done <"${ROOT_DIR}/scripts/sources.txt"
((pins > 0)) || die "no image pin found in scripts/sources.txt"

db_password=$(value_of "${ROOT_DIR}/charts/postgres/values.yaml" password)
databases=0
queues=0
for values in "${ROOT_DIR}"/charts/*/values.yaml; do
  file=${values#"${ROOT_DIR}/"}

  while IFS=' ' read -r user password host database; do
    expect "${file} database URL user for ${host}" "$(db_setting "$host" username)" "$user"
    expect "${file} database URL password for ${host}" "$db_password" "$password"
    expect "${file} database URL name for ${host}" "$(db_setting "$host" database)" "$database"
    databases=$((databases + 1))
  done < <(sed -nE 's#.*(postgres|ecto)://([^:]+):([^@]+)@([^:/]+)(:[0-9]+)?/([^?" ]+).*#\2 \3 \4 \6#p' "$values")

  host=$(value_of "$values" DB_HOST)
  if [[ -n $host ]]; then
    expect "${file} DB_HOST ${host} has a database Application" yes "$([[ -n $(db_setting "$host" database) ]] && echo yes || echo no)"
    expect "${file} DB_PASSWORD" "$db_password" "$(value_of "$values" DB_PASSWORD)"
    for pair in DB_USERNAME:username DB_DATABASE:database; do
      actual=$(value_of "$values" "${pair%:*}")
      [[ -z $actual ]] || expect "${file} ${pair%:*}" "$(db_setting "$host" "${pair#*:}")" "$actual"
    done
    databases=$((databases + 1))
  fi

  while read -r queue; do
    expect "${file} queue ${queue} is created by charts/floci" yes \
      "$(grep -qE "^ *- name: ${queue}\$" "${ROOT_DIR}/charts/floci/values.yaml" && echo yes || echo no)"
    queues=$((queues + 1))
  done < <(sed -nE 's#.*http://floci:4566/000000000000/([A-Za-z0-9_-]+).*#\1#p' "$values")
done
((databases > 0)) || die "no database setting found in the charts"
((queues > 0)) || die "no queue URL found in the charts"

webhook_secret=$(value_of "${ROOT_DIR}/charts/psp/values.yaml" PSP_WEBHOOK_SECRET)
[[ -n $webhook_secret ]] || die "no PSP_WEBHOOK_SECRET in charts/psp/values.yaml"
expect "charts/marketplace PSP_WEBHOOK_SECRET (charts/psp)" "$webhook_secret" \
  "$(value_of "${ROOT_DIR}/charts/marketplace/values.yaml" PSP_WEBHOOK_SECRET)"

service_url() { # variable chart [path] [caller] -> the caller (marketplace by default) must reach that chart on the port it serves
  local port
  port=$(value_of "${ROOT_DIR}/charts/$2/values.yaml" port)
  expect "charts/${4:-marketplace} $1 (charts/$2)" "http://$2:${port}${3:-}" \
    "$(value_of "${ROOT_DIR}/charts/${4:-marketplace}/values.yaml" "$1")"
}
service_url PSP_URL psp
service_url PSP_CALLBACK_URL marketplace /webhooks/psp
service_url LEDGER_URL ledger
service_url PSP_PAYOUT_CALLBACK_URL marketplace /webhooks/psp psp

((failures == 0)) || die "${failures} mismatched values"
log "consistent: ${pins} image pins, ${databases} database settings, ${queues} queue URLs"
