# Local PostgreSQL (Kind)

How the `media-api` runs against an in-cluster PostgreSQL 18.7 in the local
Kind cluster (`media-ops-local`, namespace `default`).

## Architecture

```
infrastructure/kubernetes/
├── base/                         # environment-agnostic API (no database config)
│   ├── deployment.yaml
│   └── service.yaml
└── overlays/local/
    ├── kustomization.yaml        # api + postgres + migrations (render/validate only)
    ├── api/                      # base + patch: APP_STORAGE_DRIVER=postgres,
    │   │                         #   DATABASE_URL <- Secret media-api-db-runtime
    │   └── deployment-postgres.patch.yaml
    ├── postgres/                 # local-only database
    │   ├── deployment.yaml       # postgres:18.7, 1 replica, Recreate strategy
    │   ├── service.yaml          # ClusterIP "postgres":5432
    │   ├── pvc.yaml              # postgres-data, 2Gi, StorageClass "standard"
    │   └── initdb/10-media-api-roles.sh   # -> ConfigMap postgres-initdb
    └── migrations/
        └── job.yaml              # media-api-migrate-v1: media-api migrate up
```

```
media-api (x2) ──DATABASE_URL (media_api_app)──────┐
                                                   ▼
media-api-migrate-vN ──DATABASE_URL (media_api_migrator)──► Service postgres:5432
                                                   │
                                            Deployment postgres
                                                   │
                                     PVC postgres-data → /var/lib/postgresql
                                     (PGDATA = /var/lib/postgresql/18/docker)
```

Roles created on first initialisation:

| Role                 | Purpose                                                                 |
|----------------------|-------------------------------------------------------------------------|
| `POSTGRES_USER`      | Superuser, administration only. Never used by the application.          |
| `media_api_migrator` | Owns the database and schema `public`, and runs migrations.             |
| `media_api_app`      | Runtime: `CONNECT`, `USAGE` on `public`, `SELECT` on all tables, including future tables created by the migrator (`ALTER DEFAULT PRIVILEGES`). |

The PostgreSQL pod runs as UID/GID 999 (the image's `postgres` user). It has a
read-only root filesystem, no capabilities and `RuntimeDefault` seccomp. Writable
paths: the PVC, plus `emptyDir`s for `/var/run/postgresql`, `/tmp` and `/dev/shm`.

> **Init scripts run once.** `/docker-entrypoint-initdb.d` only runs when the
> data directory is empty, i.e. on the first start with a new PVC. Changing the
> script or the `postgres-bootstrap` passwords later has **no effect** on an
> existing database. Either reset the database (below) or re-run the idempotent
> script by hand:
> `kubectl exec deploy/postgres -- /docker-entrypoint-initdb.d/10-media-api-roles.sh`

## Secret prerequisites

These Secrets must exist in `default` before you deploy. They are never stored
in Git. Keep any source files under the git-ignored `secrets/` directory.

| Secret                  | Keys                                                                    | Used by            |
|-------------------------|-------------------------------------------------------------------------|--------------------|
| `postgres-bootstrap`    | `POSTGRES_USER`, `POSTGRES_PASSWORD`, `POSTGRES_DB`, `MIGRATOR_PASSWORD`, `APP_PASSWORD` | postgres Deployment |
| `media-api-db-migrator` | `DATABASE_URL`                                                          | migration Job      |
| `media-api-db-runtime`  | `DATABASE_URL`                                                          | media-api Deployment |
| `media-api-secrets`     | `dev_jwks`, `cloudfront_private_key` (existing)                         | media-api Deployment |

`DATABASE_URL` format (the password must match the bootstrap Secret and be
URL-encoded if it contains reserved characters):

```
postgres://media_api_migrator:<MIGRATOR_PASSWORD>@postgres.default.svc.cluster.local:5432/<POSTGRES_DB>?sslmode=disable
postgres://media_api_app:<APP_PASSWORD>@postgres.default.svc.cluster.local:5432/<POSTGRES_DB>?sslmode=disable
```

To create the Secrets from local env files (one `KEY=value` per line):

```sh
kubectl create secret generic postgres-bootstrap    --from-env-file=secrets/postgres/bootstrap.env
kubectl create secret generic media-api-db-migrator --from-env-file=secrets/postgres/migrator.env
kubectl create secret generic media-api-db-runtime  --from-env-file=secrets/postgres/runtime.env
```

To check that the keys are present (`describe` shows sizes, not values):

```sh
kubectl describe secret postgres-bootstrap media-api-db-migrator media-api-db-runtime
```

## Deploy (staged)

Run these from the repository root with the context set to `kind-media-ops-local`.
Always deploy the three layers separately, in this order. The API must only
switch to PostgreSQL after migrations have succeeded.

> **Do not `kubectl apply -k infrastructure/kubernetes/overlays/local`.** The
> full overlay contains the migration Job, so applying it after the Job's TTL
> cleanup recreates the Job and runs migrations outside this sequence. Use the
> full overlay only for `kubectl kustomize` rendering and review.

```sh
# 0. Render and review (no changes to the cluster)
kubectl kustomize infrastructure/kubernetes/overlays/local

# 1. Apply PostgreSQL (PVC, ConfigMap, Service, Deployment)
kubectl apply -k infrastructure/kubernetes/overlays/local/postgres

# 2. Wait for PostgreSQL readiness (first init runs before the pod is Ready)
kubectl rollout status deployment/postgres --timeout=300s
kubectl exec deploy/postgres -- pg_isready -h 127.0.0.1 -p 5432

# 3. Apply the migration Job
kubectl apply -k infrastructure/kubernetes/overlays/local/migrations

# 4. Wait for the Job to complete and inspect its logs
kubectl wait --for=condition=complete job/media-api-migrate-v1 --timeout=600s
kubectl logs job/media-api-migrate-v1

# 5. Apply the API layer (switches media-api to PostgreSQL) and wait
kubectl apply -k infrastructure/kubernetes/overlays/local/api
kubectl rollout status deployment/media-api --timeout=300s
```

If step 4 fails, the Job retries up to 6 times within 600 s. Check the error with
`kubectl logs job/media-api-migrate-v1` (or
`kubectl get pods -l app.kubernetes.io/name=media-api-migrate` followed by
`kubectl logs <pod>`), fix it, then rerun the migrations as described below.

## Inspect

```sh
kubectl get deploy,pods,svc,pvc,jobs -o wide
kubectl logs deploy/postgres --tail=100
kubectl logs deploy/media-api --tail=100
kubectl describe pod -l app=postgres            # probe failures, volume errors
kubectl exec deploy/postgres -- pg_isready -h 127.0.0.1 -p 5432

# Roles and privileges (runs as the bootstrap superuser over the local socket)
kubectl exec deploy/postgres -- sh -c 'psql -U "$POSTGRES_USER" -d "$POSTGRES_DB" -c "\du" -c "\dn+" -c "\ddp" -c "\dt"'
```

## Rerun migrations after updating the API image

Job pod templates are immutable and the image tag `media-api:local` does not
change, so a Job that has already run is never re-executed. Each rerun uses a
new Job name:

```sh
# 1. Build and load the new image into Kind
docker build -t media-api:local <path-to-api>
kind load docker-image media-api:local --name media-ops-local

# 2. Bump the Job revision: metadata.name media-api-migrate-v1 -> -v2
#    in infrastructure/kubernetes/overlays/local/migrations/job.yaml, then
kubectl apply -k infrastructure/kubernetes/overlays/local/migrations
kubectl wait --for=condition=complete job/media-api-migrate-v2 --timeout=600s

# 3. Restart the API so its pods pick up the reloaded image
kubectl rollout restart deployment/media-api
kubectl rollout status deployment/media-api --timeout=300s
```

To rerun without editing the file, delete the finished Job (this does not touch
the database), then apply again:
`kubectl delete job media-api-migrate-v1 --ignore-not-found && kubectl apply -k infrastructure/kubernetes/overlays/local/migrations`.

Finished Jobs are garbage-collected after 1 hour (`ttlSecondsAfterFinished`).
After that, applying `overlays/local/migrations` (or the full overlay) creates
the Job again and reruns `migrate up`. API-only changes therefore go through
`overlays/local/api` alone.

## Reset the local database

> **Warning:** deleting the PVC permanently destroys all local database data.
> There is no backup.

```sh
kubectl scale deployment/postgres --replicas=0
kubectl wait --for=delete pod -l app=postgres --timeout=120s
kubectl delete pvc postgres-data
kubectl delete job -l app.kubernetes.io/name=media-api-migrate --ignore-not-found

# Recreate. The empty volume triggers the init script again.
kubectl apply -k infrastructure/kubernetes/overlays/local/postgres
kubectl rollout status deployment/postgres --timeout=300s
# Then repeat "Deploy" steps 3–5.
```

Do a reset whenever you change the `postgres-bootstrap` credentials or
`initdb/10-media-api-roles.sh` and want a clean first-time initialisation.
