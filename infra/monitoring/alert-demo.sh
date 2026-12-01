#!/usr/bin/env bash
# Proves the critical alerts end to end by causing real (controlled, reversible) failures:
#   A) backend outage        -> MernBackendDown  (critical)
#   B) failing backup job    -> MernBackupFailed (critical)
#   C) failing ETL job       -> MernEtlJobFailed (warning)
# For each one it waits until Alertmanager has the alert, then repairs the cause and waits
# for the alert to resolve. Queries go through the API server's service proxy.
#
# Usage: infra/monitoring/alert-demo.sh [A|B|C ...]    (default: all)
set -euo pipefail
NS="${NAMESPACE:-mern}"
RELEASE="${RELEASE:-mern}"
MON="${MONITORING_NAMESPACE:-monitoring}"
TIMEOUT="${TIMEOUT:-420}"
bold=$'\e[1m'; green=$'\e[32m'; red=$'\e[31m'; off=$'\e[0m'

# Through the API server's service proxy: no port-forward, no tools needed in the images.
prom()  { kubectl get --raw "/api/v1/namespaces/$MON/services/kps-kube-prometheus-stack-prometheus:9090/proxy$1"; }
am()    { kubectl get --raw "/api/v1/namespaces/$MON/services/kps-kube-prometheus-stack-alertmanager:9093/proxy$1"; }
step()  { printf '\n%s=== %s  (%s)%s\n' "$bold" "$*" "$(date '+%F %T %Z')" "$off"; }

am_alerts() { # active alerts in Alertmanager for this namespace, one per line
  am "/api/v2/alerts?active=true&silenced=false" | jq -r --arg ns "$NS" \
    '.[] | select(.labels.namespace == $ns) | "\(.labels.alertname)\t\(.labels.severity)\t\(.status.state)\tsince \(.startsAt)\t\(.annotations.summary)"'
}

wait_alert() { # <alertname> <present|absent>
  local name="$1" want="$2" t0=$SECONDS
  printf 'waiting for %s to be %s in Alertmanager ' "$name" "$want"
  while (( SECONDS - t0 < TIMEOUT )); do
    if am_alerts | grep -q "^$name"$'\t'; then [[ $want == present ]] && break
    else [[ $want == absent ]] && break; fi
    printf '.'; sleep 10
  done
  printf ' %ds\n' $((SECONDS - t0))
  if (( SECONDS - t0 >= TIMEOUT )); then printf '%stimeout%s\n' "$red" "$off"; return 1; fi
}

job_from() { # <cronjob> <job-name> <jq filter applied to the container>
  kubectl -n "$NS" create job "$2" --from="cronjob/$1" --dry-run=client -o json \
    | jq ".spec.backoffLimit = 0 | .spec.template.spec.containers[0] |= ($3)" \
    | kubectl -n "$NS" apply -f - >/dev/null
  kubectl -n "$NS" wait --for=condition=failed "job/$2" --timeout=180s >/dev/null && echo "job/$2 failed (as intended)"
  kubectl -n "$NS" logs "job/$2" 2>/dev/null | grep -E '"level": ?"(error|critical)"' | tail -2 | cut -c1-220 || true
}

step "alert rules loaded in Prometheus"
prom "/api/v1/rules?type=alert" | jq -r '.data.groups[] | select(.name | startswith("'"$RELEASE"'.")) | .rules[] | "\(.labels.severity)\t\(.name)\t\(.state)"' | column -t

scenarios="${*:-A B C}"

if [[ $scenarios == *A* ]]; then
  step "A) backend outage: scale ${RELEASE}-backend to 0"
  replicas=$(kubectl -n "$NS" get deploy "$RELEASE-backend" -o jsonpath='{.spec.replicas}')
  # never leave the backend scaled down, even if this script fails or is interrupted
  trap 'kubectl -n "$NS" scale deploy "$RELEASE-backend" --replicas="$replicas" >/dev/null' EXIT
  kubectl -n "$NS" scale deploy "$RELEASE-backend" --replicas=0
  wait_alert MernBackendDown present
  am_alerts | column -t -s $'\t'
  step "A) repair: scale back to $replicas"
  kubectl -n "$NS" scale deploy "$RELEASE-backend" --replicas="$replicas"
  kubectl -n "$NS" rollout status deploy "$RELEASE-backend" --timeout=180s
  trap - EXIT
  wait_alert MernBackendDown absent && printf '%sMernBackendDown resolved%s\n' "$green" "$off"
fi

if [[ $scenarios == *B* ]]; then
  step "B) backup job with wrong database credentials"
  job="$RELEASE-backup-alertdemo-$(date +%s)"
  job_from "$RELEASE-backup" "$job" '.env |= map(if .name == "MONGO_PASSWORD" then {name, value: "wrong-password"} else . end)'
  wait_alert MernBackupFailed present
  am_alerts | column -t -s $'\t'
  step "B) repair: delete the failed demo job, take a good backup"
  kubectl -n "$NS" delete job "$job" >/dev/null
  "$(dirname "$0")/../scripts/mongo-backup.sh" backup | grep '"backup finished"' || true
  wait_alert MernBackupFailed absent && printf '%sMernBackupFailed resolved%s\n' "$green" "$off"
fi

if [[ $scenarios == *C* ]]; then
  step "C) ETL job for a GitHub owner that does not exist"
  job="$RELEASE-etl-alertdemo-$(date +%s)"
  # replace in place: env order matters, $(VAR) references only resolve to earlier entries
  job_from "$RELEASE-etl" "$job" '.env |= map(if .name == "GITHUB_OWNERS" then {name, value: "no-such-owner-alertdemo-0000"} else . end)'
  wait_alert MernEtlJobFailed present
  am_alerts | column -t -s $'\t'
  step "C) repair: delete the failed demo job"
  kubectl -n "$NS" delete job "$job" >/dev/null
  wait_alert MernEtlJobFailed absent && printf '%sMernEtlJobFailed resolved%s\n' "$green" "$off"
fi

step "active alerts for namespace $NS now"
am_alerts | column -t -s $'\t' || true
