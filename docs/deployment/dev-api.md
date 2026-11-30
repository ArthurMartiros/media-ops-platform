# media-api on ECS Fargate (dev)

media-api on ECS Fargate behind a public Application Load Balancer:

- `infrastructure/terraform/environments/dev/api.tf`: IAM roles, log group,
  task definition.
- `infrastructure/terraform/environments/dev/api-service.tf`: ALB, HTTP
  listener, target group, ECS service.

**Not implemented (lean dev setup):** HTTPS and a custom domain,
autoscaling, NAT.

## Service and load balancer

```
internet --HTTP :80--> ALB media-ops-platform-dev-api (public subnets, public_edge SG)
         --HTTP :8080--> ECS service media-api (1 Fargate task, public subnets,
                                                public IP, private_app SG only)
```

| Resource | Name | Settings |
|---|---|---|
| ALB | `media-ops-platform-dev-api` | Internet-facing, both public subnets, `public_edge` security group, drops invalid header fields, no deletion protection (dev) |
| Listener | port 80, HTTP | Forwards everything to the target group |
| Target group | `media-ops-platform-dev-api` | `ip` targets, HTTP 8080; health check `GET /healthz` expecting 200, every 15 s (5 s timeout, 2 healthy / 3 unhealthy); 30 s deregistration delay |
| ECS service | `media-api` | Cluster `media-ops-platform-dev`, the Terraform-managed `media-api` task definition, desired count 1, Fargate 1.4.0 |

The service's network settings:
- the two public subnets with a public IP (no NAT: tasks reach ECR,
  Secrets Manager, CloudWatch Logs, S3 and Cognito through it);
- only the `private_app` security group.

Security groups are reused unchanged
(`infrastructure/terraform/modules/security-groups/rules.tf`):
- `public_edge` allows port 80 from the internet and sends only port 8080
  to `private_app`;
- `private_app` accepts port 8080 from `public_edge` only.

A task's public IP therefore accepts no direct traffic.

Deployments: rolling, 100% minimum and 200% maximum, so the new task starts
before the old one stops. A deployment that never becomes healthy is rolled
back by the circuit breaker. The ALB ignores health-check failures for the
first 60 s of a task. ECS Exec is disabled.

The base URL is `terraform output -raw api_url` (`http://<ALB DNS name>`).

### Before the first apply of the service

The service starts a task as soon as it is created, and media-api exits at
startup unless all of these hold:

1. The CloudFront private-key secret holds a plaintext, unencrypted RSA PEM
   (not JSON) that matches the CloudFront public key.
2. [DB init](dev-database-init.md) has run successfully with the
   `db_init_image` that `api_image` is being moved to.
3. The task can assume its execution role (confirmed by a successful
   register-user run, which uses the same trust conditions).

Otherwise ECS keeps replacing the failing task until the deployment's
circuit breaker stops it.

### Known limitations (dev)

- **HTTP only.** Access tokens travel unencrypted between clients and the
  ALB. Use test accounts only. HTTPS needs a domain and an ACM certificate.
- **Client IPs.** `APP_TRUSTED_PROXIES` isn't set, so media-api sees the
  ALB's address as the client. Per-IP rate limits then apply to all clients
  together. Setting it to the public subnet CIDRs means a new task
  definition revision.
- **Cookies.** Signed cookies only reach CloudFront when the API and
  CloudFront share a parent domain (`CLOUDFRONT_COOKIE_DOMAIN`), which needs
  a custom domain.
- **CloudFront TLS.** The distribution uses the default `*.cloudfront.net`
  certificate, which still accepts TLS 1.0 and 1.1. Raising the minimum
  (for example `TLSv1.2_2021`) needs a custom domain and an ACM certificate.
- **No access logging.** Neither S3 server access logs nor CloudFront logs
  are enabled, so media reads and uploads can't be audited.
- **Old upload versions are kept.** Noncurrent versions under `uploads/` are
  retained indefinitely in dev (the expiry rule is off); see
  [media-bucket-access.md](../security/media-bucket-access.md).
- **No orphan cleanup.** Nothing deletes orphaned objects in S3 (for
  example sources of abandoned uploads). The pending-upload cleaner only
  marks database records as failed.

## What it creates

| Resource | Name | Purpose |
|---|---|---|
| Task definition | family `media-api` | Fargate, `awsvpc`, 256 CPU / 512 MiB, Linux X86_64, one container `media-api` on port 8080/tcp |
| Log group | `/ecs/media-ops-platform-dev/api` | 14-day retention, stream prefix `api` |
| Execution role | `media-ops-platform-dev-api-execution` | Used by ECS: pull the image, write logs, inject `DATABASE_URL` |
| Task role | `media-ops-platform-dev-api-task` | Used by media-api: presigned uploads, read the CloudFront signing key |

**Image:** `var.api_image`, a digest-pinned private-ECR image. The DB-init
`migrate` step uses its own variable, `db_init_image`, so the database can be
migrated before the API moves to a new image. Both are set only in
`environments/dev/release.auto.tfvars`; see [Releasing a new image](#releasing-a-new-image).

### Releasing a new image

Releases are deployed by the GitHub Actions workflow
[`.github/workflows/deploy-api.yml`](../../.github/workflows/deploy-api.yml)
("Deploy media-api to ECS (dev)").

**1. Record the release.** Take the `image_uri` output of the `publish` job
in `.github/workflows/publish-api.yml`
(`099989192901.dkr.ecr.eu-central-1.amazonaws.com/media-api@sha256:…`). Set
**both** `db_init_image` and `api_image` in
`infrastructure/terraform/environments/dev/release.auto.tfvars` to it, and
merge that change to `main`. The workflow refuses a release that changes
`db_init_image` without moving `api_image` to the same image.

**2. Run the workflow.** GitHub → Actions → **Deploy media-api to ECS (dev)**
→ Run workflow, branch **`main`**, with the defaults for a normal release:

| Input | Normal release | Meaning |
|---|---|---|
| `api_rollback` | `false` | See [API-only rollback](#api-only-rollback) |
| `verify_oidc_only` | `false` | See [OIDC check](#oidc-check) |

The workflow is manual only, and every job first checks that it runs on
`refs/heads/main`. The deploy job authenticates to AWS with **GitHub OIDC**
(no stored AWS keys): it assumes the role in the `dev-deploy` environment
variable `AWS_DEPLOY_ROLE_ARN`, in `AWS_REGION` (`eu-central-1`).

**`dev-deploy` environment:** it currently restricts deployments to the
`main` branch, but it has **no required-reviewer approval gate**. A
deployment starts as soon as someone runs the workflow.

**3. What the workflow does.**

1. **Offline checks:** `terraform fmt`, `validate` and the dev tests.
2. **Release rules:** reads the desired images from `release.auto.tfvars`
   and the deployed ones from the Terraform outputs `db_init_image` and
   `api_image`. It stops if the registered API task definition doesn't match
   the `api_image` output (drift).
3. **Phase 1, DB init:** plans with the API image pinned to the deployed
   value, so only the `media-api-db-init` task definition can change. A plan
   guard rejects anything else. If the plan has changes, it is applied (a new
   DB-init revision is registered). Then
   [`run-db-init.sh`](dev-database-init.md#run) runs the DB-init task. All
   three containers (`create-roles`, `migrate`, `grant-privileges`) must exit
   0. DB init runs on every deployment; it is idempotent.
4. **Phase 2, API:** runs **only after DB init succeeded**. Plans from
   `release.auto.tfvars`; the guard allows only the `media-api` task
   definition replacement and the `media-api` service update. If the plan
   has changes, it is applied.
5. **Verification:** waits for the ECS service to become stable, then
   requires one PRIMARY deployment on the new task definition with
   `rolloutState` `COMPLETED`, no other deployments, and running = desired
   (1 task). Finally `GET <api_url>/healthz` and `/readyz` must return
   HTTP 200.

Plans are saved on the runner, never uploaded, and deleted at the end. The
job runs in the `terraform-dev-state` concurrency group, so it never
overlaps the Terraform CI plan, and Terraform state locking stays enabled.

#### OIDC check

Running the workflow with `verify_oidc_only = true` only prints the OIDC
`sub` and `aud` claims the deploy role's trust policy must match. It makes
no AWS calls and **does not deploy**: the deploy job is skipped.

#### API-only rollback

`api_rollback = true` allows `api_image` to differ from `db_init_image`, so
the API can be moved back to an earlier image. It is an **operator
assertion**, not an automatic rollback and not a schema check: the workflow
doesn't verify that the older image works with the current database.
media-api refuses to start against a database migrated by a newer release,
so this is only safe when no migrations were added since that image. Leave
it `false` for normal releases.

#### Failure and recovery

- **A plan guard rejects a plan:** nothing in that phase is applied. Inspect
  the plan output for the unexpected change before running again.
- **DB init fails** (a container exits non-zero): the workflow stops before
  phase 2, so the API keeps running its previous image. Read the
  `db-init/*` log streams and fix forward with a new image.
- **The DB-init task waiter times out, or the launch outcome is unknown:** the
  task may still be running. Inspect the actual ECS task (cluster
  `media-ops-platform-dev`, `startedBy=db-init-manual`) and all three
  container exit codes before considering a retry. **Don't rerun blindly**: a
  second task would run concurrently.
- **No automatic rollback across database migrations.** If the rollout or
  the health checks fail after phase 1 migrated the database, fix forward
  with a new release. ECS's circuit breaker may return the service to the
  previous revision, but new tasks with an older image will refuse to start
  against the migrated schema.
- **Service-only change rejected:** after a circuit-breaker rollback, the
  next phase-2 plan may propose only a service update (back to the revision
  in state). The guard rejects that; investigate, then release deliberately.

Superseded API task-definition revisions remain ACTIVE because
`skip_destroy` is enabled, so they stay available for the service. Clean up
old revisions deliberately; Terraform destroy does not deregister them.

#### Example: successful release

| | |
|---|---|
| Commit | `5733b2f` |
| Image digest | `sha256:17fb85d79b594f8146ca5a6d88c477abeb080ae66384154952c2e7808d958054` |
| DB-init task definition | `media-api-db-init:2` |
| API task definition | `media-api:2` |
| ECS service | 1 desired / 1 running |
| `/healthz`, `/readyz` | HTTP 200 |

**Container:**
- Read-only root filesystem, all Linux capabilities dropped. It runs as the
  image's nonroot user (65532).
- Health check: `media-api healthcheck`, which calls `/healthz` on
  loopback, every 30 s (5 s timeout, 3 retries, 15 s start period). ECS
  ignores the image's Docker `HEALTHCHECK`, so it is repeated in the task
  definition.
- Stop timeout 30 s, above the app's default 20 s drain.

## Monitoring

Defined in `infrastructure/terraform/environments/dev/monitoring.tf`.

| | |
|---|---|
| Alarm | `media-ops-platform-dev-api-healthy-hosts` |
| Condition | `AWS/ApplicationELB` `HealthyHostCount`, `Minimum` below 1 for 2 of 2 one-minute periods (media-api target group) |
| Missing data | Not breaching: ALB metrics can be absent while the API is idle |
| Notification | SNS topic `media-ops-platform-dev-alerts`, on entering ALARM only (no recovery message) |

The topic policy lets only this alarm (via `cloudwatch.amazonaws.com`, this
account) publish to the topic.

**Email subscription (manual).** Terraform doesn't manage it. In the SNS
console, open the topic → Create subscription → protocol `Email`, then the
recipient must click the confirmation link. It stays `PendingConfirmation`
until then.

**Test delivery without triggering the alarm.** In the SNS console, open
the topic → Publish message, with a subject such as "media-api alert test".
The confirmed address should receive it. Don't force the alarm state for
this.

**When the alarm fires:**

1. **ECS service events:** ECS → cluster `media-ops-platform-dev` → service
   `media-api` → Events (failed starts, unhealthy targets, circuit breaker).
2. **Stopped task reason:** the service's stopped tasks → stopped reason and
   container exit code (for example an image pull failure or a startup
   error).
3. **ALB target health:** EC2 → Target groups → `media-ops-platform-dev-api`
   → Targets (health status and reason).
4. **API logs:** CloudWatch log group `/ecs/media-ops-platform-dev/api`
   (startup errors such as a missing CloudFront key or an unmigrated
   database).
5. **Endpoints:** `GET <api_url>/healthz` (process up) and `/readyz`
   (dependencies ready).
6. **Recent deployments:** the last "Deploy media-api to ECS (dev)" run and
   the service's deployments (a rollout or a circuit-breaker rollback). See
   [Failure and recovery](#failure-and-recovery).

## Security boundaries

| Component | Boundary |
|---|---|
| ALB | Internet-facing, port 80 (HTTP) from anywhere; forwards only to the tasks on 8080 |
| ECS tasks | 8080 from the ALB only. Public IP (no NAT) but no other inbound. Egress: 443 to the internet, 5432 to RDS |
| RDS | Private subnets, not publicly accessible; 5432 from the tasks only |
| S3 | Public access fully blocked, ACLs disabled, every request must use TLS. Uploads only through short-lived presigned URLs |
| CloudFront | Reads only `media/*` through Origin Access Control; requires signed cookies; redirects viewers to HTTPS |

Details: [Network](#network), [Permissions](#permissions),
[Permissions boundaries](#permissions-boundaries) and
[media-bucket-access.md](../security/media-bucket-access.md).

## Configuration

Environment variables (identifiers only, no secret values):

| Variable | Value |
|---|---|
| `APP_ENV` / `APP_PORT` / `APP_STORAGE_DRIVER` | `dev` / `8080` / `postgres` |
| `AWS_REGION` | `var.aws_region` |
| `JWT_ISSUER` | `cognito_issuer` output |
| `JWT_JWKS_URL` | issuer followed by `/.well-known/jwks.json` |
| `JWT_AUDIENCE` | Cognito app client ID |
| `JWT_AUDIENCE_CLAIM` | `client_id` (Cognito access tokens; see [dev-cognito.md](dev-cognito.md)) |
| `CLOUDFRONT_DOMAIN` / `CLOUDFRONT_PUBLIC_KEY_ID` | CloudFront distribution domain and public key ID |
| `CLOUDFRONT_PRIVATE_KEY_SOURCE` | `secretsmanager` |
| `AWS_SECRET_NAME` | ARN of `media-ops-platform/dev/media-api/cloudfront-private-key` |
| `OBJECT_STORE_DRIVER` / `S3_BUCKET` / `S3_UPLOAD_PREFIX` / `S3_EXPECTED_BUCKET_OWNER` | `s3` / media bucket / `uploads` / account ID |

Secrets:

- **`DATABASE_URL`** is injected by ECS from the `database_url` key of the
  `db-app` secret (the least-privilege `media_api_app` role).
- **The CloudFront private key** is not injected. media-api reads it itself
  at startup with the task role. If the key can't be loaded (for example,
  the secret has no value yet), media-api fails during startup and the task
  stops. The secret has no value until an operator sets it (see
  [dev-database-secrets.md](dev-database-secrets.md)), so populate it before
  starting any task.

Left at their defaults for now, and to be decided with the load balancer:
`APP_TRUSTED_PROXIES`, `APP_ALLOWED_ORIGINS` and `CLOUDFRONT_COOKIE_DOMAIN`.

## Network

Set by the ECS service (see [Service and load balancer](#service-and-load-balancer)),
not by the task definition. The task uses the existing app security group
(`private_app_sg_id` output), which allows 8080 from the ALB, 443 egress (ECR,
Secrets Manager, CloudWatch Logs, S3, Cognito JWKS) and 5432 to RDS. There is
no NAT gateway, so tasks run in the public subnets with a public IP.

## Permissions

| Role | Allows |
|---|---|
| Execution | `ecr:GetAuthorizationToken` (`*`; no resource scoping exists). `ecr:BatchGetImage` and `ecr:GetDownloadUrlForLayer` on `repository/media-api`. `logs:CreateLogStream` and `logs:PutLogEvents` on the API log group's streams. `secretsmanager:GetSecretValue` on the `db-app` secret |
| Task | `s3:PutObject` and `s3:GetObject` on `<media bucket>/uploads/*`, only in the owner account (`s3:ResourceAccount`; from `modules/iam`). `secretsmanager:GetSecretValue` on the CloudFront private-key secret |

Neither role can read the RDS master or `db-migrator` secrets, the served
`media/` prefix, or KMS keys (all secrets use the AWS-managed key and the
bucket uses SSE-S3). Both trust only `ecs-tasks.amazonaws.com`, with
`aws:SourceAccount` = the account and `aws:SourceArn` like
`arn:aws:ecs:<region>:<account>:*`.

## Permissions boundaries

Both roles have customer-managed permissions boundaries, like the
[DB-init role](dev-database-init.md#permissions-boundary). An administrator
creates them outside Terraform, **before** the first apply, and the
Terraform identity can't edit them.

| Role | Boundary | Variable |
|---|---|---|
| Execution | `arn:aws:iam::099989192901:policy/MediaOpsDevApiExecutionBoundary` | `api_execution_boundary_arn` |
| Task | `arn:aws:iam::099989192901:policy/MediaOpsDevApiTaskBoundary` | `api_task_boundary_arn` |

Each boundary allows exactly what its role's inline policies grant (table
above), with the exact ARNs from the Terraform outputs `db_app_secret_arn`,
`cloudfront_private_key_secret_arn` and `media_bucket_arn`. When an inline
policy gains a permission, the boundary must be updated first.
