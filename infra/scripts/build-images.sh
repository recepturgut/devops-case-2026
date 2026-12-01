#!/usr/bin/env bash
# Builds the three application images and (on a k3s node) imports them into k3s' containerd,
# so the cluster can use them without a registry.
#
# Usage: infra/scripts/build-images.sh [tag]        (default tag: local)
#   IMPORT_TO_K3S=0 infra/scripts/build-images.sh   # build only
set -euo pipefail
TAG="${1:-local}"
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
IMAGES=("mern-backend:$TAG" "mern-frontend:$TAG" "github-etl:$TAG")

docker build --build-arg APP_VERSION="$TAG" -t "mern-backend:$TAG"  "$ROOT/mern-project/server"
docker build                                -t "mern-frontend:$TAG" "$ROOT/mern-project/client"
docker build                                -t "github-etl:$TAG"    "$ROOT/python-project"
docker image ls --format '{{.Repository}}:{{.Tag}}\t{{.Size}}' | grep -E "^(mern-backend|mern-frontend|github-etl):$TAG"

if [[ "${IMPORT_TO_K3S:-1}" == "1" ]] && command -v k3s >/dev/null; then
  echo "==> importing into k3s containerd (needs root)"
  SUDO=""; [[ $EUID -ne 0 ]] && SUDO="sudo"
  docker save "${IMAGES[@]}" | $SUDO k3s ctr -n k8s.io images import -
fi
