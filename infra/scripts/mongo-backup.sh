#!/usr/bin/env bash
# On-demand MongoDB backup / restore, using the Job templates the Helm chart installs
# (CronJobs <release>-backup and the suspended <release>-restore).
#
#   infra/scripts/mongo-backup.sh backup                      # take a backup now
#   infra/scripts/mongo-backup.sh list                        # list archives on the backup PVC
#   infra/scripts/mongo-backup.sh restore [latest|<file>]     # restore (default: latest)
#   infra/scripts/mongo-backup.sh restore <file> --stop-app   # scale the backend to 0 meanwhile
#   infra/scripts/mongo-backup.sh restore latest --only mern_app   # restore one database only
#
# Env: NAMESPACE (default mern), RELEASE (default mern), TIMEOUT (seconds, default 600)
set -euo pipefail
NS="${NAMESPACE:-mern}"
RELEASE="${RELEASE:-mern}"
TIMEOUT="${TIMEOUT:-600}"
k() { kubectl -n "$NS" "$@"; }

usage() { sed -n '2,11p' "$0"; exit 2; }

# Create a Job from a CronJob, optionally adding env vars (NAME=VALUE ...).
start_job() { # <job-name> <cronjob> [NAME=VALUE...]
  local job="$1" cron="$2"; shift 2
  local env='[]'
  for kv in "$@"; do env=$(jq -c --arg n "${kv%%=*}" --arg v "${kv#*=}" '. + [{name:$n, value:$v}]' <<<"$env"); done
  k create job "$job" --from="cronjob/$cron" --dry-run=client -o json \
    | jq --argjson env "$env" '.spec.ttlSecondsAfterFinished = 86400
        | .spec.template.spec.containers[0].env |= ([.[] | select(.name as $n | $env | map(.name) | index($n) | not)] + $env)' \
    | k apply -f - >/dev/null
}

# Wait until the Job completes or fails; print its logs; return its result.
wait_job() { # <job-name>
  local job="$1" deadline=$((SECONDS + TIMEOUT)) state=""
  while (( SECONDS < deadline )); do
    state=$(k get job "$job" -o jsonpath='{range .status.conditions[?(@.status=="True")]}{.type} {end}')
    [[ "$state" == *Complete* || "$state" == *Failed* ]] && break
    sleep 2
  done
  k logs "job/$job" --all-containers 2>/dev/null || true
  if [[ "$state" == *Complete* ]]; then return 0; fi
  echo "job/$job did not complete (state: ${state:-timeout})" >&2
  k describe job "$job" | tail -n 8 >&2
  return 1
}

cmd="${1:-}"; shift || true
ts=$(date -u +%Y%m%d%H%M%S)
case "$cmd" in
  backup)
    job="$RELEASE-backup-manual-$ts"
    start_job "$job" "$RELEASE-backup"
    wait_job "$job"
    ;;
  list)
    job="$RELEASE-backup-list-$ts"
    start_job "$job" "$RELEASE-restore" RESTORE_MODE=list
    wait_job "$job"
    ;;
  restore)
    file="latest"; stop_app=0; extra_env=()
    while (( $# )); do
      case "$1" in
        --stop-app) stop_app=1 ;;
        --only) shift; [[ "${1:-}" =~ ^[A-Za-z0-9_-]+$ ]] || usage; extra_env+=("BACKUP_DATABASES=$1") ;;
        -*) usage ;;
        *) file="$1" ;;
      esac
      shift
    done
    replicas=""
    if (( stop_app )); then
      replicas=$(k get deploy "$RELEASE-backend" -o jsonpath='{.spec.replicas}')
      echo "==> stopping writes: backend $replicas -> 0 replicas"
      k scale deploy "$RELEASE-backend" --replicas=0 >/dev/null
      k wait --for=delete pod -l app.kubernetes.io/name=backend,app.kubernetes.io/instance="$RELEASE" --timeout=120s >/dev/null 2>&1 || true
    fi
    started=$SECONDS
    job="$RELEASE-restore-$ts"
    echo "==> restoring '$file' (job/$job)"
    rc=0; start_job "$job" "$RELEASE-restore" RESTORE_FILE="$file" "${extra_env[@]}" && wait_job "$job" || rc=$?
    if [[ -n "$replicas" ]]; then
      echo "==> starting backend again: $replicas replicas"
      k scale deploy "$RELEASE-backend" --replicas="$replicas" >/dev/null
      k rollout status deploy "$RELEASE-backend" --timeout=180s >/dev/null
    fi
    echo "==> restore wall-clock time (incl. job start$( ((stop_app)) && echo ', app restart' )): $((SECONDS - started))s, result: $([[ $rc == 0 ]] && echo OK || echo FAILED)"
    exit $rc
    ;;
  *) usage ;;
esac
