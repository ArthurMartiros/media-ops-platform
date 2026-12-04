# Engineering decisions and release evidence

Why the `dev` environment is built the way it is, what each choice costs,
and what evidence exists that releases work. For the components themselves,
see the [README](../../README.md),
[system architecture](../architecture/system-architecture.md) and
[delivery pipeline](../architecture/delivery-pipeline.md).

Scope: the `dev` environment in `eu-central-1`, the only one deployed. There
is no production environment.

## 1. Architecture decisions

### ECS Fargate, not Kubernetes, on AWS

**Decision.** media-api runs as one ECS Fargate service behind an ALB
([api-service.tf](../../infrastructure/terraform/environments/dev/api-service.tf)).
Database initialization and user registration are one-off Fargate tasks
([ecs.tf](../../infrastructure/terraform/environments/dev/ecs.tf),
[register-user.tf](../../infrastructure/terraform/environments/dev/register-user.tf)).

**Why.** The workload is one stateless HTTP service and two run-to-completion
jobs. ECS covers that with rolling deployments, a deployment circuit breaker,
secret injection from Secrets Manager and per-task IAM roles, all managed
in the same Terraform as the rest of the account. An EKS cluster would add a
control plane, node or Fargate profiles, an ingress controller and
IAM-to-ServiceAccount wiring to operate, without a workload that needs them.

**Trade-off.** The Kubernetes manifests are kept for **local development
only**: [infrastructure/kubernetes/](../../infrastructure/kubernetes/) runs
media-api and PostgreSQL in a Kind cluster
([local-postgres.md](../deployment/local-postgres.md)). Local and AWS
therefore use different orchestration, and the AWS release path can't be
rehearsed locally.

### Terraform with remote, locked state

**Decision.** All `dev` resources are in
[environments/dev](../../infrastructure/terraform/environments/dev), built
from reusable modules
([modules/](../../infrastructure/terraform/modules/)). State is in an
encrypted S3 backend with S3-native locking (`use_lockfile`,
[backend.tf](../../infrastructure/terraform/environments/dev/backend.tf)).

**Why.**
- **Shared state:** CI plans, the deploy workflow and operators all work
  from the same state.
- **Serialized writers:** locking and the shared GitHub Actions concurrency
  group `terraform-dev-state` keep CI plans and deploys from overlapping.
- **Offline tests:** module and environment behavior is checked with
  `terraform test` against mocked providers, so CI needs no AWS credentials
  for that
  ([environments/dev/tests](../../infrastructure/terraform/environments/dev/tests)).

**Trade-offs.**
- Some prerequisites are deliberately outside Terraform. These include the
  IAM permissions boundaries, the deploy and plan roles' policies, and the
  SNS email subscription. Changing them is a manual administrator step.
- The ECR repository `media-api` is referenced by ARN but not managed in
  this configuration.

### Private S3, CloudFront delivery and signed cookies

**Decision.** Media lives in a private, versioned bucket
([modules/s3](../../infrastructure/terraform/modules/s3)). CloudFront reads
only `media/*` through Origin Access Control and requires signed cookies
([modules/cloudfront](../../infrastructure/terraform/modules/cloudfront)).
The API authorizes each request and issues custom-policy signed cookies
scoped to one media path. Uploads go straight to `uploads/` through
presigned single `PUT`s.

**Why.**
- **Video bytes bypass the API.** Neither playback nor upload streams
  through the Fargate task, which stays small (256 CPU / 512 MiB).
- **Cookies rather than signed URLs.** An HLS video is many objects. One
  wildcard custom policy per video covers them all without rewriting
  playlists (see media-api's `docs/CLOUDFRONT_SIGNING.md`).
- **Separate prefixes.** Distinct upload and serving prefixes keep
  client-written objects away from what CloudFront serves
  ([media-bucket-access.md](../security/media-bucket-access.md)).

**Trade-offs.**
- **Browser playback needs a custom domain.** Browsers send the cookies to
  CloudFront only when the API and CloudFront share a parent domain, which
  dev doesn't have yet.
- **The signing key is a startup dependency.** If the CloudFront private
  key can't be read from Secrets Manager, the API refuses to start.

### Cognito for identity, PostgreSQL for application data

**Decision.**
- **Cognito** ([cognito.tf](../../infrastructure/terraform/environments/dev/cognito.tf),
  [dev-cognito.md](../deployment/dev-cognito.md)) issues access tokens.
  media-api only verifies them, against the JWKS, the issuer, `token_use`
  and `client_id`.
- **RDS PostgreSQL 18** ([database.tf](../../infrastructure/terraform/environments/dev/database.tf))
  holds users, media and grants.

**Why.**
- **No credential storage in the API.** The API never stores passwords or
  mints tokens, so it has no credential database to protect. Self sign-up is
  off, and administrators create users.
- **Authorization stays in the database.** A valid token isn't enough: the
  user must also be registered in the `users` table, keyed by the Cognito
  `sub` ([dev-register-user.md](../deployment/dev-register-user.md)).
  Ownership and grants are relational data with transactional status
  transitions, which suits PostgreSQL.
- **Credentials never reach state.** Database passwords are generated as
  ephemeral values and written to Secrets Manager with write-only arguments.
  The RDS master password is managed by RDS itself.

**Trade-offs.**
- **Two registries.** A new user is created in Cognito and then registered
  in the database, so onboarding takes two steps.
- **Pool replacement is a migration.** Replacing the Cognito pool changes
  every `sub`, so it has to be handled as a data migration, and deletion
  protection is on.

### GitHub Actions OIDC, not long-lived AWS keys

**Decision.**
- **Short-lived credentials only.** Publishing, planning and deploying each
  assume a dedicated IAM role through GitHub OIDC. The repository stores no
  AWS access keys.
- **Publish role.** It's defined in Terraform
  ([modules/github-ecr-publisher](../../infrastructure/terraform/modules/github-ecr-publisher)).
  Its trust is pinned to this repository's `main` branch, using GitHub's
  immutable owner and repository IDs, and it can push only to the
  `media-api` ECR repository.
- **Deploy and plan roles.** They are created and maintained by an
  administrator outside this repository. The workflows only reference their
  ARNs through GitHub variables. `deploy-api.yml` requests the deploy role
  from the `dev-deploy` environment. The plan job in `terraform-ci.yml` runs
  only `terraform plan`.

**Why.**
- **Nothing durable to leak or rotate.** Each run gets credentials that
  expire with it.
- **One role per workflow.** The intent is that each role can do only its
  workflow's job.
  - **Defined in this repository:** the publish role's trust and its
    ECR-push-only policy.
  - **Managed externally, not verified here:** the deploy and plan roles'
    trust and permission policies. Whether the plan role is actually unable
    to apply depends on that policy. `terraform-ci.yml` runs
    `terraform plan` only. The separate `deploy-api.yml` workflow performs
    the deployment apply.
- **Pinned third-party actions.** They're referenced by commit SHA, so a
  moved tag can't change the code that receives those credentials.

**Trade-off.** The trust subjects have to match GitHub's claim format
exactly. `deploy-api.yml` has a `verify_oidc_only` mode that prints the
claims without making AWS calls, so a mismatch can be diagnosed without a
deployment.

## 2. Security and operational trade-offs

### Network exposure

| Layer | Exposure | Why |
|---|---|---|
| ALB | Internet, HTTP :80 | Only public entry point for the API |
| ECS task | Public subnet with a public IP; inbound 8080 from the ALB security group only | No NAT gateway, so tasks reach ECR, Secrets Manager, Logs, S3 and Cognito over the internet gateway |
| RDS | Private subnets, not publicly accessible; 5432 from the task security group only | Database is never reachable from the internet |

**Trade-off.** Skipping NAT keeps dev cost down. In exchange, tasks have
public IPs and unrestricted HTTPS egress. Inbound security-group rules, not
network placement, keep them unreachable. Rules:
[modules/security-groups](../../infrastructure/terraform/modules/security-groups).

### Separate execution and task roles

| Role | Used by | Can |
|---|---|---|
| Execution | ECS agent | Pull the image, write logs, inject `DATABASE_URL` from the app's database secret |
| Task | media-api process | Presign and verify uploads under `uploads/*`, read the CloudFront signing key |

**Why.**
- **Code can't reach the agent's permissions.** Application code can't use
  what ECS needs to start the container, such as reading the app database
  secret through the AWS API or pulling images.
- **Boundaries are separate from Terraform.** Both roles have
  administrator-managed permissions boundaries, so a change to the Terraform
  inline policies alone can't widen them.

DB-init and register-user have their own roles, so the API roles never
touch the master or migrator secrets. Details:
[dev-api.md: Permissions](../deployment/dev-api.md#permissions).

### Digest-pinned releases

**Decision.** Every container image is pinned by `@sha256:` digest.
Variable validation in
[variables.tf](../../infrastructure/terraform/environments/dev/variables.tf)
enforces the registry for each one:

| Variable | Used by | Registry required by validation |
|---|---|---|
| `api_image` | API service container ([api.tf](../../infrastructure/terraform/environments/dev/api.tf)) | Private ECR (`<account>.dkr.ecr.<region>.amazonaws.com/<repository>@sha256:…`) |
| `db_init_image` | DB-init `migrate` container ([ecs.tf](../../infrastructure/terraform/environments/dev/ecs.tf)) | Private ECR, same pattern |
| `db_init_postgres_image` | DB-init `create-roles` and `grant-privileges` containers, and the register-user task ([register-user.tf](../../infrastructure/terraform/environments/dev/register-user.tf)) | ECR Public (`public.ecr.aws/…@sha256:…`), a PostgreSQL client image set as a variable default |

- **The rules don't force one registry.** Validation fixes the registry
  type, not a specific account, region or repository. The release process
  sets `api_image` and `db_init_image` to the same `image_uri` from the
  publish job. The deploy workflow refuses a release that changes
  `db_init_image` without moving `api_image` to the same value, except in
  an explicit `api_rollback` run.
- **One recorded source.** The two media-api images are set only in
  [release.auto.tfvars](../../infrastructure/terraform/environments/dev/release.auto.tfvars).
  The PostgreSQL client image is changed in `variables.tf`, not through a
  release.

**Why.**
- **Tags can move; digests can't.** A tag can be repointed. A digest makes
  the deployed bytes exact.
- **The record is reviewable.** Git history of one file answers "what runs
  in dev".

**Trade-off.** Recording a release is a manual commit: someone copies the
publish job's `image_uri` output into the file.

### Database migrations as a separate deployment task

**Decision.** Migrations run in a one-off `media-api-db-init` task, never at
API startup.
- **Three containers:** `create-roles`, `migrate` and `grant-privileges`,
  in order, each gated on the previous one's success
  ([dev-database-init.md](../deployment/dev-database-init.md)).
- **Separate database roles:** `migrate` connects as `media_api_migrator`,
  the schema owner. The API connects as `media_api_app`, which has only the
  grants from [roles.sql](../../infrastructure/terraform/environments/dev/db-init/roles.sql).

**Why.**
- **No DDL rights in the API.** The running service never holds
  schema-change privileges.
- **No migration races.** Rolling deploys can't race each other on
  migrations.
- **Schema check at startup.** media-api refuses to start against a schema
  that is behind, or ahead of, its own version. A bad combination therefore
  fails loudly instead of serving errors.

**Trade-offs.**
- **No automatic rollback across a migration.** Once phase 1 has migrated
  the database, older images refuse to start, so failures are fixed forward.
- **DB-init runs on every deploy.** It's idempotent, which makes this safe,
  but it adds time to each release.
- **Timeouts can leave a task running.** If the wait times out, the task
  may still be running, and a blind retry would start a second, concurrent
  one. The runbook says to inspect the task first.

### Current dev-environment limitations

These are accepted for dev and listed in [Known limitations](#4-known-limitations-and-future-improvements):
- HTTP only;
- single-AZ RDS (`multi_az = false`);
- one API task;
- no autoscaling;
- no approval step in the deploy workflow itself, so any reviewer gate
  depends on the `dev-deploy` environment settings in GitHub;
- a single CloudWatch alarm.

## 3. Release process and evidence

### Flow

```
media-api: push to main → CI checks → notify-infra (repository_dispatch, exact SHA)
media-ops-platform:
  publish-api.yml → build that SHA, tag = full SHA, output image_uri (…@sha256:…)
  commit to main  → release.auto.tfvars (db_init_image = api_image = image_uri)
  deploy-api.yml  → manual, main only, OIDC
                    phase 1: DB-init task definition → run-db-init.sh
                    phase 2: API task definition + ECS service
                    verify:  stable, rollout COMPLETED, /healthz and /readyz = 200
```

Diagram and stage guarantees:
[delivery-pipeline.md](../architecture/delivery-pipeline.md).

### Immutable publishing

[publish-api.yml](../../.github/workflows/publish-api.yml):
- **Exact commit.** Accepts only a 40-character SHA, from the dispatch
  payload or a manual input. It checks out that commit without persisted Git
  credentials, verifies `HEAD` equals it, and builds `linux/amd64`.
- **No overwrites.** It tags with the full SHA and skips the push if the tag
  already exists, so a published tag isn't overwritten.
- **Digest from the registry.** It reads the digest back from ECR and
  outputs `image_digest` and `image_uri`. The digest comes from the
  registry, not from the local build.
- **Manual fallback.** [publish-api.sh](../../scripts/publish-api.sh) uses
  the same full-SHA tag and requires a clean backend checkout.

### Deployment

[deploy-api.yml](../../.github/workflows/deploy-api.yml) is
`workflow_dispatch` only, and every job checks it runs on `main`. Each phase
saves its plan and inspects the JSON on the runner.
- **Plan guards.** A phase fails unless the plan changes exactly the
  resources and actions that phase allows: the task-definition replacement,
  plus the service update in phase 2. Only the container image may differ.
  Roles, CPU, memory and network mode must be unchanged, and only the
  expected outputs may change.
- **Drift check.** The workflow stops if the registered API task definition
  doesn't match the `api_image` output in state.
- **Phase ordering.** Phase 1 pins the API image to its deployed value, so
  only DB-init can change. Phase 2 runs only after all three DB-init
  containers exit 0.
- **Revisions kept.** Superseded API task-definition revisions stay ACTIVE
  (`skip_destroy`), so the circuit breaker can roll back to them.

Runbook: [dev-api.md: Releasing a new image](../deployment/dev-api.md#releasing-a-new-image).

### Evidence

Three different kinds of evidence, which shouldn't be confused:

**A. Checked in the repository** (anyone can re-run or inspect it):
- **Offline tests.** `terraform test` suites for the dev environment
  ([tests/](../../infrastructure/terraform/environments/dev/tests): API task
  definition, service, image variables, DB-init, register-user, Cognito) and
  for the `iam`, `cloudfront`, `rds-postgres`, `s3` and `security-groups`
  modules. They run in [terraform-ci.yml](../../.github/workflows/terraform-ci.yml)
  on pull requests that touch Terraform.
- **Static guarantees.** Variable validation rejects images that aren't
  digest-pinned or come from the wrong registry type. The guards and checks
  described above are in the workflow files.
- **Release history.** Commit `5733b2f` changes only `release.auto.tfvars`:
  the dev image digest.

**B. Documented release outcome** (recorded by the operator, not
re-verifiable from the repository). [dev-api.md: Example: successful
release](../deployment/dev-api.md#example-successful-release) records:
- the release of commit `5733b2f`, registering `media-api-db-init:2` and
  `media-api:2`;
- the service at 1 desired / 1 running;
- `/healthz` and `/readyz` returning HTTP 200.

The GitHub Actions run logs that would back this are not in the repository.

**C. Not independently verified for this document.**
- **Live AWS state.** Whether AWS currently matches state, which revision
  is running, and whether the alarm and its SNS email subscription are
  active.
- **GitHub settings.** The `dev-deploy` environment's branch and reviewer
  rules.
- **Externally managed IAM.** The deploy and plan roles' trust and
  permission policies, and the permissions boundaries.
- **Release values.** The current contents of `release.auto.tfvars`. This
  document relies on the variable validation, not on the recorded values.
- **ECR tag immutability.** Whether the `media-api` repository enforces
  immutable tags. The publish workflow avoids overwriting tags, but the
  repository setting isn't in this configuration.

## 4. Known limitations and future improvements

### Limitations of what is implemented

| Area | Limitation | Source |
|---|---|---|
| Transport | API is HTTP only; tokens cross the internet unencrypted to the ALB | [dev-api.md](../deployment/dev-api.md#known-limitations-dev) |
| CloudFront | Default certificate still accepts TLS 1.0/1.1 | same |
| Playback | Browser signed-cookie playback needs a shared custom domain | same |
| Client IPs | `APP_TRUSTED_PROXIES` unset; per-IP rate limits see the ALB address | same |
| Auditing | No S3 server access logs or CloudFront logs | same |
| Storage | Noncurrent `uploads/` versions kept indefinitely; no cleanup of orphaned current objects | [media-bucket-access.md](../security/media-bucket-access.md#not-implemented-yet) |
| Availability | Single-AZ RDS, one API task, no autoscaling | [rds-postgres module](../../infrastructure/terraform/modules/rds-postgres/main.tf), [dev-api.md](../deployment/dev-api.md) |
| Rollback | No rollback across migrations; `api_rollback` is an operator assertion, not a schema check | [dev-api.md](../deployment/dev-api.md#api-only-rollback) |
| Release gate | The workflow defines no approval step. The `main`-only checks are in the workflow; reviewer rules can come only from the external `dev-deploy` environment settings. dev-api.md documents those as `main`-only with no required reviewers (not independently verified) | [deploy-api.yml](../../.github/workflows/deploy-api.yml), [dev-api.md](../deployment/dev-api.md#releasing-a-new-image) |
| Release record | Copying the digest into `release.auto.tfvars` is manual | [README](../../README.md#how-the-two-repositories-work-together) |
| Monitoring | One alarm (no healthy ALB targets), alarm-only notifications, manually managed email subscription | [monitoring.tf](../../infrastructure/terraform/environments/dev/monitoring.tf) |
| CI plan | The AWS-backed `terraform plan` runs on `main` only; pull requests get offline checks | [terraform-ci.yml](../../.github/workflows/terraform-ci.yml) |

### Not implemented

Nothing below exists yet, and none of it is scheduled.
- **Domain and TLS:** HTTPS and a custom domain with an ACM certificate.
  This would also enable browser cookie playback and a stricter CloudFront
  TLS policy.
- **Media pipeline:** a processing pipeline from `uploads/` to `media/`.
  Noncurrent-version expiry under `uploads/` waits on it, because it depends
  on the maximum processing delay.
- **Storage cleanup:** removing orphaned upload sources.
- **CORS:** the browser upload origins (`upload_cors_allowed_origins` is
  empty) and playback CORS on CloudFront.
- **Access logging:** for S3 and CloudFront.
- **Operations:** more alarms beyond healthy-host count, and a
  required-reviewer gate before deployment, if `dev-deploy` doesn't already
  have one (see [Evidence, C](#evidence)).
