#!/usr/bin/env bash
# Checks the running cluster end to end and exits non-zero on the first failed group of checks:
#   1. every Argo CD Application is Synced and Healthy (bounded wait)
#   2. the api and the ledger answer their health endpoints
#   3. the money path: gig -> bid -> accept -> fund -> release, then the ledger balances
#   4. observability: Grafana's datasources return real logs, metrics and traces, and the dashboards exist
#   5. GitOps self-heal: scaling the ledger to zero is reverted by Argo CD
# EXPECTED_PAYABLE_CENTS, EXPECTED_LOG_SERVICE and EXPECTED_TRACE_SERVICE override what the checks expect,
# which proves they can fail.
# shellcheck disable=SC2329  # functions reached through trap and wait_until
set -uo pipefail
# shellcheck source=scripts/lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

require_tools kubectl curl jq ss

NS="${NAMESPACE:-seleto}"
APPS_WAIT_SECONDS="${APPS_WAIT_SECONDS:-1200}"
WAIT_SECONDS="${WAIT_SECONDS:-90}"
HEAL_SECONDS="${HEAL_SECONDS:-120}"
API_PORT="${API_PORT:-15000}"
MARKETPLACE_PORT="${MARKETPLACE_PORT:-15300}"
LEDGER_PORT="${LEDGER_PORT:-15401}"
GRAFANA_PORT="${GRAFANA_PORT:-15030}"
OBS_NAMESPACE="${OBS_NAMESPACE:-observability}"
OBS_WAIT_SECONDS="${OBS_WAIT_SECONDS:-240}"
EXPECTED_LOG_SERVICE="${EXPECTED_LOG_SERVICE:-ledger}"
EXPECTED_TRACE_SERVICE="${EXPECTED_TRACE_SERVICE:-seleto-backend}"
COMPANY_EMAIL="${DEMO_COMPANY_EMAIL:-talent@acme.example.com}"
CANDIDATE_EMAIL="${DEMO_CANDIDATE_EMAIL:-ana@candidates.example.com}"
# Matches the demo-only password in charts/api/values.yaml.
PASSWORD="${DEMO_PASSWORD:-demo-only-not-a-secret}"
AMOUNT_CENTS="${GIG_AMOUNT_CENTS:-900}"
EXPECTED_PAYABLE="${EXPECTED_PAYABLE_CENTS:-$AMOUNT_CENTS}"

API="http://127.0.0.1:${API_PORT}/api/v1"
MARKETPLACE="http://127.0.0.1:${MARKETPLACE_PORT}"
LEDGER="http://127.0.0.1:${LEDGER_PORT}"

failures=0
checks=0
pids=()

cleanup() {
  local pid
  for pid in "${pids[@]}"; do kill "$pid" 2>/dev/null || true; done
}
trap cleanup EXIT

check() { # description expected actual
  checks=$((checks + 1))
  if [[ $2 == "$3" ]]; then
    echo "ok    $1"
  else
    echo "FAIL  $1 (expected $2, got $3)"
    failures=$((failures + 1))
  fi
}

finish() {
  echo "== summary"
  echo "$checks checks, $failures failed"
  ((failures == 0))
  exit $?
}

# wait_until SECONDS command... : polls once a second until the command succeeds or the deadline passes
wait_until() {
  local deadline=$((SECONDS + $1))
  shift
  until "$@"; do
    ((SECONDS < deadline)) || return 1
    sleep 1
  done
}

forward() { # service local-port remote-port [namespace]
  if ss -ltn "sport = :$2" | grep -q LISTEN; then
    echo "FAIL  local port $2 is already in use"
    failures=$((failures + 1))
    finish
  fi
  # Not through kc: a background function call would leave kubectl running after the trap kills its subshell.
  kubectl --context "$KUBE_CONTEXT" -n "${4:-$NS}" port-forward --address 127.0.0.1 "svc/$1" "$2:$3" >/dev/null 2>&1 &
  pids+=("$!")
}

apps_ready() {
  local out
  out=$(kc -n argocd get applications -o json 2>/dev/null) || return 1
  jq -e '.items | length > 0 and all(.[]; .status.sync.status == "Synced" and .status.health.status == "Healthy")' <<<"$out" >/dev/null
}

echo "== Argo CD Applications"
if wait_until "$APPS_WAIT_SECONDS" apps_ready; then
  check "every Application is Synced and Healthy" yes yes
else
  check "every Application is Synced and Healthy" yes no
  kc -n argocd get applications -o custom-columns=NAME:.metadata.name,SYNC:.status.sync.status,HEALTH:.status.health.status
  finish
fi
kc -n argocd get applications -o custom-columns=NAME:.metadata.name,SYNC:.status.sync.status,HEALTH:.status.health.status

forward api "$API_PORT" 5000
forward marketplace "$MARKETPLACE_PORT" 3000
forward ledger "$LEDGER_PORT" 8080
status_of() { curl -s -o /dev/null -w '%{http_code}' --max-time 5 "$1" 2>/dev/null; }
reachable() { [[ $(status_of "$1") == 200 ]]; }

echo "== health"
wait_until "$WAIT_SECONDS" reachable "http://127.0.0.1:${API_PORT}/docs" || true
wait_until "$WAIT_SECONDS" reachable "${LEDGER}/health" || true
wait_until "$WAIT_SECONDS" reachable "${MARKETPLACE}/health" || true
check "the api answers" 200 "$(status_of "http://127.0.0.1:${API_PORT}/docs")"
check "the marketplace is healthy" 200 "$(status_of "${MARKETPLACE}/health")"
check "the ledger is healthy" ok "$(curl -s --max-time 5 "${LEDGER}/health" | jq -r .status 2>/dev/null)"
((failures == 0)) || finish

STATUS=
BODY=
json() { # method url token [body] -> sets STATUS and BODY
  local args=(-s --max-time 15 -w '\n%{http_code}' -X "$1" "$2" -H 'Content-Type: application/json')
  [[ -n ${3:-} ]] && args+=(-H "Authorization: Bearer $3")
  [[ -n ${4:-} ]] && args+=(--data "$4")
  local out
  out=$(curl "${args[@]}") || { STATUS=000; BODY=; return; }
  STATUS=${out##*$'\n'}
  BODY=${out%$'\n'*}
}

signin() { # email -> access token
  json POST "$API/auth/signin" "" "$(jq -nc --arg email "$1" --arg password "$PASSWORD" '{email: $email, password: $password}')"
  jq -r '.accessToken // empty' <<<"$BODY"
}

claim() { # token claim
  cut -d. -f2 <<<"$1" | tr '_-' '/+' | base64 -d 2>/dev/null | jq -r ".$2 // empty"
}

balance() { # account -> cents, 0 for an account the ledger has not seen
  local out code
  out=$(curl -s --max-time 5 -w '\n%{http_code}' "$LEDGER/balances/$(jq -rn --arg a "$1" '$a|@uri')") || { echo unreachable; return; }
  code=${out##*$'\n'}
  if [[ $code == 404 ]]; then echo 0; else jq -r .balanceCents <<<"${out%$'\n'*}"; fi
}

echo "== money path: gig -> fund -> release -> ledger"
signin_ok() { [[ -n $(signin "$1") ]]; }
wait_until "$WAIT_SECONDS" signin_ok "$COMPANY_EMAIL" || true
wait_until "$WAIT_SECONDS" signin_ok "$CANDIDATE_EMAIL" || true
COMPANY=$(signin "$COMPANY_EMAIL")
CANDIDATE=$(signin "$CANDIDATE_EMAIL")
check "the seeded company and candidate can sign in" yes "$([[ -n $COMPANY && -n $CANDIDATE ]] && echo yes || echo no)"
PROFILE=$(claim "$CANDIDATE" profileId)
check "the candidate token carries a profileId" yes "$([[ -n $PROFILE ]] && echo yes || echo no)"
if ((failures == 0)); then
  PAYABLE="candidate_payable:${PROFILE}"
  payable_before=$(balance "$PAYABLE")

  json POST "$MARKETPLACE/gigs" "$COMPANY" '{"title":"Cluster check","description":"Money path","budget_cents":'"$AMOUNT_CENTS"'}'
  check "the company posts a gig" 201 "$STATUS"
  GIG=$(jq -r '.id // empty' <<<"$BODY")
  json POST "$MARKETPLACE/gigs/$GIG/bids" "$CANDIDATE" '{"amount_cents":'"$AMOUNT_CENTS"',"message":"I can do it"}'
  check "the candidate bids" 201 "$STATUS"
  BID=$(jq -r '.id // empty' <<<"$BODY")
  json POST "$MARKETPLACE/gigs/$GIG/bids/$BID/accept" "$COMPANY"
  check "the company accepts the bid" 200 "$STATUS"
  json POST "$MARKETPLACE/gigs/$GIG/escrow/fund" "$COMPANY"
  check "the company funds the escrow" 201 "$STATUS"

  escrow_is() { json GET "$MARKETPLACE/gigs/$GIG/escrow" "$COMPANY"; [[ $(jq -r .status <<<"$BODY") == "$1" ]]; }
  ledger_has() { [[ $(balance "$1") == "$2" ]]; }

  wait_until "$WAIT_SECONDS" escrow_is funded || true
  check "the marketplace marks the escrow funded" yes "$(escrow_is funded && echo yes || echo no)"
  wait_until "$WAIT_SECONDS" ledger_has "escrow:$GIG" "$AMOUNT_CENTS" || true
  check "the ledger holds the funded amount in escrow:$GIG" "$AMOUNT_CENTS" "$(balance "escrow:$GIG")"

  json POST "$MARKETPLACE/gigs/$GIG/escrow/release" "$COMPANY"
  check "the company releases the escrow" 200 "$STATUS"
  payable_expected=$((payable_before + EXPECTED_PAYABLE))
  wait_until "$WAIT_SECONDS" ledger_has "escrow:$GIG" 0 || true
  wait_until "$WAIT_SECONDS" ledger_has "$PAYABLE" "$payable_expected" || true
  check "escrow:$GIG is empty in the ledger" 0 "$(balance "escrow:$GIG")"
  check "$PAYABLE grew by the accepted bid" "$payable_expected" "$(balance "$PAYABLE")"
  check "the whole ledger sums to zero" "true 0" \
    "$(curl -s --max-time 5 "$LEDGER/invariants" | jq -r '"\(.balanced) \(.lineSum)"' 2>/dev/null)"
fi

echo "== observability"
OBS_APPS=(obs-loki obs-tempo obs-prometheus obs-otel-collector obs-grafana obs-dashboards)
for app in "${OBS_APPS[@]}"; do
  check "$app is Synced and Healthy" "Synced Healthy" \
    "$(kc -n argocd get application "$app" -o jsonpath='{.status.sync.status} {.status.health.status}' 2>/dev/null)"
done

GRAFANA_PASSWORD=$(kc -n "$OBS_NAMESPACE" get secret grafana-admin -o jsonpath='{.data.admin-password}' 2>/dev/null | base64 -d)
check "the Grafana admin Secret exists" yes "$([[ -n $GRAFANA_PASSWORD ]] && echo yes || echo no)"
forward grafana "$GRAFANA_PORT" 80 "$OBS_NAMESPACE"
GRAFANA="http://127.0.0.1:${GRAFANA_PORT}"

# Credentials go through curl's config on stdin so they never appear in a process listing or in the output.
grafana() { # path [curl args...]
  local path=$1
  shift
  curl -s --max-time 20 -K - "$@" "${GRAFANA}${path}" <<<"user = \"admin:${GRAFANA_PASSWORD}\""
}
grafana_up() { [[ $(status_of "${GRAFANA}/api/health") == 200 ]]; }
wait_until "$WAIT_SECONDS" grafana_up || true
check "Grafana answers" 200 "$(status_of "${GRAFANA}/api/health")"
check "anonymous access is off (unauthenticated search is refused)" 401 "$(status_of "${GRAFANA}/api/search")"

for uid in prometheus loki tempo; do
  check "datasource $uid is provisioned and healthy" OK \
    "$(grafana "/api/datasources/uid/${uid}/health" | jq -r '.status // empty' 2>/dev/null)"
done

loki_lines() { # selector -> number of log lines from the last hour
  grafana /api/datasources/proxy/uid/loki/loki/api/v1/query_range -G \
    --data-urlencode "query=$1" --data-urlencode limit=50 \
    --data-urlencode "start=$(($(date +%s) - 3600))000000000" |
    jq -r '[.data.result[]?.values | length] | add // 0' 2>/dev/null
}
prom_value() { # promql -> first value of the instant query, 0 when empty
  grafana /api/datasources/proxy/uid/prometheus/api/v1/query -G --data-urlencode "query=$1" |
    jq -r '.data.result[0].value[1] // 0' 2>/dev/null
}
tempo_traces() { # service -> number of traces found in the last hour
  local now
  now=$(date +%s)
  grafana /api/datasources/proxy/uid/tempo/api/search -G \
    --data-urlencode "tags=service.name=$1" --data-urlencode limit=5 \
    --data-urlencode "start=$((now - 3600))" --data-urlencode "end=$((now + 60))" |
    jq -r '.traces | length' 2>/dev/null
}
# Numbers only: a failed query prints nothing, which must not count as a positive value.
positive() { local v; v=$("$@"); [[ $v =~ ^[0-9]+(\.[0-9]+)?$ && $v != 0 ]]; }
has_logs() { local n; n=$(loki_lines "$1"); [[ $n =~ ^[0-9]+$ ]] && ((n > 0)); }
has_traces() { local n; n=$(tempo_traces "$1"); [[ $n =~ ^[0-9]+$ ]] && ((n > 0)); }

LOG_SELECTOR="{k8s_namespace_name=\"${NS}\", service_name=\"${EXPECTED_LOG_SERVICE}\"}"
CPU_QUERY="count(k8s_pod_cpu_usage{k8s_namespace_name=\"${NS}\"})"
MEMORY_QUERY="count(k8s_pod_memory_working_set_bytes{k8s_namespace_name=\"${NS}\"})"
wait_until "$OBS_WAIT_SECONDS" has_logs "$LOG_SELECTOR" || true
check "Loki returns log lines for ${NS}/${EXPECTED_LOG_SERVICE}" yes "$(has_logs "$LOG_SELECTOR" && echo yes || echo no)"
wait_until "$OBS_WAIT_SECONDS" positive prom_value "$CPU_QUERY" || true
check "Prometheus has pod CPU series for namespace ${NS}" yes "$(positive prom_value "$CPU_QUERY" && echo yes || echo no)"
check "Prometheus has pod memory series for namespace ${NS}" yes "$(positive prom_value "$MEMORY_QUERY" && echo yes || echo no)"
wait_until "$OBS_WAIT_SECONDS" has_traces "$EXPECTED_TRACE_SERVICE" || true
check "Tempo has a trace for ${EXPECTED_TRACE_SERVICE}" yes "$(has_traces "$EXPECTED_TRACE_SERVICE" && echo yes || echo no)"
echo "      sample: $(loki_lines "$LOG_SELECTOR") log lines, $(prom_value "$CPU_QUERY") pods with CPU series, $(tempo_traces "$EXPECTED_TRACE_SERVICE") traces"

for uid in cluster-consumption seleto-services logs; do
  check "dashboard $uid exists" "$uid" "$(grafana "/api/dashboards/uid/${uid}" | jq -r '.dashboard.uid // empty' 2>/dev/null)"
done

echo "== GitOps self-heal"
declared=$(kc -n "$NS" get deploy/ledger -o jsonpath='{.spec.replicas}')
kc -n "$NS" scale deploy/ledger --replicas=0 >/dev/null
check "ledger scaled to zero by hand" 0 "$(kc -n "$NS" get deploy/ledger -o jsonpath='{.spec.replicas}')"
restored() {
  [[ $(kc -n "$NS" get deploy/ledger -o jsonpath='{.spec.replicas}') == "$declared" ]] &&
    [[ $(kc -n "$NS" get deploy/ledger -o jsonpath='{.status.availableReplicas}') == "$declared" ]]
}
wait_until "$HEAL_SECONDS" restored || true
check "Argo CD restored the declared replicas ($declared) within ${HEAL_SECONDS}s" "$declared" \
  "$(kc -n "$NS" get deploy/ledger -o jsonpath='{.status.availableReplicas}')"

finish
