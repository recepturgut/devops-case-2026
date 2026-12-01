#!/usr/bin/env bash
# End-to-end backup/restore proof on ONE record, in order:
#   1 create a record   2 take a backup   3 drop the collection
#   4 show the data is gone   5 restore from the backup   6 show the data is back
#
# Interactive terminal: step 1 asks you to create the record in the UI (the script prints
# the name to use and waits until the record shows up in the API), and the script pauses
# after each step (time for a screenshot of the terminal and of the UI at http://<host>/).
# Non-interactive (or CREATE_VIA=api, PAUSE=0): creates the record through the API and
# runs straight through.
#
# Usage: infra/scripts/backup-restore-demo.sh   Env: NAMESPACE, RELEASE, PAUSE, CREATE_VIA=ui|api
set -euo pipefail
NS="${NAMESPACE:-mern}"
RELEASE="${RELEASE:-mern}"
HERE="$(cd "$(dirname "$0")" && pwd)"
DB="$(kubectl -n "$NS" get cronjob "$RELEASE-backup" -o jsonpath='{.spec.jobTemplate.spec.template.spec.containers[0].env[?(@.name=="BACKUP_DATABASES")].value}' | cut -d' ' -f1)"
HOST="$(kubectl -n "$NS" get ingress "$RELEASE" -o jsonpath='{.spec.rules[0].host}')"
IP="$(kubectl -n "$NS" get ingress "$RELEASE" -o jsonpath='{.status.loadBalancer.ingress[0].ip}')"
API="http://$HOST/api"
CURL=(curl -sS --resolve "$HOST:80:$IP")
PAUSE="${PAUSE:-$([[ -t 0 ]] && echo 1 || echo 0)}"
CREATE_VIA="${CREATE_VIA:-$([[ -t 0 ]] && echo ui || echo api)}"

bold=$'\e[1m'; green=$'\e[32m'; red=$'\e[31m'; off=$'\e[0m'
step() { printf '\n%s==================== STEP %s: %s  (%s)%s\n' "$bold" "$1" "$2" "$(date '+%F %T %Z')" "$off"; }
run()  { printf '%s$ %s%s\n' "$bold" "$*" "$off" >&2; "$@"; }   # echo to stderr: output stays capturable
ok()   { printf '%s✔ %s%s\n' "$green" "$*" "$off"; }
fail() { printf '%s✘ %s%s\n' "$red" "$*" "$off"; exit 1; }
pause() { (( PAUSE )) && read -r -p "--- screenshot, then press Enter for the next step ---" _ || true; }

# mongosh inside the database pod, using the credentials already in the pod's environment
# (no password leaves the cluster or shows up in the output).
mongo_as() { # <APP|ROOT> <js>
  # Root credentials come from the mongo pod's own env. APP reads the password from the
  # app's Secret at call time (the mongo pod's copy is only set when the pod starts and would
  # be stale after infra/scripts/rotate-mongo-password.sh app); it goes through stdin.
  printf '%s$ mongosh %s (as %s) --eval %q%s\n' "$bold" "$DB" "${1,,}" "$2" "$off"
  if [[ $1 == ROOT ]]; then
    kubectl -n "$NS" exec "$RELEASE-mongo-0" -c mongo -- sh -c \
      'mongosh --quiet --norc -u "$MONGO_INITDB_ROOT_USERNAME" -p "$MONGO_INITDB_ROOT_PASSWORD" --authenticationDatabase admin "$0" --eval "$1"' \
      "$DB" "$2"
  else
    kubectl -n "$NS" get secret "$RELEASE-mongo-app" -o jsonpath='{.data.password}' | base64 -d |
      kubectl -n "$NS" exec -i "$RELEASE-mongo-0" -c mongo -- sh -c \
        'read -r P || true; mongosh --quiet --norc -u app -p "$P" --authenticationDatabase admin "$0" --eval "$1"' \
        "$DB" "$2"
  fi
}

echo "namespace=$NS release=$RELEASE database=$DB api=$API (ingress $IP)"

# ------------------------------------------------------------------ 1
NAME="Backup Demo $(date +%H%M%S)"
if [[ "$CREATE_VIA" == ui ]]; then
  step 1 "create a record in the UI"
  printf 'Open %shttp://%s/create%s and save a record with\n  Name:     %s%s%s\n  Position: Backup Test\n  Level:    Senior\nWaiting for it to appear in the API (up to 10 minutes) ...\n' \
    "$bold" "$HOST" "$off" "$bold" "$NAME" "$off"
  ID=""
  for _ in $(seq 1 300); do
    ID=$("${CURL[@]}" "$API/record?limit=500" | jq -r --arg n "$NAME" '[.[] | select(.name == $n)][0]._id // empty')
    [[ -n "$ID" ]] && break
    sleep 2
  done
  [[ "$ID" =~ ^[0-9a-f]{24}$ ]] || fail "no record named '$NAME' appeared"
  run "${CURL[@]}" "$API/record/$ID" | jq .
else
  step 1 "create a record through the API"
  created=$(run "${CURL[@]}" -X POST "$API/record" -H 'content-type: application/json' \
    -d "{\"name\":\"$NAME\",\"position\":\"Backup Test\",\"level\":\"Senior\"}")
  echo "$created" | jq .
  ID=$(jq -r '._id' <<<"$created")
  [[ "$ID" =~ ^[0-9a-f]{24}$ ]] || fail "record was not created"
fi
mongo_as APP "printjson(db.records.findOne({_id: ObjectId('$ID')})); print('records in collection: ' + db.records.countDocuments())"
ok "record $ID ('$NAME') created"
pause

# ------------------------------------------------------------------ 2
step 2 "take a backup (Kubernetes Job from CronJob $RELEASE-backup)"
run "$HERE/mongo-backup.sh" backup
run "$HERE/mongo-backup.sh" list
ok "backup taken and verified"
pause

# ------------------------------------------------------------------ 3
step 3 "disaster: drop the 'records' collection"
mongo_as ROOT "print('dropped: ' + db.records.drop()); print('collections now: ' + JSON.stringify(db.getCollectionNames()))"
ok "collection dropped"
pause

# ------------------------------------------------------------------ 4
step 4 "show that the data is gone"
run "${CURL[@]}" -o /dev/null -w "GET /api/record/$ID -> HTTP %{http_code}\n" "$API/record/$ID"
printf 'GET /api/record -> %s records\n' "$("${CURL[@]}" "$API/record" | jq length)"
mongo_as APP "print('records in collection: ' + db.records.countDocuments()); print('record found: ' + (db.records.findOne({_id: ObjectId('$ID')}) !== null))"
[[ "$("${CURL[@]}" -o /dev/null -w '%{http_code}' "$API/record/$ID")" == 404 ]] || fail "record still exists"
ok "record $ID is gone (UI: http://$HOST/records shows an empty list)"
pause

# ------------------------------------------------------------------ 5
step 5 "restore from the latest backup"
t0=$SECONDS
run "$HERE/mongo-backup.sh" restore latest
ok "restore finished in $((SECONDS - t0))s (measured RTO for this data set)"
pause

# ------------------------------------------------------------------ 6
step 6 "show that the data is back"
run "${CURL[@]}" "$API/record/$ID" | jq .
mongo_as APP "printjson(db.records.findOne({_id: ObjectId('$ID')})); print('records in collection: ' + db.records.countDocuments()); print('indexes: ' + db.records.getIndexes().map(i => i.name).join(', '))"
[[ "$("${CURL[@]}" -o /dev/null -w '%{http_code}' "$API/record/$ID")" == 200 ]] || fail "record was not restored"
ok "record $ID ('$NAME') is back, same _id (UI: http://$HOST/records)"
