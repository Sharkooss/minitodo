# TD noté — Déploiement Kubernetes : application « Mini Todo »

**Louis Nectoux — EPSI Master 1 — Kubernetes**

Déploiement de l'application **Mini Todo** (backend Node.js + frontend nginx) sur un cluster
**k3d** local, accessible sur `http://localhost:8080`. Les images sont fournies : mon travail a
consisté à écrire les manifests Kubernetes et à démontrer le cycle de vie (rolling update,
rollback, sécurité par Secret).

## Architecture

```
Navigateur (localhost:8080)
        │
        ▼
Service frontend (LoadBalancer, port 80)  ──►  Deployment frontend (nginx, 2 réplicas)
                                                        │ proxy_pass /api/  (BACKEND_HOST/PORT via ConfigMap)
                                                        ▼
                                          Service backend (ClusterIP, port 3000)  ──►  Deployment backend (Node.js, 1 réplica)
                                                                                              │ ADMIN_TOKEN via Secret
                                                                                              ▼  todos en mémoire
```

## Préparation du cluster

```bash
k3d cluster create td-k8s --servers 1 --agents 2 \
  --port "8080:80@loadbalancer" --k3s-arg "--disable=traefik@server:0"

# Import des images dans le cluster (évite un pull lent au moment du déploiement)
k3d image import stephanparichon/epsi-k8s-bff:1.0 \
  stephanparichon/epsi-k8s-front:1.0 stephanparichon/epsi-k8s-front:2.0 --cluster td-k8s
```

Le mapping `8080:80@loadbalancer` est indispensable : c'est lui qui rend le Service frontend
(type LoadBalancer) joignable sur `http://localhost:8080`.

> Pour aller vite, j'ai regroupé la création du cluster, l'import des images, la création du
> Secret et le déploiement dans les scripts `up.ps1` (Windows) et `up.sh` (Linux/macOS).

## Étape 1 — Secret (créé en impératif)

Je crée le Secret **en ligne de commande**, pour ne pas committer sa valeur en clair :

```bash
kubectl create secret generic backend-secret --from-literal=admin-token=s3cr3t-token-td
```

- Nom `backend-secret`, clé `admin-token`, valeur `s3cr3t-token-td`.
- Le backend lit cette valeur via `ADMIN_TOKEN` (voir `deployment-back.yaml`). Sans elle, le
  conteneur refuse de démarrer et tombe en `CrashLoopBackOff`.

## Étape 2 — ConfigMap (`manifests/configmap.yaml`)

Le frontend doit joindre le backend **dans le cluster**. J'ai déduit les valeurs du Service
backend (`service-back.yaml`) et du DNS interne :

- Le Service s'appelle `backend` et vit dans le **même namespace** → CoreDNS résout le nom court
  `backend`. → `BACKEND_HOST = backend`.
- Il écoute sur le **port 3000**. → `BACKEND_PORT = 3000`.

Le FQDN complet `backend.default.svc.cluster.local` aurait aussi marché, mais le nom court suffit
puisque les deux Services partagent le namespace.

## Étape 3 — Deployment backend (`manifests/deployment-back.yaml`)

- 1 réplica, redémarré automatiquement s'il meurt (Deployment + `livenessProbe`).
- Image et port du contrat : `stephanparichon/epsi-k8s-bff:1.0`, port `3000`.
- Labels `app: backend` cohérents entre `selector`, `template` et le Service fourni.
- `ADMIN_TOKEN` injecté via `secretKeyRef` (jamais en clair dans le YAML).
- `readinessProbe` sur `GET /health` : le Service ne route le trafic **que** quand le pod répond
  réellement (READY 1/1).

## Étape 4 — Deployment frontend (`manifests/deployment-front.yaml`)

- Nom `frontend`, 2 réplicas (haute disponibilité).
- Image du contrat (version finale **2.0** après le rolling update de l'étape 7), port `80`.
- `BACKEND_HOST` / `BACKEND_PORT` injectés via `envFrom` → `configMapRef: frontend-config`.
- `readinessProbe` sur `/health`, `initialDelaySeconds: 2`.
- Stratégie de mise à jour **sans coupure** :

  ```yaml
  strategy:
    type: RollingUpdate
    rollingUpdate:
      maxUnavailable: 0   # aucun pod indisponible pendant la mise à jour
      maxSurge: 1         # un pod neuf prêt avant qu'un ancien soit retiré
  ```

nginx résout le DNS du backend **au démarrage** : je déploie donc le backend (Service + pod)
avant le frontend. Si un pod frontend démarre trop tôt, il suffit de le laisser redémarrer une
fois le backend prêt.

## Étape 5 — Services

- **backend** : `service-back.yaml` (fourni), `ClusterIP` port 3000, interne au cluster.
- **frontend** : `service-front.yaml`, `LoadBalancer` port 80, exposé hors du cluster via le
  loadbalancer k3d sur `http://localhost:8080`.

## Étape 6 — Application fonctionnelle

```bash
kubectl apply -f manifests/
kubectl get pods,svc
```

L'application charge sur `http://localhost:8080` ; j'ajoute des todos et la ligne « Backend pod :
backend-xxxx » indique quel pod backend a répondu.

![Application Mini Todo en v1.0](screenshots/todobleu.png)

## Étape 7 — Rolling update v1 → v2

Surveillance des pods dans un terminal séparé, puis passage en 2.0 :

```bash
kubectl get pods -w -l app=frontend
kubectl apply -f manifests/deployment-front.yaml   # image front:2.0
kubectl rollout status deployment/frontend
```

Après le rollout, le navigateur affiche le thème violet/orange avec le badge « v2.0 — NEW ». La
bascule s'est faite sans coupure (`maxUnavailable: 0`).

Avant (v1.0, bleu) :

![Frontend v1.0](screenshots/todobleu.png)

Après (v2.0, violet) :

![Frontend v2.0](screenshots/todoviolet.png)

## Étape 8 — Déploiement raté & rollback

Je pointe volontairement vers une image inexistante :

```bash
kubectl set image deployment/frontend frontend=stephanparichon/epsi-k8s-front:99.0
kubectl get pods -w -l app=frontend
```

**Observation.** Le nouveau pod reste bloqué en `ImagePullBackOff` et ne devient jamais `Ready`.
Grâce à `maxUnavailable: 0`, Kubernetes **refuse de retirer les anciens pods** tant que le neuf
n'est pas prêt : le rollout reste en attente, mais les 2 pods v2.0 continuent de servir.
`http://localhost:8080` reste accessible — **aucune coupure** côté utilisateur.

![Pod bloqué en ImagePullBackOff, les 2 pods v2.0 restent Running](screenshots/08-imagepullbackoff.png)

Retour à la version qui marche :

```bash
kubectl rollout undo deployment/frontend
kubectl rollout status deployment/frontend
```

![Retour à l'état sain : 2 pods v2.0 Running](screenshots/08-imagepullbackoff_disparu.png)

**Pourquoi `rollout undo` ?** C'est le mécanisme natif de Kubernetes, qui s'appuie sur
l'historique des ReplicaSets : plus rapide et plus sûr que rééditer le YAML à la main, et il
garantit un retour exact à l'état précédent. Réappliquer `deployment-front.yaml` (déjà en 2.0)
aurait donné le même résultat.

## Étape 9 — Test du Secret avec curl

La route admin `POST /api/admin/clear` est protégée par l'en-tête `X-Admin-Token`.

```bash
# Sans token (ou token erroné) -> 401
curl -i -X POST http://localhost:8080/api/admin/clear

# Avec le bon token -> 200, vide les todos
curl -i -X POST http://localhost:8080/api/admin/clear -H "X-Admin-Token: s3cr3t-token-td"
```

Sans token → **401** :

![Requête refusée sans token (401)](screenshots/step_9_wrongtoken.png)

Avec le bon token → **200** et todos vidées :

![Requête acceptée avec le bon token (200)](screenshots/step_9_goodtoken.png)

Après ce second appel, le navigateur ne montre plus aucune todo :

![Liste des todos vidée](screenshots/no_more_todo.png)

## Analyse du fichier `98-backend-broken.yaml`

Ce manifest déploie le backend **sans injecter la variable `ADMIN_TOKEN`**. Or le contrat de
l'image (`stephanparichon/epsi-k8s-bff:1.0`) est explicite : le backend **exige `ADMIN_TOKEN` au
démarrage et refuse de démarrer si elle est absente**.

Conséquence attendue : le pod plante en boucle (`CrashLoopBackOff`). Le processus Node.js s'arrête
immédiatement, Kubernetes le redémarre, il replante — avec un backoff croissant. Le Service
backend n'a alors aucun endpoint prêt, et le frontend ne peut plus proxifier `/api/`.

Diagnostic à mener :

```bash
kubectl get pods -l app=backend     # STATUS: CrashLoopBackOff
kubectl logs deploy/backend         # erreur au démarrage : ADMIN_TOKEN manquant
kubectl describe pod <backend-pod>  # Last State: Terminated, redémarrages répétés
```

Correction (celle que j'applique dans mon `deployment-back.yaml`) — injecter la variable depuis
le Secret :

```yaml
env:
  - name: ADMIN_TOKEN
    valueFrom:
      secretKeyRef:
        name: backend-secret
        key: admin-token
```

Autres défauts à écarter si un pod ne devient pas `Ready` : labels incohérents entre `selector`
et `template` (Service sans endpoint), mauvais `containerPort`/`targetPort` (≠ 3000), ou
`readinessProbe` absente (trafic routé trop tôt).

## Contenu du dépôt

```
manifests/
├── configmap.yaml          (écrit)
├── deployment-back.yaml    (écrit)
├── deployment-front.yaml   (écrit, version finale 2.0)
├── service-back.yaml       (fourni, réutilisé)
└── service-front.yaml      (écrit)
screenshots/                captures des étapes 6 à 9
up.ps1 / up.sh              bootstrap du cluster et du déploiement
README.md
```
