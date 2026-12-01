#!/usr/bin/env bash
# Prints the terminal output behind each screenshot listed in docs/screenshots/README.md,
# so the evidence can be reproduced with one command per step.
#
# Usage: infra/scripts/evidence.sh <step>
#   docker        06  build the 3 images, start the compose stack, show images + containers
#   k8s           07  namespace (PSA labels), workloads, pods, PVCs, HPA/PDB
#   network       08  Services, Ingress, ready endpoints, a request through the ingress
#   etl-cronjob   09  ETL CronJob, its Jobs, summary of the last run
#   etl-first     10  first load into an EMPTY collection (drops github_etl.repositories after
#                     asking; the data is fetched again from GitHub). --yes skips the question.
#   etl-update    11  run again: same document count, 0 duplicates, one repo before/after
#   security      21  Trivy image scan of the 3 local images, PSA, NetworkPolicies
#   rollback      22  Helm release history (incl. the automatic --atomic rollback)
#
# Env: NAMESPACE (default mern), RELEASE (default mern), TAG (default local)
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
NS="${NAMESPACE:-mern}"
RELEASE="${RELEASE:-mern}"
TAG="${TAG:-local}"
ETL_DB="${ETL_DB:-github_etl}"
HOST="${INGRESS_HOST:-mern.local}"

bold=$'\e[1m'; off=$'\e[0m'
[[ -t 1 ]] || { bold=""; off=""; }
title() { printf '\n%s=== %s ===%s\n' "$bold" "$*" "$off"; }
run() { printf '%s$ %s%s\n' "$bold" "$*" "$off"; "$@"; }

# mongosh as the ETL's own least-privilege user; the password goes through stdin.
mongo_etl() { # <js>
  kubectl -n "$NS" get secret "$RELEASE-mongo-etl" -o jsonpath='{.data.password}' | base64 -d |
    kubectl -n "$NS" exec -i "$RELEASE-mongo-0" -c mongo -- sh -c \
      'read -r P || true; mongosh --quiet --norc -u etl -p "$P" --authenticationDatabase admin "$0" --eval "$1"' \
      "$ETL_DB" "$1"
}

COUNTS_JS='
const c = db.repositories;
const dup = c.aggregate([{ $group: { _id: "$repo_id", n: { $sum: 1 } } }, { $match: { n: { $gt: 1 } } }]).toArray().length;
print("documents: " + c.countDocuments() + "   distinct repo_id: " + c.distinct("repo_id").length + "   repo_ids with >1 document: " + dup);
print("indexes: " + c.getIndexes().map(i => i.name + (i.unique ? " (unique)" : "")).join(", "));'

SAMPLE_JS='
const d = db.repositories.find({}, { _id: 0, repo_id: 1, full_name: 1, sync_count: 1, first_seen_at: 1, last_synced_at: 1, last_run_id: 1 })
  .sort({ full_name: 1 }).limit(1).toArray()[0];
printjson(d);'

run_etl_job() {
  local job
  job="etl-evidence-$(date +%s)"
  run kubectl -n "$NS" create job "$job" --from="cronjob/$RELEASE-etl"
  kubectl -n "$NS" wait --for=condition=complete "job/$job" --timeout=300s >/dev/null || {
    kubectl -n "$NS" logs "job/$job" --tail=20; exit 1; }
  printf '%s$ kubectl -n %s logs job/%s | grep "etl run finished" | jq%s\n' "$bold" "$NS" "$job" "$off"
  kubectl -n "$NS" logs "job/$job" | grep '"etl run finished"' | jq '{ts, status, run_id, fetched, inserted, updated, unchanged, documents_in_collection, distinct_repo_ids, duplicates, duration_seconds}'
  kubectl -n "$NS" delete job "$job" --wait=false >/dev/null
}

case "${1:-}" in
  docker)
    [[ -f "$ROOT/.env" ]] || { echo "missing .env: cp .env.example .env and fill in the passwords"; exit 1; }
    title "06 · image build"
    IMPORT_TO_K3S=0 "$ROOT/infra/scripts/build-images.sh" "$TAG"
    title "06 · running containers (docker compose)"
    cd "$ROOT"
    run docker compose up -d --wait
    run docker compose ps --format 'table {{.Service}}\t{{.Image}}\t{{.Status}}\t{{.Ports}}'
    run curl -s http://127.0.0.1:8080/api/healthcheck; echo
    echo "(stop with: docker compose down)"
    ;;
  k8s)
    title "07 · namespace and workloads"
    run kubectl get namespace "$NS" -L pod-security.kubernetes.io/enforce
    run kubectl -n "$NS" get deploy,statefulset,cronjob -o wide
    run kubectl -n "$NS" get pods -o wide --field-selector=status.phase=Running
    run kubectl -n "$NS" get pvc,hpa,pdb
    ;;
  network)
    title "08 · services and ingress"
    run kubectl -n "$NS" get svc,ingress -o wide
    printf '%s$ kubectl -n %s get endpointslices (ready endpoints per service)%s\n' "$bold" "$NS" "$off"
    kubectl -n "$NS" get endpointslices -o json |
      jq -r '.items[] | "\(.metadata.labels["kubernetes.io/service-name"])\tready=\([.endpoints[]? | select(.conditions.ready)] | length)\tports=\([.ports[]?.port] | join(","))"'
    run curl -s -H "Host: $HOST" http://127.0.0.1/api/healthcheck; echo
    ;;
  etl-cronjob)
    title "09 · ETL CronJob and Jobs"
    run kubectl -n "$NS" get cronjob "$RELEASE-etl"
    run kubectl -n "$NS" get jobs -l app.kubernetes.io/name=etl --sort-by=.metadata.creationTimestamp
    # Pod of the newest successful run (a Job that was retried has a failed pod too, and
    # "kubectl logs job/<name>" may pick that one).
    last=$(kubectl -n "$NS" get pods -l app.kubernetes.io/name=etl --field-selector=status.phase=Succeeded \
      --sort-by=.metadata.creationTimestamp -o name | tail -1)
    printf '%s$ kubectl -n %s logs %s | grep "etl run finished" | jq%s\n' "$bold" "$NS" "$last" "$off"
    kubectl -n "$NS" logs "$last" | grep '"etl run finished"' | jq -c '{ts, status, fetched, inserted, updated, unchanged, duplicates}'
    ;;
  etl-first)
    title "10 · ETL first load"
    if [[ "${2:-}" != "--yes" ]]; then
      read -r -p "Drop $ETL_DB.repositories so the next run is a first load? The data is fetched again from GitHub. [y/N] " a
      [[ "$a" == [yY] ]] || exit 1
    fi
    printf '%s$ mongosh %s (as etl) --eval "db.repositories.drop()"%s\n' "$bold" "$ETL_DB" "$off"
    mongo_etl 'print("dropped: " + db.repositories.drop() + "   documents now: " + db.repositories.countDocuments())'
    run_etl_job
    printf '%s$ mongosh %s (as etl): counts, duplicates, indexes%s\n' "$bold" "$ETL_DB" "$off"
    mongo_etl "$COUNTS_JS"
    ;;
  etl-update)
    title "11 · same repositories again: update, no duplicates"
    printf '%s$ mongosh %s (as etl): before%s\n' "$bold" "$ETL_DB" "$off"
    mongo_etl "$COUNTS_JS"; mongo_etl "$SAMPLE_JS"
    run_etl_job
    printf '%s$ mongosh %s (as etl): after (same repo_id, sync_count +1, first_seen_at unchanged)%s\n' "$bold" "$ETL_DB" "$off"
    mongo_etl "$COUNTS_JS"; mongo_etl "$SAMPLE_JS"
    ;;
  security)
    title "21 · Trivy image scan (all severities)"
    for img in mern-backend mern-frontend github-etl; do
      n=$(docker run --rm -v /var/run/docker.sock:/var/run/docker.sock -v trivy-cache:/root/.cache \
            aquasec/trivy:0.76.2 image --quiet --format json "$img:$TAG" |
          jq '[.Results[]?.Vulnerabilities // [] | length] | add // 0')
      printf '%-22s vulnerabilities: %s\n' "$img:$TAG" "$n"
    done
    title "Pod Security Admission and NetworkPolicies"
    run kubectl get namespace "$NS" -L pod-security.kubernetes.io/enforce,pod-security.kubernetes.io/warn
    run kubectl -n "$NS" get networkpolicy
    ;;
  rollback)
    title "22 · Helm release history"
    run helm -n "$NS" history "$RELEASE" --max 6
    run kubectl -n "$NS" get deploy -o custom-columns=NAME:.metadata.name,IMAGE:.spec.template.spec.containers[0].image,READY:.status.readyReplicas
    ;;
  *)
    sed -n '2,18p' "$0"; exit 1 ;;
esac
