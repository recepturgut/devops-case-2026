#!/usr/bin/env bash
# Rotates the password of one MongoDB component user (app, etl, backup, restore).
#
#   1. generates a new random password
#   2. changes it in MongoDB (as root)      -- if this fails, nothing else is touched
#   3. writes it into the component's Kubernetes Secret
#   4. app: rolling restart of the backend (env vars from a Secret are only read at start;
#      2 replicas + PDB, so the API stays up). etl/backup/restore: nothing to restart, the
#      next Job reads the new Secret.
#
# Usage: infra/scripts/rotate-mongo-password.sh <app|etl|backup|restore>
# Env: NAMESPACE (default mern), RELEASE (default mern)
#
# The new password never appears on a command line: it is passed to kubectl through stdin /
# a file descriptor. The mongo pod's own copy of these variables is only used by the init
# script on an empty data directory, so the mongo pod does not need a restart.
# The root user is not handled here (see README, "Secret rotasyonu").
set -euo pipefail
NS="${NAMESPACE:-mern}"
RELEASE="${RELEASE:-mern}"
USER_NAME="${1:-}"
case "$USER_NAME" in
  app|etl|backup|restore) ;;
  *) echo "usage: $0 <app|etl|backup|restore>"; exit 1 ;;
esac
SECRET="$RELEASE-mongo-$USER_NAME"
POD="$RELEASE-mongo-0"

kubectl -n "$NS" get secret "$SECRET" >/dev/null
NEW="$(openssl rand -hex 24)"

echo "==> changing the password of '$USER_NAME' in MongoDB"
# The JS (with the password) goes through stdin; root credentials come from the pod's env.
printf 'db.getSiblingDB("admin").changeUserPassword(%s, %s); print("password changed")\n' \
    "\"$USER_NAME\"" "\"$NEW\"" |
  kubectl -n "$NS" exec -i "$POD" -c mongo -- sh -c \
    'mongosh --quiet --norc -u "$MONGO_INITDB_ROOT_USERNAME" -p "$MONGO_INITDB_ROOT_PASSWORD" --authenticationDatabase admin --file /dev/stdin'

echo "==> updating secret/$SECRET"
kubectl -n "$NS" create secret generic "$SECRET" \
  --from-literal=username="$USER_NAME" \
  --from-file=password=<(printf '%s' "$NEW") \
  --dry-run=client -o yaml |
  kubectl label --local -f - -o yaml app.kubernetes.io/part-of=mern-stack app.kubernetes.io/instance="$RELEASE" |
  kubectl -n "$NS" replace -f - >/dev/null
unset NEW

if [[ "$USER_NAME" == app ]]; then
  echo "==> rolling restart of the backend"
  kubectl -n "$NS" rollout restart "deployment/$RELEASE-backend"
  kubectl -n "$NS" rollout status "deployment/$RELEASE-backend" --timeout=180s
fi
echo "done: '$USER_NAME' uses the new password"
