#!/usr/bin/env bash
# Creates the Kubernetes Secrets the Helm chart references, with random passwords.
# Existing secrets are never overwritten (MongoDB users are created with these passwords
# on the first start, so changing them later needs a password rotation, see README).
#
# Usage: infra/scripts/create-secrets.sh [namespace] [release]
#   GITHUB_TOKEN=<token> infra/scripts/create-secrets.sh   # optionally store a GitHub token
#
# Passwords are generated in this shell and passed to kubectl through a file descriptor,
# so they do not show up in the process list, the shell history or the repository.
set -euo pipefail
NS="${1:-mern}"
RELEASE="${2:-mern}"

gen() { openssl rand -hex 24; }   # hex: safe inside a MongoDB connection string

create_user_secret() {   # <suffix> <mongo username>
  local name="${RELEASE}-$1" user="$2"
  if kubectl -n "$NS" get secret "$name" >/dev/null 2>&1; then
    echo "secret/$name already exists, keeping it"
    return
  fi
  kubectl -n "$NS" create secret generic "$name" \
    --from-literal=username="$user" \
    --from-file=password=<(printf '%s' "$(gen)") >/dev/null
  kubectl -n "$NS" label secret "$name" app.kubernetes.io/part-of=mern-stack \
    app.kubernetes.io/instance="$RELEASE" >/dev/null
  echo "secret/$name created"
}

kubectl get namespace "$NS" >/dev/null 2>&1 || { echo "namespace $NS does not exist"; exit 1; }

create_user_secret mongo-root    root
create_user_secret mongo-app     app
create_user_secret mongo-etl     etl
create_user_secret mongo-backup  backup
create_user_secret mongo-restore restore

if [[ -n "${GITHUB_TOKEN:-}" ]]; then
  kubectl -n "$NS" create secret generic "${RELEASE}-github" \
    --from-file=token=<(printf '%s' "$GITHUB_TOKEN") --dry-run=client -o yaml | kubectl apply -f - >/dev/null
  echo "secret/${RELEASE}-github created/updated"
fi
