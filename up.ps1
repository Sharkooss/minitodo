# Bootstrap complet du TD Mini Todo (Windows / PowerShell).
# Cree le cluster k3d, importe les images, cree le Secret et deploie l'application en v1.
# Usage :  powershell -ExecutionPolicy Bypass -File .\up.ps1
$ErrorActionPreference = "Stop"
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$M = Join-Path $here "manifests"

Write-Host "==> 1. Cluster k3d td-k8s (port 8080:80)" -ForegroundColor Cyan
$exists = (k3d cluster list) -match "td-k8s"
if (-not $exists) {
  k3d cluster create td-k8s --servers 1 --agents 2 --port "8080:80@loadbalancer" --k3s-arg "--disable=traefik@server:0"
} else {
  Write-Host "   cluster deja present, reutilise."
}

# Correctif Windows : k3d pointe parfois le kubeconfig sur host.docker.internal (injoignable).
# On force 127.0.0.1 avec le port API reellement mappe par le serverlb.
$apiPort = (docker port k3d-td-k8s-serverlb 6443).Split(":")[-1].Trim()
kubectl config set-cluster k3d-td-k8s --server="https://127.0.0.1:$apiPort" | Out-Null

Write-Host "==> 2. Recuperation et import des images dans le cluster" -ForegroundColor Cyan
docker pull stephanparichon/epsi-k8s-bff:1.0
docker pull stephanparichon/epsi-k8s-front:1.0
docker pull stephanparichon/epsi-k8s-front:2.0
k3d image import stephanparichon/epsi-k8s-bff:1.0 stephanparichon/epsi-k8s-front:1.0 stephanparichon/epsi-k8s-front:2.0 --cluster td-k8s

Write-Host "==> 3. Secret backend-secret (imperatif)" -ForegroundColor Cyan
kubectl create secret generic backend-secret --from-literal=admin-token=s3cr3t-token-td --dry-run=client -o yaml | kubectl apply -f -

Write-Host "==> 4. Deploiement (frontend demarre en v1.0 pour la demo du rolling update)" -ForegroundColor Cyan
kubectl apply -f "$M\configmap.yaml"
kubectl apply -f "$M\service-back.yaml"
kubectl apply -f "$M\service-front.yaml"
kubectl apply -f "$M\deployment-back.yaml"
# Frontend lance en 1.0 : on remplace la version a la volee (le fichier committe reste en 2.0)
(Get-Content "$M\deployment-front.yaml") -replace ':2.0', ':1.0' | kubectl apply -f -

Write-Host "==> 5. Attente que tout soit pret" -ForegroundColor Cyan
kubectl rollout status deployment/backend --timeout=120s
kubectl rollout status deployment/frontend --timeout=120s
kubectl get pods -o wide
kubectl get svc

Write-Host ""
Write-Host "OK - ouvre http://localhost:8080 (application Mini Todo en v1.0, theme bleu)." -ForegroundColor Green
Write-Host "Suite : voir README.md (etapes 7 rolling update, 8 rollback, 9 test du Secret)."
