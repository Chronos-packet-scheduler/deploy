# deploy

Configuration to run the whole Chronos system from the images published to `ghcr.io/chronos-packet-scheduler`. Works on [Rancher Desktop](https://rancherdesktop.io) (container engine: `dockerd (moby)`, Kubernetes enabled).

# Universal (other than Rancher Desktop)

Create k3d cluster:

```
k3d cluster create CHRONOS --servers 4 --agents 6
```

# Increase the descriptor files limit (on linux like fedora)

```
sudo tee /etc/sysctl.d/99-inotify.conf << 'EOF'
fs.inotify.max_user_instances=8192
fs.inotify.max_user_watches=524288
EOF
sudo sysctl --system
```

## Registry access

If the packages are private, log in once. Requires personal access token (classic) with the `read:packages` scope

```sh
export GITHUB_TOKEN=ghp_...    # your token
echo "$GITHUB_TOKEN" | docker login ghcr.io -u <github-user> --password-stdin
```

## Docker Compose

```sh
docker compose pull
docker compose up -d                           # frontend on http://localhost:3000
docker compose --profile data-plane up -d      # also run the data plane (privileged, host network)
docker compose down
```

## Kubernetes

```sh
kubectl -n chronos create secret docker-registry ghcr \
  --docker-server=ghcr.io --docker-username=<github-user> --docker-password="$GITHUB_TOKEN"
kubectl apply -k k8s/
kubectl -n chronos get pods
kubectl -n chronos port-forward svc/intent-engine-frontend 3000:3000
```

### One-command setup (Argo CD)

`scripts/deploy.sh` installs Argo CD and registers every app: Chronos (`k8s/`), monitoring (Prometheus, Grafana, blackbox exporter) and KubeView. It also creates the ghcr pull secret and the Grafana login. Safe to re-run.

```sh
GITHUB_USER=<github-user> GITHUB_TOKEN="$GITHUB_TOKEN" scripts/deploy.sh                    # current kubectl context
GITHUB_USER=<github-user> GITHUB_TOKEN="$GITHUB_TOKEN" scripts/deploy.sh --create-cluster   # create the k3d cluster first
```

At the end it prints the port-forward commands and logins for every UI. KubeView is at http://localhost:8000 after `kubectl -n kubeview port-forward svc/kubeview 8000:8000`.

### Argo CD

Instead of `kubectl apply -k`, let Argo CD sync `k8s/` from `main`:

```sh
kubectl create namespace argocd
kubectl apply -n argocd -f https://raw.githubusercontent.com/argoproj/argo-cd/stable/manifests/install.yaml
kubectl create namespace chronos
kubectl -n chronos create secret docker-registry ghcr \
  --docker-server=ghcr.io --docker-username=<github-user> --docker-password="$GITHUB_TOKEN"
kubectl apply -n argocd -f argocd/application.yaml
```

To pick up newly published `latest` images:

```
kubectl -n chronos rollout restart deploy,ds
```

### Monitoring (Prometheus + Grafana)

Argo CD installs `kube-prometheus-stack` and the blackbox exporter, which health-checks the Chronos services, into the `monitoring` namespace. Create the Grafana login first:

```sh
kubectl create namespace monitoring
kubectl -n monitoring create secret generic grafana-admin \
  --from-literal=admin-user=admin --from-literal=admin-password='<choose-a-password>'
kubectl apply -n argocd -f argocd/monitoring.yaml
kubectl -n monitoring port-forward svc/kube-prometheus-stack-grafana 3001:80       # Grafana on http://localhost:3001
kubectl -n monitoring port-forward svc/kube-prometheus-stack-prometheus 9090:9090  # Prometheus on http://localhost:9090
```
