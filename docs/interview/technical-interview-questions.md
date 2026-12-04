# Technical interview questions

About 30 questions an interviewer might ask a senior backend engineer about
media-ops-platform, with model answers to say aloud, a likely follow-up,
and the evidence to point to. They test reasoning and trade-offs rather
than AWS definitions.

Related:
- [Demo script](demo-script.md)
- [Architecture explanations](architecture-explanations.md)
- [Live demo checklist](live-demo-checklist.md)
- [Decisions and release evidence](../engineering/decisions-and-release-evidence.md)

**Status words used in the answers:**

| Word | Meaning |
|---|---|
| **Deployed** | Defined in this repository and documented as running in dev |
| **Backend** | media-api behavior, from its own docs |
| **External** | Managed outside this repository and not independently verified |
| **Not built** | Future work |

---

## 1. System architecture and request flow

### Q1. Why doesn't video go through the API?

**Answer.** The API's job is deciding who may do what, not moving bytes.
- **Uploads:** the client gets a presigned PUT to S3.
- **Playback:** the client gets CloudFront signed cookies.

That keeps a 256-CPU, 512-MiB Fargate task small and cheap, and it puts
large transfers on services built for them. The cost is that authorization
becomes credential issuance. Each credential has to be narrow and
short-lived: a single object key for uploads, and a single media path for
playback.

**Follow-up:** What stops a client from using a credential for something
else?

**Evidence:** [system-architecture.md](../architecture/system-architecture.md);
[api.tf](../../infrastructure/terraform/environments/dev/api.tf) (task role:
`uploads/*` only).

### Q2. A user has a valid Cognito token but gets nothing. Why?

**Answer.** Authentication and authorization are separate.
- **The token** proves identity: signature, issuer, `token_use = access`,
  `client_id`.
- **The `users` table**, keyed by the Cognito `sub`, decides whether the
  user exists for media-api. If they aren't registered, `/v1/me` reports
  `registered: false` and media access is denied.

Registration is a deliberate step, done with the `media-api-register-user`
ECS task. It inserts new users only and never changes an existing row.

**Follow-up:** Why not create the user row automatically on first login?

**Evidence:** [dev-cognito.md](../deployment/dev-cognito.md#register-the-user-in-the-media-api-database),
[dev-register-user.md](../deployment/dev-register-user.md).

### Q3. Walk me through what happens between `POST /playback-session` and the first video segment.

**Answer.**
1. **Authorize.** The API verifies the token, checks that the user is
   registered and enabled, and checks ownership or an active grant. The
   media must be `ready`.
2. **Sign.** It builds a custom policy for `https://<cloudfront>/media/{id}/*`,
   signs it with the private key it read from Secrets Manager at startup,
   and returns `Set-Cookie` headers scoped to `/media/{id}/`.
3. **Fetch.** The player requests the playlist from CloudFront with those
   cookies. CloudFront validates them against its trusted key group and
   fetches from S3 through Origin Access Control.

**Be honest:** nothing in the platform produces `ready` media today,
because there's no processing pipeline. I can't claim upload-to-playback
works end to end.

**Follow-up:** How does playback continue after the cookies expire?

**Evidence:** media-api `docs/API.md` (playback-session);
[modules/cloudfront](../../infrastructure/terraform/modules/cloudfront).

### Q4. Why two repositories instead of a monorepo?

**Answer.** They have different owners, risks and credentials.
- **media-api:** the code, migrations and tests. Its CI needs no AWS access.
- **This repo:** the infrastructure, plus the only workflows that hold AWS
  roles.

Splitting them keeps AWS credentials out of the application repo. The cost
is coordination: a `repository_dispatch` carrying the exact commit SHA links
them, and the `roles.sql` grants are copied here and have to be kept in
sync manually.

**Follow-up:** How do you make sure the image you deploy is the commit that
passed CI?

**Evidence:** [delivery-pipeline.md](../architecture/delivery-pipeline.md);
[dev-database-init.md: roles.sql copy](../deployment/dev-database-init.md#rolessql-copy).

## 2. AWS networking and infrastructure

### Q5. Your Fargate tasks are in public subnets with public IPs. Defend that.

**Answer.**
- **Why:** it's a cost trade-off. There's no NAT gateway, so a task needs a
  public IP to reach ECR, Secrets Manager, CloudWatch Logs, S3 and Cognito.
- **Protection:** inbound comes from the security group, not the subnet. The
  `private_app` group accepts only port 8080 from the ALB's `public_edge`
  group, so the public IP accepts no direct traffic.
- **What I give up:** egress is open on 443 to the internet, and defense in
  depth relies on a single control.

For production I'd move tasks to private subnets behind a NAT gateway or VPC
endpoints.

**Follow-up:** Which VPC endpoints would you need to drop NAT entirely?

**Evidence:** [modules/security-groups](../../infrastructure/terraform/modules/security-groups);
[dev-api.md: Network](../deployment/dev-api.md#network).

### Q6. How does a request reach the database, and what blocks everything else?

**Answer.** There are three security groups, each allowing only the tier in
front of it:
- `public_edge` allows 80 from anywhere.
- `private_app` allows 8080 from `public_edge`.
- `internal_services` allows 5432 from `private_app`.

RDS is in private subnets with `publicly_accessible = false`. The app
connects with `sslmode=require` as `media_api_app`, which has only table
grants. Nothing outside the VPC can reach RDS, and there's no bastion host.
The documented operational route in is a one-off ECS task, such as DB-init
or register-user.

**Follow-up:** How would you run an ad-hoc SQL query in an incident?

**Evidence:** [database.tf](../../infrastructure/terraform/environments/dev/database.tf);
[system-architecture.md](../architecture/system-architecture.md#public-and-private-boundaries).

### Q7. What happens during a rolling deployment with only one task?

**Answer.** The service uses a minimum of 100% and a maximum of 200%, so ECS
starts the new task before stopping the old one.
1. **New task:** the ECS service ignores ALB health-check results for its
   first 60 seconds (`health_check_grace_period_seconds`). Separately, the
   ALB target group checks `/healthz` every 15 seconds.
2. **Old task:** it drains, with a 30-second deregistration delay and a
   30-second stop timeout, which is above the app's 20-second shutdown drain.
3. **Failure:** if the new task never becomes healthy, the circuit breaker
   rolls the service back.

With one task there's no capacity headroom outside a deployment. That's
fine for dev.

**Follow-up:** Why is the stop timeout longer than the app's drain time?

**Evidence:** [api-service.tf](../../infrastructure/terraform/environments/dev/api-service.tf);
[dev-api.md](../deployment/dev-api.md#service-and-load-balancer).

### Q8. Why does the ALB health check use `/healthz` and not `/readyz`?

**Answer.**
- `/healthz` means the process is alive and checks no dependencies.
- `/readyz` checks two things: that JWKS keys are loaded, and that the
  database is reachable. The database check is a connectivity ping, not a
  schema check. It also reports a `signing_key` entry, but that always
  passes. The key is validated at startup, and if that fails the app
  doesn't start at all.

If the ALB used `/readyz`, a Cognito or database blip would mark every task
unhealthy. ECS would then replace healthy processes in a loop and turn a
dependency outage into a restart storm. With one target, the API fails
closed on its own (tokens are rejected), and the deploy workflow checks both
endpoints after a rollout.

**Follow-up:** With more tasks, would you change that?

**Evidence:** media-api `docs/API.md` (`/healthz`, `/readyz`);
[dev-api.md](../deployment/dev-api.md#service-and-load-balancer).

## 3. S3 uploads, object versioning and CloudFront playback

### Q9. How is a presigned upload constrained?

**Answer.** The server derives the key from the media ID, so the client never
sends a key, a bucket or metadata. The signature covers:
- the key;
- `Content-Type`, from an allowlist of `video/mp4`, `video/quicktime` and
  `video/webm`;
- the exact `Content-Length`;
- the expected bucket owner.

The URL lasts 15 minutes by default. It's still a bearer credential until it
expires, so the client mustn't log or share it. IAM limits the task role to
`PutObject` and `GetObject` on `uploads/*`, with `s3:ResourceAccount`
pinned.

**Follow-up:** Why sign the bucket owner?

**Evidence:** media-api `docs/API.md` (Upload ticket);
[media-bucket-access.md](../security/media-bucket-access.md).

### Q10. Scenario: the client's upload fails halfway, or `complete` returns 409. What now?

**Answer.**
- **`upload_incomplete`:** usually there's nothing to verify yet, so the
  client uploads, then retries `complete`. It's also returned when S3
  denies access to the object, which can point to a misconfiguration.
- **`upload_mismatch`:** the stored size or type differs from what was
  declared, or S3 reported no ETag or no version ID. The client uploads the
  declared file again.
- **HeadObject timeout:** that returns `503`, not 409, and the client
  retries later.
- **Expired ticket:** the client calls `upload-url` for a fresh one while the
  media is still `pending_upload`.
- **Stale upload:** if the latest ticket expired more than the grace period
  ago (12 hours by default), `PendingUploadCleaner` marks it `failed` with
  `upload_expired`, and the client starts over.

The cleaner only updates the database. It deletes nothing in S3.

**Follow-up:** So what cleans up the orphaned objects?

**Evidence:** media-api `docs/API.md` (Uploads);
[media-bucket-access.md: Not implemented yet](../security/media-bucket-access.md#not-implemented-yet).

### Q11. Why is versioning on but noncurrent-version expiry off?

**Answer.** `complete` calls HeadObject on the **current** object version
and records its version ID and ETag.
- **Re-PUT before `complete`:** the newer version is current, so that's
  the one verified and recorded.
- **Re-PUT after `complete`:** it creates a newer current version, but the
  verified version ID and ETag stay recorded, and that version becomes
  noncurrent.

Future processing must read the recorded version. That's a design
requirement, not implemented behavior, because there's no processing
pipeline yet.

Expiring noncurrent versions is only safe after the maximum processing
delay, and processing doesn't exist yet. The risks aren't symmetric:
- **Expire too early:** a user's upload is lost permanently.
- **Expire too late:** it costs storage.

So it's set to `null` until that delay is defined.

**Follow-up:** What number would you pick once processing exists?

**Evidence:** [media-bucket-access.md: Why source-version retention stays disabled](../security/media-bucket-access.md#why-source-version-retention-stays-disabled);
[main.tf](../../infrastructure/terraform/environments/dev/main.tf) (`uploads_noncurrent_version_expiration_days = null`).

### Q12. Signed cookies versus signed URLs: why cookies, and what does it cost you?

**Answer.**
- **Why cookies:** HLS is many objects. One wildcard custom policy per video
  covers the playlists and every segment without rewriting URLs. The
  cookies are `HttpOnly`, `Secure` and path-scoped to `/media/{id}/`, so
  two videos don't clash.
- **The cost:** a browser only sends them to CloudFront when the API and
  CloudFront share a parent domain. Dev has no custom domain, so cookie
  playback works with clients that attach the cookies explicitly, not in a
  browser.

**Follow-up:** What would you change to make browser playback work?

**Evidence:** media-api `docs/CLOUDFRONT_SIGNING.md`;
[dev-api.md: Known limitations](../deployment/dev-api.md#known-limitations-dev).

## 4. Authentication, authorization and security

### Q13. How does the API validate a Cognito token?

**Answer.**
- **Signature:** checked against the pool's JWKS.
- **Algorithm:** from an allowlist (RS256 by default). HS* and `none` are
  never accepted.
- **Claims:** the issuer, `token_use = access` and `client_id` equal to the
  app client ID (`JWT_AUDIENCE_CLAIM=client_id`), plus expiry. ID tokens
  are rejected.

Identity comes only from `sub`, never from query strings or cookies. The API
only verifies tokens and never issues them, so it holds no user credentials.

**Follow-up:** Why access tokens rather than ID tokens?

**Evidence:** [api.tf](../../infrastructure/terraform/environments/dev/api.tf)
(`JWT_*`); [dev-cognito.md: media-api configuration](../deployment/dev-cognito.md#media-api-configuration).

### Q14. Scenario: Cognito's JWKS endpoint is unavailable. What happens?

**Answer.**
- **At startup:** the process still starts with no keys, tokens are
  rejected, and `/readyz` returns 503. It recovers without a restart: a
  background refresh runs hourly by default, and a token with an unknown
  `kid` triggers a rate-limited refresh, at most once a minute.
- **After keys are loaded:** if Cognito becomes unreachable, failed
  refreshes don't clear the cached keys, so existing keys keep working. An
  unknown `kid` is rejected only after its refresh fails or the key still
  isn't there.

The ALB checks `/healthz`, so the task isn't replaced for a dependency
outage. It fails closed rather than open.

**Follow-up:** How would you alert on that, given the only alarm is
healthy-host count?

**Evidence:** media-api `docs/ARCHITECTURE.md` (fail-fast startup and
fail-closed runtime); [monitoring.tf](../../infrastructure/terraform/environments/dev/monitoring.tf).

### Q15. Why separate execution and task roles? Isn't one role simpler?

**Answer.** They're used by different principals.
- **Execution role:** used by the ECS agent before the app runs. It pulls
  the image, writes logs, and reads the `db-app` secret to inject
  `DATABASE_URL`.
- **Task role:** what the Go code gets. Presigned uploads on `uploads/*` and
  the CloudFront key secret, nothing else.

With one role, application code could read anything the agent needs. The
master and migrator secrets belong to the DB-init and register-user roles
and are out of reach for both API roles.

**Follow-up:** The app still gets `DATABASE_URL`. So what's actually gained?

**Evidence:** [api.tf](../../infrastructure/terraform/environments/dev/api.tf);
[dev-api.md: Permissions](../deployment/dev-api.md#permissions).

### Q16. What do the permissions boundaries protect against, and how sure are you they work?

**Answer.**
- **In Terraform:** a boundary ARN attached to each ECS role.
- **External:** the boundary policies themselves, created by an
  administrator before the roles.

The intent is that someone who can edit this Terraform still can't widen a
role beyond the boundary. I haven't independently verified the boundary
contents for these docs, so I'd present that as the design, not an audited
guarantee.

**Follow-up:** What's the operational cost of boundaries?

**Evidence:** [api.tf](../../infrastructure/terraform/environments/dev/api.tf)
(`permissions_boundary`); [dev-api.md: Permissions boundaries](../deployment/dev-api.md#permissions-boundaries).

### Q17. How do you keep database passwords out of Terraform state?

**Answer.**
- **Generation:** `ephemeral "random_password"`, so the passwords are never
  stored.
- **Storage:** written to Secrets Manager with `secret_string_wo`, a
  write-only argument. Terraform sends them only when
  `db_credentials_version` changes or the secret version is created.
- **In PostgreSQL:** the DB-init task sets them with psql `\password`,
  hashed client-side to SCRAM-SHA-256.
- **RDS master:** RDS manages the master password.

**The catch:** a create or replace writes a new password, so DB-init must be
re-run afterwards, or the app can't log in.

**Follow-up:** Walk me through rotating the app password.

**Evidence:** [database.tf](../../infrastructure/terraform/environments/dev/database.tf);
[dev-database-secrets.md](../deployment/dev-database-secrets.md#rotation-checklist).

## 5. Terraform and infrastructure as code

### Q18. How do you test Terraform without AWS credentials?

**Answer.** With `terraform test` and mocked providers.
- **Dev environment tests:** the API task definition, the service, image
  validation, DB-init commands and boundary, register-user, and Cognito.
- **Module tests:** `iam`, `cloudfront`, `rds-postgres`, `s3` and
  `security-groups`.

CI runs format, validate and these tests on every relevant pull request.
They catch configuration regressions, like a wider IAM action or a lifecycle
rule touching `media/`. They don't prove the AWS API accepts the
configuration; the AWS-backed plan and the deploy do that.

**Follow-up:** Give an example of a bug these tests wouldn't catch.

**Evidence:** [environments/dev/tests](../../infrastructure/terraform/environments/dev/tests);
[terraform-ci.yml](../../.github/workflows/terraform-ci.yml).

### Q19. How is state protected from concurrent writers?

**Answer.** Two layers:
- **Terraform:** an S3 backend with `use_lockfile`, S3-native locking with
  no DynamoDB table.
- **GitHub:** the deploy job and the Terraform CI plan job share the
  concurrency group `terraform-dev-state`, so they never overlap.

The deploy also uses `-lock-timeout=10m`, so a brief lock waits instead of
failing.

**Follow-up:** What if someone runs `terraform apply` from a laptop during a
deploy?

**Evidence:** [backend.tf](../../infrastructure/terraform/environments/dev/backend.tf);
[deploy-api.yml](../../.github/workflows/deploy-api.yml).

### Q20. Why are some things deliberately not in Terraform?

**Answer.** These sit outside this Terraform:
- **Administrator-managed:** the permissions boundaries, and the deploy and
  plan roles' policies. Keeping them there separates "who can change
  infrastructure" from "how far that infrastructure can reach".
- **Manual:** the SNS email subscription, because email subscriptions need a
  human to confirm them.
- **Referenced only:** the ECR repository.

The cost is drift risk and manual steps. All of them are documented, and
they're listed as external and unverified in the evidence document.

**Follow-up:** How would you bring the ECR repository under Terraform
without recreating it?

**Evidence:** [decisions-and-release-evidence.md](../engineering/decisions-and-release-evidence.md#terraform-with-remote-locked-state).

### Q21. Why `skip_destroy` on the API task definition?

**Answer.** Each release replaces the task-definition resource. Without
`skip_destroy`, Terraform would deregister the old revision, which is
exactly the revision the circuit breaker needs to roll back to. With it,
superseded revisions stay ACTIVE.

The trade-off is that old revisions pile up, and `terraform destroy` won't
clean them up. They have to be cleaned up deliberately.

**Follow-up:** How would you decide which old revisions to remove?

**Evidence:** [api.tf](../../infrastructure/terraform/environments/dev/api.tf)
(`skip_destroy = true`); [dev-api.md: Failure and recovery](../deployment/dev-api.md#failure-and-recovery).

## 6. CI/CD, OIDC and release safety

### Q22. How do you guarantee the deployed image is the commit that passed CI?

**Answer.**
1. **Exact SHA:** media-api dispatches the tested commit's SHA after its
   checks pass.
2. **Exact build:** `publish-api.yml` accepts only a 40-character SHA,
   checks out that commit, verifies `HEAD`, and tags the image with the
   full SHA. It won't overwrite an existing tag.
3. **Digest from ECR:** the digest is read back from the registry.
4. **Deploy by digest:** the deployment references
   `media-api@sha256:…`. Variable validation rejects anything that isn't a
   digest-pinned private ECR reference.

**Follow-up:** Does your ECR repository enforce tag immutability?
*(Honest answer: the repository is managed outside this Terraform, so I
haven't verified that setting. The workflow avoids overwrites itself.)*

**Evidence:** [publish-api.yml](../../.github/workflows/publish-api.yml);
[variables.tf](../../infrastructure/terraform/environments/dev/variables.tf).

### Q23. How does OIDC replace stored AWS keys, and what's actually verified?

**Answer.** The workflows request `id-token: write`. GitHub then issues a
short-lived token that AWS STS exchanges for role credentials.
- **Defined in this repo:** the publish role. Its trust is pinned to this
  repository's `main` branch using GitHub's immutable owner and repository
  IDs, and it can push only to the `media-api` ECR repository.
- **External, not verified here:** the deploy and plan roles' trust and
  permission policies.

`verify_oidc_only` prints the token's `sub` and `aud` claims without calling
AWS, to debug trust mismatches.

**Follow-up:** Why pin by numeric IDs rather than names?

**Evidence:** [modules/github-ecr-publisher](../../infrastructure/terraform/modules/github-ecr-publisher);
[deploy-api.yml](../../.github/workflows/deploy-api.yml).

### Q24. What do the plan guards check, and why not just apply?

**Answer.** Each phase saves its plan, converts it to JSON, and fails unless
it changes exactly what that phase allows:
- **Phase 1:** only the DB-init task-definition replacement.
- **Phase 2:** only the API task-definition replacement and the service
  update.

In both phases the image is the only attribute that may change, and roles,
CPU, memory and network mode must be unchanged. That stops a release from
quietly carrying unrelated drift or an unreviewed infrastructure change.
The plan files are never uploaded and are deleted at the end of the job.

**Follow-up:** What happens after a circuit-breaker rollback, when the next
plan proposes only a service update?

**Evidence:** [delivery-pipeline.md: Plan guards](../architecture/delivery-pipeline.md#plan-guards);
[deploy-api.yml](../../.github/workflows/deploy-api.yml).

### Q25. Scenario: DB-init fails during a release.

**Answer.** Phase 2 never runs, so the API keeps its previous image. Read
the `db-init/*` log streams for the failing container (`create-roles`,
`migrate` or `grant-privileges`) and fix forward with a new image.

If the waiter timed out instead, the task may still be running. Inspect it
and all three exit codes before retrying. A blind rerun would start a second
task that runs at the same time.

A DB-init failure isn't an API startup failure. If `migrate` applied some
migrations before failing, the running API tasks keep serving, because the
schema check runs only when a new API process starts. But a new task on the
currently deployed (older) image would refuse to start against migrations
it doesn't know.

**Follow-up:** If `migrate` partly succeeded, is the API now broken?

**Evidence:** [dev-api.md: Failure and recovery](../deployment/dev-api.md#failure-and-recovery);
[dev-database-init.md: Failures](../deployment/dev-database-init.md#failures).

### Q26. Who can trigger a deploy to dev? Is there an approval gate?

**Answer.** The deploy workflow is `workflow_dispatch` only, and every job
checks it runs on `main`. It defines no approval step itself. Any required
reviewer would come from the `dev-deploy` GitHub environment, which is
external. The runbook documents it as `main`-only with no required
reviewers, but I haven't independently verified those settings.

For production I'd require a reviewer, and probably separate the person
recording the digest from the person approving the deploy.

**Follow-up:** Would you automate the digest commit?

**Evidence:** [deploy-api.yml](../../.github/workflows/deploy-api.yml);
[dev-api.md: Releasing a new image](../deployment/dev-api.md#releasing-a-new-image).

## 7. Monitoring, reliability and troubleshooting

### Q27. Scenario: the healthy-hosts alarm fires. What do you do?

**Answer.** Follow the runbook, in order:
1. **ECS service events:** failed starts, unhealthy targets, a
   circuit-breaker rollback.
2. **The stopped task:** its stop reason and exit code.
3. **ALB target health:** the health status and reason code.
4. **The API log group:** startup errors such as a missing CloudFront key
   or an unmigrated database.
5. **The endpoints:** `/healthz`, then `/readyz`.
6. **The last deploy run.**

The goal is to tell "it never started" apart from "it started but is
failing checks".

**Follow-up:** The task starts and immediately exits. What are the two most
likely causes here?

**Evidence:** [dev-api.md: Monitoring](../deployment/dev-api.md#monitoring);
[monitoring.tf](../../infrastructure/terraform/environments/dev/monitoring.tf).

### Q28. Scenario: a rollout fails after migrations ran. How do you roll back?

**Answer.** Not automatically. Each new API process checks the schema when
it starts. It refuses to start if:
- migrations are pending;
- an applied migration is unknown to that image;
- a migration's checksum differs.

Tasks that are already running keep serving after a migration. But the
circuit breaker rolls back by starting new tasks on the previous revision,
and an older image may refuse to start against the migrated schema. That
can block the rollback, so the fix is forward, with a new image.

`api_rollback=true` exists only for API-only rollbacks where no migrations
were added. It's an operator assertion, not a schema check.

**Follow-up:** How would you make migrations backward-compatible so rollback
becomes possible?

**Evidence:** [delivery-pipeline.md: Rollback behavior](../architecture/delivery-pipeline.md#rollback-behavior);
[dev-api.md: API-only rollback](../deployment/dev-api.md#api-only-rollback).

### Q29. What's missing from monitoring, and what would you add first?

**Answer.** There's one alarm: `HealthyHostCount` below 1 for two
one-minute periods, notifying on ALARM only, through a manually confirmed
email subscription. Missing data is treated as not breaching. That catches
"the API is down" and little else.

I'd add these first:
- an ALB 5xx rate alarm;
- `/readyz`-based or log-metric alarms for dependency failures such as JWKS;
- RDS CPU and storage alarms;
- access logging.

Per-IP rate limits currently see the ALB's address, because
`APP_TRUSTED_PROXIES` isn't set.

**Follow-up:** Why `notBreaching` for missing data?

**Evidence:** [monitoring.tf](../../infrastructure/terraform/environments/dev/monitoring.tf);
[dev-api.md: Known limitations](../deployment/dev-api.md#known-limitations-dev).

## 8. Trade-offs, limitations and future improvements

### Q30. Why ECS Fargate rather than EKS, when you clearly know Kubernetes?

**Answer.** The workload is one stateless service and two run-to-completion
jobs. ECS gives me rolling deploys, a circuit breaker, Secrets Manager
injection and per-task IAM, all in the same Terraform, with no control
plane, ingress controller or pod-identity wiring to run. Kubernetes is used
locally with Kind, for a realistic stack with PostgreSQL and a migration
Job.

The cost is two orchestration models, and the AWS release path can't be
rehearsed locally. I'd revisit that if there were many services or a
platform team already running EKS.

**Follow-up:** What would make you switch?

**Evidence:** [decisions-and-release-evidence.md](../engineering/decisions-and-release-evidence.md#ecs-fargate-not-kubernetes-on-aws);
[local-postgres.md](../deployment/local-postgres.md).

### Q31. What would you change before calling this production?

**Answer.**
- **Transport:** HTTPS on a custom domain. That also fixes browser cookie
  playback and the CloudFront TLS minimum.
- **Availability:** Multi-AZ RDS, at least two tasks with autoscaling, and
  tasks moved to private subnets.
- **Visibility:** access logs, more alarms, and `APP_TRUSTED_PROXIES` set.
- **Release control:** a required approval before deploy.
- **Product:** a processing pipeline from `uploads/` to `media/`, orphan
  cleanup, and browser CORS.

Today uploads stay `uploaded` and never reach `ready`. That's a missing
product step, not a hidden bug.

**Follow-up:** Which of those would you do first, and why?

**Evidence:** [decisions-and-release-evidence.md: Known limitations](../engineering/decisions-and-release-evidence.md#4-known-limitations-and-future-improvements).

---

## Questions I should ask the interviewer

1. How do services get from a merged commit to production here? Who
   approves a release, and how do you roll back a release that includes a
   database migration?
2. Who's on call for the services this team owns, and what does a typical
   incident review look like?
3. How are IAM permissions for CI/CD and workloads reviewed? Is there a
   central platform team, or does each team own its roles?
4. What reliability targets do you hold services to, and which signals do
   you actually alert on?
5. Where is infrastructure as code today: which parts are fully managed,
   and which still involve manual or console changes?
