#!/usr/bin/env bash
# Installs or upgrades the application with Helm.
#   - namespace with Pod Security Admission "restricted" enforced
#   - secrets (only created if missing)
#   - helm upgrade --install --atomic: a failed upgrade is rolled back automatically
#   - helm test: end-to-end smoke test (frontend -> backend -> MongoDB)
#
# Usage: infra/scripts/deploy.sh [values-file] [extra helm args...]
#   NAMESPACE=mern RELEASE=mern infra/scripts/deploy.sh infra/helm/mern-stack/values-local.yaml
#   infra/scripts/deploy.sh values.yaml --set global.imageRegistry=ghcr.io/<owner> --set global.imageTag=<sha>
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
NS="${NAMESPACE:-mern}"
RELEASE="${RELEASE:-mern}"
CHART="$ROOT/infra/helm/mern-stack"
VALUES="${1:-$CHART/values-local.yaml}"
shift || true

echo "==> namespace $NS (pod security: restricted)"
kubectl create namespace "$NS" --dry-run=client -o yaml | kubectl apply -f - >/dev/null
kubectl label namespace "$NS" --overwrite \
  pod-security.kubernetes.io/enforce=restricted \
  pod-security.kubernetes.io/audit=restricted \
  pod-security.kubernetes.io/warn=restricted >/dev/null

echo "==> secrets"
"$ROOT/infra/scripts/create-secrets.sh" "$NS" "$RELEASE"

echo "==> helm upgrade --install $RELEASE"
helm upgrade --install "$RELEASE" "$CHART" \
  --namespace "$NS" \
  --values "$VALUES" \
  --atomic --wait --timeout 5m \
  "$@"

echo "==> helm test"
helm test "$RELEASE" --namespace "$NS" --logs --hide-notes --timeout 2m

kubectl -n "$NS" get pods,svc,ingress,cronjob,pvc
helm -n "$NS" history "$RELEASE" --max 5
