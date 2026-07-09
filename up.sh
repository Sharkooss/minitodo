#!/bin/bash
# Bootstrap complet du TD Mini Todo (Linux / macOS / Git Bash).
# Usage :  bash up.sh
set -e
HERE="$(cd "$(dirname "$0")" && pwd)"
M="$HERE/manifests"

echo "==> 1. Cluster k3d td-k8s (port 8080:80)"
if ! k3d cluster list | grep -q td-k8s; then
  k3d cluster create td-k8s --servers 1 --agents 2 \
    --port "8080:80@loadbalancer" --k3s-arg "--disable=traefik@server:0"
else
  echo "   cluster déjà présent, réutilisé."
fi

# Correctif : forcer 127.0.0.1 avec le port API réellement mappé (évite host.docker.internal)
API_PORT=$(docker port k3d-td-k8s-serverlb 6443 | awk -F: '{print $NF}')
kubectl config set-cluster k3d-td-k8s --server="https://127.0.0.1:${API_PORT}" >/dev/null

echo "==> 2. Récupération et import des images"
docker pull stephanparichon/epsi-k8s-bff:1.0
docker pull stephanparichon/epsi-k8s-front:1.0
docker pull stephanparichon/epsi-k8s-front:2.0
k3d image import stephanparichon/epsi-k8s-bff:1.0 \
  stephanparichon/epsi-k8s-front:1.0 stephanparichon/epsi-k8s-front:2.0 --cluster td-k8s

echo "==> 3. Secret backend-secret (impératif)"
kubectl create secret generic backend-secret \
  --from-literal=admin-token=s3cr3t-token-td --dry-run=client -o yaml | kubectl apply -f -

echo "==> 4. Déploiement (frontend démarré en v1.0 pour la démo)"
kubectl apply -f "$M/configmap.yaml"
kubectl apply -f "$M/service-back.yaml"
kubectl apply -f "$M/service-front.yaml"
kubectl apply -f "$M/deployment-back.yaml"
sed 's/:2.0/:1.0/' "$M/deployment-front.yaml" | kubectl apply -f -

echo "==> 5. Attente que tout soit prêt"
kubectl rollout status deployment/backend --timeout=120s
kubectl rollout status deployment/frontend --timeout=120s
kubectl get pods -o wide
kubectl get svc

echo
echo "OK — ouvre http://localhost:8080 (Mini Todo v1.0). Suite : voir README.md."
