# media-ops-platform

AWS infrastructure, delivery pipeline and operations for
[**media-api**](https://github.com/ArthurMartiros/media-api), a Go backend for
private video playback. The API authenticates users with Amazon Cognito,
authorizes access per video and issues short-lived **CloudFront signed
cookies**. Players then stream media from CloudFront, which reads a private S3
bucket. Video bytes never pass through the API.

This repository holds the Terraform for the `dev` environment, the GitHub
Actions that publish and deploy the backend, operational scripts and
runbooks. The backend code, its tests and its own CI live in `media-api`.

## How the two repositories work together

| Repository | Owns |
|---|---|
| [media-api](https://github.com/ArthurMartiros/media-api) | Go service, database migrations, unit and integration tests, CI checks |
| media-ops-platform (this one) | AWS resources (Terraform), image publishing to ECR, deployment to ECS, runbooks |

1. A push to `main` in media-api runs its CI checks. When they pass, its
   `notify-infra` job sends a `repository_dispatch` (`backend-updated`) to
   this repository with the exact commit SHA.
2. [`publish-api.yml`](.github/workflows/publish-api.yml) builds exactly that
   commit and pushes it to ECR, tagged with the full SHA. It outputs the
   immutable `image_uri` (`…/media-api@sha256:…`).
3. A commit to `main` records that digest in
   [`release.auto.tfvars`](infrastructure/terraform/environments/dev/release.auto.tfvars),
   the single record of what dev runs.
4. [`deploy-api.yml`](.github/workflows/deploy-api.yml), run manually from
   `main`, migrates the database first, then rolls the API, and verifies the
   rollout.

Diagram: [docs/architecture/delivery-pipeline.md](docs/architecture/delivery-pipeline.md).

## Architecture (dev, eu-central-1)

| Layer | Resources |
|---|---|
| Network | VPC `10.20.0.0/16`, two public and two private subnets in two AZs, internet gateway, no NAT |
| Edge | Internet-facing ALB `media-ops-platform-dev-api` (HTTP :80) |
| Compute | ECS cluster `media-ops-platform-dev`, Fargate service `media-api` (1 task, port 8080), one-off DB-init and register-user tasks |
| Data | RDS PostgreSQL 18 (`media-ops-platform-dev`, single-AZ, private), credentials in Secrets Manager |
| Media | Private, versioned S3 bucket; CloudFront distribution with Origin Access Control and signed cookies |
| Identity | Cognito user pool `media-ops-platform-dev`, public app client `media-api-dev` |
| Images | ECR repository `media-api` (images referenced by digest) |
| Monitoring | CloudWatch alarm `media-ops-platform-dev-api-healthy-hosts` → SNS topic `media-ops-platform-dev-alerts` |

Diagram and request paths: [docs/architecture/system-architecture.md](docs/architecture/system-architecture.md).

Only the `dev` environment is deployed. There is no production environment
and no Kubernetes deployment on AWS (see [Repository layout](#repository-layout)).

## Repository layout

```
.github/workflows/
  terraform-ci.yml     fmt, validate, offline tests; read-only plan on main
  publish-api.yml      build media-api at an exact SHA, push to ECR, output the digest
  deploy-api.yml       manual two-phase ECS deployment (DB init, then API)
infrastructure/
  terraform/
    environments/dev/  the deployed environment (+ tests/, db-init/ SQL, release.auto.tfvars)
    modules/           networking, security-groups, s3, cloudfront, rds-postgres,
                       iam (runtime role), github-ecr-publisher
  scripts/             run-db-init.sh, run-register-user.sh (one-off ECS tasks)
  kubernetes/          local Kind development only (not deployed to AWS)
deployments/
  kubernetes/local/    Kind cluster configuration for local development
docs/
  architecture/        system and delivery-pipeline diagrams
  deployment/          runbooks (API, DB init, secrets, Cognito, user registration)
  security/            media bucket access model
```

**Local development only:** `infrastructure/kubernetes/` (Kustomize base
and a `local` overlay with PostgreSQL and a migration job) and
`deployments/kubernetes/local/` (Kind cluster configuration) run media-api
in a local Kind cluster. They are not deployed to AWS; see
[local-postgres.md](docs/deployment/local-postgres.md).

**Other:** `scripts/publish-api.sh` is an older manual publish script,
superseded by `publish-api.yml`. `environments/dev/b5_verification.tf` is a
retained B5 S3 verification fixture: it provisions a separate, narrowly
scoped IAM role (`media-api-b5-verification-dev`) for verifying the upload
permissions against real S3. It is not the ECS API runtime role.

## Security practices

- **No long-lived AWS credentials in CI:** GitHub Actions use OIDC roles for
  publishing, planning and deploying.
- **Least privilege:** separate execution and task roles per workload,
  scoped to specific resources (wildcards only where AWS requires them),
  each with an administrator-managed permissions boundary.
- **Private data:** RDS isn't publicly accessible and accepts connections
  only from the task security group. The bucket blocks all public access,
  requires TLS, and CloudFront can read only `media/*`.
- **Secrets:** database passwords are written to Secrets Manager with
  write-only arguments (never in state), injected into containers by ECS,
  and database roles get SCRAM passwords.
- **Immutable images:** deployments reference ECR digests, never tags.

Details: [dev-api.md: Security boundaries](docs/deployment/dev-api.md#security-boundaries)
and [media-bucket-access.md](docs/security/media-bucket-access.md).

## Operations

- **Releases:** two phases with strict plan guards. Phase 1 changes only the
  DB-init task definition and runs migrations; phase 2 changes only the API
  task definition and service. The job then checks that the rollout
  completed and `/healthz` and `/readyz` return 200.
- **Rollback:** the ECS circuit breaker rolls back failed rollouts. There is
  no automatic rollback across database migrations; those are fixed forward.
- **Monitoring:** an alarm when the ALB has no healthy API target, with
  email notification through SNS.
- **Serialization:** deploys and Terraform CI plans share a concurrency
  group, and Terraform state uses S3 locking.

Runbook: [docs/deployment/dev-api.md](docs/deployment/dev-api.md).

## Terraform validation and testing

All tests run offline with mocked providers: no AWS credentials or backend.

```bash
# dev environment
cd infrastructure/terraform/environments/dev
terraform fmt -check -recursive ../../
terraform init -backend=false
terraform validate
terraform test

# a module, for example
cd infrastructure/terraform/modules/s3
terraform init -backend=false
terraform test
```

[`terraform-ci.yml`](.github/workflows/terraform-ci.yml) runs format,
validate, the dev tests and the `iam`, `cloudfront`, `rds-postgres`, `s3`
and `security-groups` module tests on every relevant pull request. On
`main` it also runs a read-only `terraform plan` through a dedicated OIDC
role.

## Documentation

| Document | Contents |
|---|---|
| [System architecture](docs/architecture/system-architecture.md) | Components, request paths, public and private boundaries |
| [Delivery pipeline](docs/architecture/delivery-pipeline.md) | Commit to running task, plan guards, rollback |
| [dev-api.md](docs/deployment/dev-api.md) | API service, releases, monitoring, security boundaries, known limitations |
| [dev-database-init.md](docs/deployment/dev-database-init.md) | DB-init task, roles, migrations |
| [dev-database-secrets.md](docs/deployment/dev-database-secrets.md) | Database credentials and rotation |
| [dev-cognito.md](docs/deployment/dev-cognito.md) | User pool, app client, token validation |
| [dev-register-user.md](docs/deployment/dev-register-user.md) | Registering a Cognito user in the database |
| [media-bucket-access.md](docs/security/media-bucket-access.md) | Bucket layout, access model, lifecycle |
| [local-postgres.md](docs/deployment/local-postgres.md) | Local Kind cluster with PostgreSQL (development only, not AWS) |

## Known limitations

- **HTTP only:** the API has no custom domain or certificate, so tokens
  travel unencrypted between clients and the ALB.
- **CloudFront TLS:** the default certificate still accepts TLS 1.0 and 1.1.
- **Browser playback:** signed cookies only reach CloudFront when the API
  and CloudFront share a parent domain, which needs a custom domain.
- **No access logging** for S3 or CloudFront.
- **Old upload versions are kept** indefinitely in dev, and nothing cleans
  up orphaned objects under `uploads/`. There is no processing pipeline from
  `uploads/` to `media/` yet.
- **Rollback limits:** a release that adds migrations can't be rolled back
  to an older API image.
- **Dev only:** single-AZ database, one API task, and no required-reviewer
  approval on the `dev-deploy` environment.
