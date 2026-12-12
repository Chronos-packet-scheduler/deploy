#!/usr/bin/env bash
# Bootstrap the whole stack through Argo CD:
#   Argo CD -> Chronos (k8s/), monitoring (Prometheus + Grafana + blackbox), KubeView.
# Safe to re-run: every step is create-or-update.
#
# Usage:
#   GITHUB_USER=<user> GITHUB_TOKEN=<token> scripts/deploy.sh [--create-cluster]
#
# Env:
#   GITHUB_USER, GITHUB_TOKEN  ghcr.io pull secret (token needs read:packages). Skipped if unset.
#   GRAFANA_PASSWORD           Grafana admin password. Generated on first run if unset.
#   CLUSTER_NAME               k3d cluster name for --create-cluster (default: CHRONOS).
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CLUSTER_NAME="${CLUSTER_NAME:-CHRONOS}"
ARGOCD_MANIFEST="https://raw.githubusercontent.com/argoproj/argo-cd/stable/manifests/install.yaml"

log() { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
die() { printf '\033[1;31merror:\033[0m %s\n' "$*" >&2; exit 1; }

# Create-or-update a resource generated with `kubectl create ... --dry-run`.
apply_generated() { kubectl apply -f - >/dev/null; }

create_cluster=false
for arg in "$@"; do
  case "$arg" in
    --create-cluster) create_cluster=true ;;
    -h|--help) sed -n '2,12p' "$0"; exit 0 ;;
    *) die "unknown argument: $arg" ;;
  esac
done

command -v kubectl >/dev/null || die "kubectl is not installed"

if $create_cluster; then
  command -v k3d >/dev/null || die "k3d is not installed"
  if k3d cluster list "$CLUSTER_NAME" >/dev/null 2>&1; then
    log "k3d cluster $CLUSTER_NAME already exists"
  else
    log "Creating k3d cluster $CLUSTER_NAME"
    k3d cluster create "$CLUSTER_NAME" --servers 4 --agents 6
  fi
fi

kubectl cluster-info >/dev/null 2>&1 || die "cannot reach a Kubernetes cluster (check your kubeconfig context)"
log "Using context: $(kubectl config current-context)"

log "Creating namespaces"
for ns in argocd chronos monitoring; do
  kubectl create namespace "$ns" --dry-run=client -o yaml | apply_generated
done

log "Installing Argo CD"
# Server-side apply: the Argo CD CRDs are too large for client-side apply.
kubectl apply -n argocd --server-side --force-conflicts -f "$ARGOCD_MANIFEST" >/dev/null
kubectl -n argocd rollout status deploy/argocd-server --timeout=300s
kubectl -n argocd rollout status deploy/argocd-repo-server --timeout=300s
kubectl -n argocd rollout status statefulset/argocd-application-controller --timeout=300s

if [[ -n "${GITHUB_USER:-}" && -n "${GITHUB_TOKEN:-}" ]]; then
  log "Creating ghcr.io pull secret in chronos"
  kubectl -n chronos create secret docker-registry ghcr \
    --docker-server=ghcr.io --docker-username="$GITHUB_USER" --docker-password="$GITHUB_TOKEN" \
    --dry-run=client -o yaml | apply_generated
else
  log "GITHUB_USER/GITHUB_TOKEN not set: skipping ghcr pull secret (fine if the images are public)"
fi

if kubectl -n monitoring get secret grafana-admin >/dev/null 2>&1 && [[ -z "${GRAFANA_PASSWORD:-}" ]]; then
  log "Grafana admin secret already exists, keeping it"
else
  GRAFANA_PASSWORD="${GRAFANA_PASSWORD:-$(head -c 18 /dev/urandom | base64 | tr -d '/+=')}"
  log "Creating Grafana admin secret"
  kubectl -n monitoring create secret generic grafana-admin \
    --from-literal=admin-user=admin --from-literal=admin-password="$GRAFANA_PASSWORD" \
    --dry-run=client -o yaml | apply_generated
fi

log "Registering Argo CD applications"
for app in application.yaml monitoring.yaml kubeview.yaml; do
  kubectl apply -n argocd -f "$ROOT/argocd/$app"
done

cat <<INFO

Done. Argo CD is now syncing; check progress with:
  kubectl -n argocd get applications

Argo CD UI   kubectl -n argocd port-forward svc/argocd-server 8080:443                       https://localhost:8080
             user: admin, password:
             kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d
Grafana      kubectl -n monitoring port-forward svc/kube-prometheus-stack-grafana 3001:80      http://localhost:3001
             user: admin, password:
             kubectl -n monitoring get secret grafana-admin -o jsonpath='{.data.admin-password}' | base64 -d
Prometheus   kubectl -n monitoring port-forward svc/kube-prometheus-stack-prometheus 9090:9090 http://localhost:9090
KubeView     kubectl -n kubeview port-forward svc/kubeview 8000:8000                            http://localhost:8000
INFO
