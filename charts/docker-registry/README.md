# Docker Registry (Helm)

Deploy a private Docker Registry (`registry:2`) on Kubernetes with:

- **Configurable values** (image/resources/ingress/storage/GC/…)
- **Authentication** without plaintext in values (auto-generated password or your own Secret)
- **Custom domain + TLS** via Ingress (cert-manager friendly)
- **Redis metadata cache** (embedded for dev or external for prod)
- **Periodic garbage collection** via CronJob
- **CI linting** (GitHub Actions workflow included at `.github/workflows/helm-ci.yml`)

---

## Table of contents

- [Architecture](#architecture)  
- [Prerequisites](#prerequisites)  
- [Quick start](#quick-start)  
- [Installation](#installation)  
  - [A) NodePort (Kind/Minikube, no Ingress)](#a-nodeport-kindminikube-no-ingress)  
  - [B) Ingress + TLS (custom domain)](#b-ingress--tls-custom-domain)  
- [Authentication (no plaintext password)](#authentication-no-plaintext-password)  
- [Persistence / Storage](#persistence--storage)  
- [Redis metadata cache](#redis-metadata-cache)  
- [Garbage collection (GC)](#garbage-collection-gc)  
- [Push / Pull test](#push--pull-test)  
- [Values highlights](#values-highlights)  
- [Security & production notes](#security--production-notes)  
- [Troubleshooting](#troubleshooting)  
- [Uninstall](#uninstall)

---

## Architecture

```
Client (docker/nerdctl)
   │  HTTPS  (registry.example.com)
Ingress (nginx/traefik)
   │
Service (ClusterIP)
   │
Deployment  registry:2
   ├── PVC (filesystem storage)  <-- configurable
   ├── htpasswd (initContainer)  <-- generated from Secret
   └── Redis (cache)             <-- embedded or external
CronJob GC  --> periodic garbage-collect
```

- Container listens on **:5000** (registry default). Ingress exposes **80/443**.
- Filesystem backend via PVC for simplicity. For multi-replica HA, consider S3/GCS.

---

## Prerequisites

- Kubernetes cluster (Kind/Minikube ok)
- Helm v3.9+ (tested with ≥ v3.14)
- (Optional) Ingress controller (ingress-nginx/traefik)
- (Optional) cert-manager for automatic TLS

---

## Quick start

```bash
kubectl create ns registry || true

# Easiest: NodePort (no Ingress)
helm upgrade --install myreg charts/docker-registry -n registry \
  --set nodePort.enabled=true --set nodePort.port=32050 \
  --set auth.enabled=true --set auth.adminUser=admin

# Show the auto-generated credentials (also printed after install)
helm get notes myreg -n registry
```

Find your node IP (Kind/Minikube) and test push/pull in the section below.

---

## Installation

### A) NodePort (Kind/Minikube, no Ingress)

```bash
kubectl create ns registry || true
helm upgrade --install myreg charts/docker-registry -n registry \
  --set nodePort.enabled=true --set nodePort.port=32050 \
  --set auth.enabled=true --set auth.adminUser=admin
```

> Dev-only note: If you don’t use TLS here, Docker may require configuring an `insecure-registries` entry for `<NODE_IP>:32050`. Prefer TLS via Ingress for real use.

### B) Ingress + TLS (custom domain)

```bash
helm upgrade --install myreg charts/docker-registry -n registry \
  --set ingress.enabled=true \
  --set ingress.className=nginx \
  --set ingress.hosts[0].host=registry.example.com \
  --set ingress.tls.enabled=true \
  --set ingress.tls.secretName=registry-tls \
  --set auth.enabled=true --set auth.adminUser=admin
```

- **DNS**: point `registry.example.com` to your Ingress LB IP.
- **cert-manager** (Let’s Encrypt) example:
  ```bash
  --set ingress.annotations."cert-manager\.io/cluster-issuer"=letsencrypt-prod
  ```

---

## Authentication (no plaintext password)

This chart **does not require plaintext passwords in values**.

- On first install, the chart **generates a random admin password** (length configurable) and stores it in a Secret `(<release>-auth)` using Helm’s `lookup`. On upgrades, the existing Secret is **reused**.
- Credentials are printed in the Helm **NOTES** after install (and can be re-printed later).

Reprint credentials:

```bash
helm get notes myreg -n registry
# or read directly from Secret:
kubectl -n registry get secret myreg-auth -o jsonpath='{.data.username}' | base64 -d; echo
kubectl -n registry get secret myreg-auth -o jsonpath='{.data.password}' | base64 -d; echo
```

Use your own Secret (skip auto-gen):

```bash
kubectl -n registry create secret generic my-existing-auth \
  --from-literal=username=admin --from-literal=password='S3cureP4ss!'

helm upgrade --install myreg charts/docker-registry -n registry \
  --set auth.enabled=true \
  --set auth.existingSecret=my-existing-auth
```

**Rotate password**: if using auto-generated credentials, delete the auth Secret and run `helm upgrade` to generate a new one.

---

## Persistence / Storage

The chart supports **PVC creation**, **existing PVC**, **emptyDir**, and advanced options.

**Create new PVC (default)**

```yaml
persistence:
  enabled: true
  size: 20Gi
  storageClass: ""          # cluster default if empty
  accessModes: ["ReadWriteOnce"]
  volumeMode: Filesystem
  dataDir: /var/lib/registry
  subPath: ""               # optional sub-folder within PVC
  annotations: {}
  labels: {}
  selector: {}              # bind to specific PVs if needed
```

**Use an existing PVC**

```bash
helm upgrade --install myreg charts/docker-registry -n registry \
  --set persistence.enabled=true \
  --set persistence.existingClaim=my-precreated-pvc
```

**Ephemeral mode (dev only)**

```yaml
persistence:
  enabled: false
  emptyDir:
    medium: ""     # or "Memory"
    sizeLimit: ""  # e.g., "5Gi"
```

> Filesystem backends are typically **RWO / single-writer**. For multi-replica HA, switch to an object storage backend (S3/GCS) and update config accordingly.

---

## Redis metadata cache

Docker Registry can cache blob descriptor lookups in Redis to reduce latency.

- **Embedded Redis** (default for dev):
  ```yaml
  redis:
    enabled: true
  ```
- **External Redis** (recommended for prod):
  ```yaml
  redis:
    enabled: false
    external:
      host: redis.prod.example.com
      port: 6379
      db: 0
  ```

When enabled, the chart injects:

```yaml
cache:
  blobdescriptor: redis
```

---

## Garbage collection (GC)

A CronJob runs `registry garbage-collect` on your schedule:

```yaml
gc:
  enabled: true
  schedule: "0 3 * * *"    # daily 03:00
  deleteUntagged: true
  dryRun: false
```

**Safety**: GC should run when the registry is not mutating (no pushes). Two patterns:

- **Quiet-down hooks** *(example included)*: scale down before/after (Helm hooks).  
- **Safe GC inside CronJob** *(recommended)*: scale to 0 → run GC → scale back up. You can adapt the CronJob template to perform this automatically with `kubectl` in the job.

---

## Push / Pull test

### NodePort

```bash
REG_ADDR=<NODE_IP>:32050
docker login $REG_ADDR -u <user> -p <pass>
docker pull alpine:3
docker tag alpine:3 $REG_ADDR/demo/alpine:3
docker push $REG_ADDR/demo/alpine:3
docker pull $REG_ADDR/demo/alpine:3
```

### Ingress + TLS

```bash
docker login registry.example.com -u <user> -p <pass>
docker tag alpine:3 registry.example.com/library/alpine:3
docker push registry.example.com/library/alpine:3
docker pull registry.example.com/library/alpine:3
```

---

## Values highlights

```yaml
image:
  repository: registry
  tag: "2"

service:
  type: ClusterIP
  port: 5000        # container listens on 5000 (default)

ingress:
  enabled: true
  className: "nginx"
  hosts:
    - host: registry.example.com
      path: /
  tls:
    enabled: true
    secretName: registry-tls
  annotations: {}
  # cert-manager.io/cluster-issuer: letsencrypt-prod

auth:
  enabled: true
  adminUser: admin
  existingSecret: ""   # set to use your own Secret (username/password)
  secretName: ""       # override name of the managed Secret
  passwordLength: 24   # auto-generated password length

redis:
  enabled: true        # embedded
  external:            # use when redis.enabled=false
    host: ""
    port: 6379
    db: 0

gc:
  enabled: true
  schedule: "0 3 * * *"
  deleteUntagged: true
  dryRun: false

nodePort:
  enabled: false
  port: 32050
```

---

## Security & production notes

- **Secrets**: use external secret managers for password rotation and auditing.  
- **NetworkPolicies**: restrict who can reach the registry (e.g., CI runners/VPN).  
- **TLS**: use public CA certs for internet-facing endpoints; avoid `insecure-registries`.  
- **Backups**: snapshot PVCs (filesystem) or lifecycle policies for object storage.  
- **Observability**: inspect Ingress access logs, registry logs, and GC job logs.  
- **Scale/HA**: for multiple replicas or multi-AZ, use object storage backend (S3/GCS) and revisit GC mechanics.

---

## Troubleshooting

- **401 Unauthorized**  
  Wrong creds or Secret not mounted. Reprint with `helm get notes` or read from Secret.

- **`x509: certificate signed by unknown authority`**  
  Use a valid TLS cert (cert-manager) or trust your internal CA on clients.

- **Large image push fails (413/size limits)**  
  If using ingress-nginx, increase body size (annotation `nginx.ingress.kubernetes.io/proxy-body-size: "0"`).

- **GC removed referenced blobs**  
  Ensure GC runs when registry is quiescent (scale to 0 or enable read-only during GC).

---

## Uninstall

```bash
helm uninstall myreg -n registry
# (optional) remove PV/PVC if you created them and want a clean slate
kubectl delete pvc -n registry -l app.kubernetes.io/instance=myreg
```

---

**CI**: A simple linting workflow is provided at `.github/workflows/helm-ci.yml` (Helm lint + yamllint). Extend with chart-testing/kubeconform as needed.
