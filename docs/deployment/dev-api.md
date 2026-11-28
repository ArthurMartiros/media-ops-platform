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

Use the `image_uri` output of the `publish` job in
`.github/workflows/publish-api.yml`
(`099989192901.dkr.ecr.eu-central-1.amazonaws.com/media-api@sha256:…`).

1. **Migrate first.** Set `db_init_image` to the new `image_uri` in
   `release.auto.tfvars`. Plan: expect only `aws_ecs_task_definition.db_init`
   to be replaced. Apply, then run
   [`run-db-init.sh`](dev-database-init.md#run) and require all three
   containers to exit 0.
2. **Then the API.** Set `api_image` to the same value. Plan: expect only
   `aws_ecs_task_definition.api` to be replaced and `aws_ecs_service.api`
   updated. Apply.
3. **Verify.** Wait for the service to stabilise
   (`aws ecs wait services-stable --cluster media-ops-platform-dev --services media-api`),
   then check `GET <api_url>/healthz` and `/readyz`.

Migrations must stay compatible with the previous API image: old and new
tasks run side by side during the rollout. Superseded API task-definition
revisions remain ACTIVE because `skip_destroy` is enabled, allowing the
service to be rolled back to a previous revision. Clean up old revisions
deliberately; Terraform destroy does not deregister them.

**Container:**
- Read-only root filesystem, all Linux capabilities dropped. It runs as the
  image's nonroot user (65532).
- Health check: `media-api healthcheck`, which calls `/healthz` on
  loopback, every 30 s (5 s timeout, 3 retries, 15 s start period). ECS
  ignores the image's Docker `HEALTHCHECK`, so it is repeated in the task
  definition.
- Stop timeout 30 s, above the app's default 20 s drain.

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
