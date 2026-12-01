#!/usr/bin/env bash
# Installs Prometheus + Alertmanager + Grafana + kube-state-metrics (kube-prometheus-stack)
# into the "monitoring" namespace. Idempotent.
#
# Usage: infra/monitoring/install.sh
# Then:  kubectl -n monitoring port-forward svc/kps-grafana 3000:80        (Grafana)
#        kubectl -n monitoring port-forward svc/kps-kube-prometheus-stack-prometheus 9090
#        kubectl -n monitoring port-forward svc/kps-kube-prometheus-stack-alertmanager 9093
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
NS="${MONITORING_NAMESPACE:-monitoring}"
RELEASE=kps
CHART_VERSION=93.11.0

kubectl create namespace "$NS" --dry-run=client -o yaml | kubectl apply -f - >/dev/null
# Operator, Prometheus and Grafana pass "baseline"; warn about anything below "restricted".
kubectl label namespace "$NS" --overwrite \
  pod-security.kubernetes.io/enforce=baseline \
  pod-security.kubernetes.io/warn=restricted >/dev/null

if ! kubectl -n "$NS" get secret grafana-admin >/dev/null 2>&1; then
  kubectl -n "$NS" create secret generic grafana-admin \
    --from-literal=admin-user=admin \
    --from-file=admin-password=<(printf '%s' "$(openssl rand -hex 16)") >/dev/null
  echo "secret/grafana-admin created (read it with: kubectl -n $NS get secret grafana-admin -o jsonpath='{.data.admin-password}' | base64 -d)"
fi

helm repo add prometheus-community https://prometheus-community.github.io/helm-charts >/dev/null 2>&1 || true
helm repo update prometheus-community >/dev/null
helm upgrade --install "$RELEASE" prometheus-community/kube-prometheus-stack \
  --version "$CHART_VERSION" \
  --namespace "$NS" \
  --values "$HERE/kube-prometheus-stack.values.yaml" \
  --wait --timeout 10m

kubectl -n "$NS" get pods
