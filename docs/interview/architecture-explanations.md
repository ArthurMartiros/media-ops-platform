# Architecture explanations

Prepared answers for technical follow-up questions about media-ops-platform
and media-api. Each topic has a **30-second answer** and a **deeper answer**
(1–2 minutes). The [demo script](demo-script.md) is the guided walkthrough;
this document is for when the interviewer starts digging.

**Evidence labels** used below (same tiers as
[decisions-and-release-evidence.md](../engineering/decisions-and-release-evidence.md#evidence)):

| Label | Meaning |
|---|---|
| **In repo** | Defined in Terraform, workflows or scripts in this repository |
| **Documented** | A deployment outcome recorded in the docs, not re-verifiable from the repository |
| **Backend** | media-api behavior, from its own docs (`docs/API.md`, `docs/ARCHITECTURE.md`, `docs/CONFIGURATION.md`) |
| **External** | Managed outside this repository; not independently verified |

---

## 1. System architecture

### 30 seconds

> A Go API on ECS Fargate behind an ALB, with PostgreSQL on RDS. Cognito
> issues the tokens, and the API only verifies them. Media lives in a
> private S3 bucket. The API never streams video: it hands out presigned
> S3 URLs for uploads and CloudFront signed cookies for playback, so the
> bytes go straight between the client and AWS.

### Deeper

Responsibilities are split so each component has one job:

| Component | Responsibility |
|---|---|
| Cognito user pool `media-ops-platform-dev` | Sign-in and access-token issuance. Admin-created users only, no self sign-up |
| ALB `media-ops-platform-dev-api` | Public HTTP entry point; health checks `/healthz` |
| ECS service `media-api` | Token verification, authorization, metadata, upload tickets, playback sessions |
| RDS PostgreSQL 18 | Users, media, grants, upload state |
| S3 bucket | `uploads/` for client uploads, `media/` for served media |
| CloudFront | Serves `media/*` to holders of valid signed cookies |
| One-off ECS tasks | `media-api-db-init` (roles, migrations, grants) and `media-api-register-user` |

The key design point is that **authorization is centralized but data
transfer isn't**. Every decision goes through the API and the database, and
every byte goes through S3 or CloudFront under a short-lived, narrowly
scoped credential the API issued.

The `users` table, keyed by the Cognito `sub`, is the authorization source.
A valid token for an unregistered user authenticates but gets nothing.

**Labels:** In repo (infrastructure). Backend (authorization rules).

```mermaid
sequenceDiagram
    autonumber
    participant C as Client
    participant CG as Cognito
    participant API as media-api (ECS)
    participant DB as PostgreSQL
    participant S3 as S3 (uploads/, media/)
    participant CF as CloudFront

    C->>CG: Sign in
    CG-->>C: Access token
    Note over C,S3: Upload
    C->>API: POST /v1/media (Bearer token)
    API->>DB: Create media (pending_upload)
    API-->>C: Presigned PUT for uploads/{id}/…
    C->>S3: PUT file (direct)
    C->>API: POST /v1/media/{id}/complete
    API->>S3: HeadObject (size, type, version)
    API->>DB: pending_upload → uploaded
    Note over C,CF: Playback (media must be ready)
    C->>API: POST /v1/media/{id}/playback-session
    API->>DB: Owner or active grant?
    API-->>C: Set-Cookie: CloudFront-* (path /media/{id}/)
    C->>CF: GET media/{id}/master.m3u8 + cookies
    CF->>S3: GetObject via OAC (media/* only)
    CF-->>C: Media
```

## 2. Upload flow

### 30 seconds

> The client asks the API to create a media item and gets back a presigned
> PUT URL for one object under `uploads/`. It uploads straight to S3, then
> calls `complete`, and the API checks the stored object with one
> `HeadObject` before marking it uploaded. The client never chooses the
> key, and the signature pins the content type, the length and the bucket
> owner.

### Deeper

1. **Create.** `POST /v1/media` requires a registered, enabled user and
   declares `contentType` (an allowlist of `video/mp4`, `video/quicktime`
   and `video/webm`) and the exact `sizeBytes`. The media starts in
   `pending_upload`.
2. **Ticket.** The API derives the key from the media ID and presigns a
   single `PUT`. The signature covers the key, `Content-Type`,
   `Content-Length` and the expected bucket owner. The ticket lasts 15
   minutes by default (`S3_UPLOAD_URL_TTL_SECONDS`, not overridden in
   [api.tf](../../infrastructure/terraform/environments/dev/api.tf)).
3. **Verify.** On `complete`, one `HeadObject` checks size and type against
   the declaration and requires a version ID. The verified version ID and
   ETag are recorded. A later PUT through a still-valid ticket creates a
   newer object version, but the verified version is kept (noncurrent
   versions aren't expired) and is the one a future processing step must
   read.
4. **Abandoned uploads.** A background cleaner marks stale pending uploads
   `failed` (`upload_expired`). It updates the database only and deletes
   nothing from S3.

**Storage controls** (In repo):
- **Task role access:** the task role has only `s3:PutObject` and
  `s3:GetObject` on `uploads/*`, with `s3:ResourceAccount` pinned.
- **Bucket settings:** versioning, public access block, `BucketOwnerEnforced`,
  SSE-S3, and a bucket policy that denies non-TLS requests.
- **Lifecycle:** a rule aborts incomplete multipart uploads after 1 day.
  Noncurrent upload versions are deliberately not expired until processing
  defines its maximum delay
  ([media-bucket-access.md](../security/media-bucket-access.md#why-source-version-retention-stays-disabled)).

**Be precise:**
- **Browser uploads:** `upload_cors_allowed_origins` is empty in dev, so
  there's no CORS configuration and browser uploads won't work yet.
  Non-browser clients can upload.
- **No processing yet:** nothing moves objects from `uploads/` to `media/`.
  An uploaded video stays `uploaded` and isn't playable.

## 3. Playback flow

### 30 seconds

> The client asks the API for a playback session. If the caller owns the
> video or has an active grant and the video is ready, the API sets
> CloudFront signed cookies whose policy covers only
> `media/{id}/*`. The player then fetches the playlist and segments from
> CloudFront, which validates the cookies and reads the private bucket
> through Origin Access Control.

### Deeper

- **Authorization.** `POST /v1/media/{id}/playback-session` is re-authorized
  on every call. For a well-formed media ID, a missing video and a
  forbidden one both return `404`, so IDs can't be probed. A malformed
  media ID returns `400`. `409` means the caller can see the video but it
  isn't `ready`.
- **Policy.** It's a custom policy with a wildcard resource built on the
  server from a validated media ID. The client can't supply the resource;
  any body field is rejected. It's signed with SHA-256 by default.
- **Cookies.** `HttpOnly`, `Secure`, `SameSite=Lax`, with the path scoped
  to `/media/{id}/`, so two videos don't overwrite each other's cookies.
  Their lifetime is 300 s by default (`CLOUDFRONT_POLICY_TTL_SECONDS`, not
  overridden in dev). Nothing renews them automatically: to keep playing,
  the client calls the endpoint again to get a new playback session.
- **Delivery.** CloudFront checks the cookies against its trusted key group,
  redirects viewers to HTTPS, and reads S3 through OAC. The bucket policy
  allows `s3:GetObject` on `media/*` only, for this distribution only.
- **Key handling.** The signing private key is in Secrets Manager. The API
  reads it at startup with its task role, and a missing or invalid key
  stops startup.

**Why cookies, not signed URLs:** an HLS video is a master playlist,
variant playlists and many segments. A single wildcard cookie policy covers
them all without rewriting every URL inside the playlists.

**Be precise:** browsers only send the cookies to CloudFront when the API
and CloudFront share a parent domain, which needs a custom domain. Dev
doesn't have one, so signed-cookie playback works with clients that attach
the cookies explicitly (for example curl), not in a browser. And since
there's no processing pipeline, `media/` content isn't produced by the
platform today.

## 4. Infrastructure and networking

### 30 seconds

> One VPC, `10.20.0.0/16`, across two AZs with public and private subnets
> and no NAT gateway. The ALB and the Fargate tasks are in the public
> subnets, and RDS is in the private ones. Security groups chain: the
> internet reaches the ALB, the ALB reaches the tasks on 8080, and the tasks
> reach RDS on 5432. Nothing else is open inbound.

### Deeper

| Layer | Configuration (In repo) |
|---|---|
| Network | [modules/networking](../../infrastructure/terraform/modules/networking): 2 public + 2 private subnets, internet gateway, no NAT |
| Security groups | [modules/security-groups](../../infrastructure/terraform/modules/security-groups): `public_edge` (80 from anywhere, 8080 out to tasks), `private_app` (8080 from `public_edge` only; egress 443 to the internet; 5432 to RDS), `internal_services` (RDS, 5432 from tasks) |
| ALB | Internet-facing, HTTP :80, drops invalid header fields; target group `ip` type, health check `/healthz` |
| ECS | Cluster `media-ops-platform-dev`; service `media-api`, 1 task, 256 CPU / 512 MiB, Fargate 1.4.0; rolling 100%/200%, circuit breaker with rollback, 60 s health-check grace |
| RDS | PostgreSQL 18, single-AZ, private subnets, not publicly accessible, storage encrypted, master password managed by RDS |
| S3 / CloudFront | Private versioned bucket; CloudFront with OAC, trusted key group, `redirect-to-https`, `PriceClass_100` |
| Cognito | User pool and public app client `media-api-dev` (no secret), `USER_SRP_AUTH` / `USER_PASSWORD_AUTH` / refresh flows, optional TOTP MFA |
| State | S3 backend with `use_lockfile` and encryption |

**Why the tasks are in public subnets:** with no NAT, a task needs a public
IP to reach ECR, Secrets Manager, CloudWatch Logs, S3 and the Cognito JWKS.
Exposure is controlled by the `private_app` security group, which accepts
only the ALB, not by subnet placement.

**Container hardening** (In repo): read-only root filesystem, all Linux
capabilities dropped, runs as the image's non-root user, ECS Exec disabled.

## 5. CI/CD

### 30 seconds

> media-api's CI runs on every push to `main`. When it passes, it dispatches
> the exact SHA to this repo. Here, a workflow builds that commit and pushes
> it to ECR, then outputs the digest. A commit records the digest in
> `release.auto.tfvars`. A manual deploy workflow, authenticating through
> OIDC, migrates the database in phase 1, rolls the API in phase 2, and
> verifies the rollout and health endpoints. Plan guards stop either phase
> from changing anything unexpected.

### Deeper

| Stage | What happens | Label |
|---|---|---|
| Backend CI | media-api `checks.yml`: gofmt, `go mod tidy` check, vet, staticcheck, race-detector tests with PostgreSQL integration, coverage gate, govulncheck, gosec | Backend |
| Dispatch | `notify-infra` sends `repository_dispatch` `backend-updated` with `client_payload.sha` | Backend |
| Publish | [publish-api.yml](../../.github/workflows/publish-api.yml): validates a 40-character SHA, checks out with `persist-credentials: false`, verifies `HEAD`, builds `linux/amd64`, tags with the full SHA, skips the push if the tag exists, reads the digest from ECR, outputs `image_digest` and `image_uri` | In repo |
| Record | Manual commit to `main` setting `db_init_image` and `api_image` in `release.auto.tfvars`; validation requires digest-pinned private ECR references | In repo |
| Deploy | [deploy-api.yml](../../.github/workflows/deploy-api.yml): `workflow_dispatch` only, `main` check on every job, `dev-deploy` environment, concurrency group `terraform-dev-state` | In repo |
| Phase 1 | Plan with `api_image` held at the deployed value, guard, apply, then [run-db-init.sh](../../infrastructure/scripts/run-db-init.sh). All three containers must exit 0 | In repo |
| Phase 2 | Plan, guard (only the API task-definition replacement and the service update), apply | In repo |
| Verify | `services-stable`, one PRIMARY deployment on the new revision with `rolloutState` `COMPLETED`, running = desired, `/healthz` and `/readyz` return 200 | In repo |
| Example release | Commit `5733b2f` → `media-api-db-init:2`, `media-api:2`, 1/1 running, health 200 | Documented |

**OIDC:** the workflows request `id-token: write` and assume roles from
GitHub variables. The publish role, its trust (pinned to this repo's
`main` branch by immutable owner and repository IDs) and its ECR-push-only
policy are in Terraform. The deploy and plan roles' trust and permission
policies are **External**. `verify_oidc_only` prints the token's `sub` and
`aud` claims without calling AWS, to debug trust mismatches.

**Plan guards:** each phase saves its plan, converts it to JSON on the
runner, and checks it against an allowlist. Each phase may make only its
expected resource actions, the container image is the only attribute that
may differ, and roles, CPU, memory and network mode must be unchanged. In
`deploy-api.yml`, plan files are never uploaded and are deleted at the end
of the job.

**Drift check:** before phase 1, the workflow compares the registered API
task definition's image with the `api_image` output in state, and stops on
a mismatch.

## 6. Security

### 30 seconds

> The trust boundaries are the ALB, CloudFront and the presigned S3 URL;
> everything else is private or reachable only from the tier in front of it.
> Credentials are short-lived throughout: OIDC in CI, task roles in ECS,
> five-minute cookies and fifteen-minute upload tickets by default. Each ECS
> workload has separate execution and task roles. Terraform attaches
> permissions boundaries to them, though the boundary contents are managed
> outside the repo.

### Deeper

**Trust boundaries**

| Boundary | Who crosses it | Control |
|---|---|---|
| ALB → API | Any internet client | Bearer access token verified per request (JWKS signature, issuer, `token_use = access`, `client_id`), then the database registration check |
| Client → S3 | Holder of an upload ticket | Signature over key, type, length and bucket owner; expires |
| Client → CloudFront | Holder of signed cookies | Custom policy scoped to `media/{id}/*`; expires |
| CloudFront → S3 | The distribution only | OAC, bucket policy with `AWS:SourceArn`, `media/*` only |
| API → RDS | Task security group only | `media_api_app` role with table grants only, `sslmode=require` |

**Roles (In repo)**

| Role | Has | Deliberately lacks |
|---|---|---|
| API execution | Image pull from `media-api`, log writes, the `db-app` secret (to inject `DATABASE_URL`) | The CloudFront key, any S3 access |
| API task | `PutObject` / `GetObject` on `uploads/*`, the CloudFront private-key secret | `media/*`, the master and migrator secrets, KMS |
| DB-init / register-user | Their own execution roles and secrets | Anything the API uses |

Role trust is `ecs-tasks.amazonaws.com` with `aws:SourceAccount` and
`aws:SourceArn` conditions. In the API and DB-init execution roles, the
one wildcard resource is `ecr:GetAuthorizationToken`, which has no
resource-level scoping. The GitHub publish role uses the same wildcard
for the same reason.

**Permissions boundaries:** Terraform attaches one to each role (In repo).
The boundary policies are created by an administrator before the roles
(External). The intended effect is that a Terraform-only change can't
widen a role. That depends on the boundary contents, which weren't
independently verified.

**Secrets:**
- **Generation and storage:** database passwords are ephemeral random
  values, written to Secrets Manager with write-only arguments, so they
  never appear in plans or state.
- **In PostgreSQL:** DB-init sets them as SCRAM-SHA-256 hashes, computed
  client-side.
- **In ECS:** `DATABASE_URL` is injected by the ECS agent. The CloudFront
  key is fetched by the app itself.
- **RDS master:** RDS manages the master password.

**Network restrictions:**
- **Inbound:** security groups chain each tier to the one in front of it.
- **RDS:** not publicly accessible.
- **S3:** non-TLS requests denied.
- **CloudFront:** redirects viewers to HTTPS.

**Be precise:** the ALB listener is HTTP, so tokens cross the internet
unencrypted between client and ALB. Use test accounts only. There's also no
WAF, and no S3 or CloudFront access logging.

## 7. Trade-offs and limitations

### 30 seconds

> ECS over EKS because the workload is one service and two jobs, with
> nothing that needs Kubernetes. No NAT, to save dev cost, which is why
> tasks have public IPs behind strict security groups. Kubernetes is used
> locally with Kind only. The main gaps are HTTP-only, a single AZ and task,
> one alarm, and no processing pipeline yet.

### Deeper

| Decision | Benefit | Cost |
|---|---|---|
| ECS Fargate, not EKS | Rolling deploys, circuit breaker, secret injection and per-task roles with no cluster to run; all in the same Terraform | No local rehearsal of the AWS path; less portable |
| Kubernetes (Kind) for local only | Realistic local stack with PostgreSQL and a migration Job ([local-postgres.md](../deployment/local-postgres.md)) | Two orchestration models to keep in sync |
| No NAT; tasks in public subnets | Lower dev cost; simpler routing | Public IPs and unrestricted HTTPS egress; inbound protection relies on security groups |
| Migrations as a separate task | API holds no DDL rights; no rolling-deploy races | No rollback across migrations; DB-init on every deploy |
| Manual deploy, manual digest record | Explicit, reviewable releases | Slower; a person must act twice per release |

**Known operational gaps** (from [dev-api.md](../deployment/dev-api.md#known-limitations-dev)
and the [decisions document](../engineering/decisions-and-release-evidence.md#4-known-limitations-and-future-improvements)):
- **Availability:** HTTP only, single-AZ RDS, one task, no autoscaling.
- **Alerting:** one alarm (no healthy ALB target), on entering ALARM only,
  through a manually created email subscription.
- **Client IPs:** `APP_TRUSTED_PROXIES` isn't set, so per-IP rate limits
  see the ALB's address.
- **Storage:** no S3 or CloudFront access logs, noncurrent upload versions
  kept indefinitely, and no cleanup of orphaned uploads.
- **Pipeline:** no processing from `uploads/` to `media/`, and no browser
  CORS.
- **Release gate:** no approval step in the deploy workflow. Any reviewer
  gate would come from the `dev-deploy` environment settings (External).
- **CI plan:** the AWS-backed plan runs on pushes to `main` and manual
  runs, never on pull requests.

## 8. Likely follow-up questions

**Is this production-ready?**
No. It's a deployed dev environment. Before production I'd want HTTPS on a
custom domain, Multi-AZ RDS, more than one task with autoscaling, access
logging, more alarms, and a required approval before deploy.

**What happens if two deploys run at once?**
They can't overlap. The deploy job and the CI plan share the concurrency
group `terraform-dev-state`, and Terraform state uses S3 locking as a second
layer.

**Why not run migrations on API startup?**
With several tasks starting at once, they'd race, and the API would need
DDL privileges. As a separate task, the migrator role owns the schema and
the API role only has table grants. media-api refuses to start against a
schema it doesn't match.

**How would you roll back a bad release?**
- **Without a migration:** the circuit breaker already rolls back if the
  new tasks never become healthy. For a healthy-but-wrong release, I'd run
  the workflow with `api_rollback` and an older digest. That's an operator
  assertion that no migrations were added since that image.
- **With a migration:** fix forward. Older images won't start against the
  newer schema.

**Why are the tasks in public subnets? Isn't that insecure?**
It's a cost trade-off: there's no NAT. The `private_app` security group
accepts 8080 from the ALB security group only, so the public IP accepts no
direct traffic. For production I'd move tasks to private subnets with a NAT
gateway or VPC endpoints.

**Can someone reuse an upload URL to replace a verified file?**
They can PUT again while the ticket is valid. But `complete` records the
verified version ID, and processing is meant to read exactly that version.
That's also why noncurrent versions aren't expired yet.

**Could a user get cookies for someone else's video?**
The resource is derived on the server from a validated media ID, and the
request body can't contain a resource. Authorization is checked against
ownership or an active grant on every call. For a well-formed media ID, a
forbidden request gets the same `404` as a missing one; a malformed ID
gets `400`.

**What if Cognito's JWKS is unreachable?**
If the JWKS can't be fetched at startup, the process still starts, every
token is rejected and `/readyz` returns `503`. If Cognito becomes
unreachable later, the cached keys keep working until a key rotation;
unknown `kid`s are rejected. The ALB checks `/healthz`, so the task isn't
replaced for a dependency outage.

**How do you know the deploy role is least-privilege?**
I can show the workflow configuration and the permissions it needs. The
role's policy and trust are administrator-managed outside the repo, and I
haven't independently audited them for this project, so I'd describe them
as intended design.

**What did you verify end to end?**
- **Documented:** a release in [dev-api.md](../deployment/dev-api.md#example-successful-release).
- **In repo:** the offline `terraform test` suites run in CI.
- **Not verified for these docs:** live AWS state, the GitHub environment
  settings, and the externally managed IAM policies. The breakdown is in
  the [evidence section](../engineering/decisions-and-release-evidence.md#evidence).
