# Interview demo script

A 10–15 minute walkthrough of media-ops-platform for a DevOps / Cloud
Engineer or Senior Backend Engineer interview. Spoken lines are in plain
text. **Screen** lines are what to show. Notes marked **Be accurate** keep
the claims within what the repository supports.

| # | Section | Time |
|---|---|---|
| 1 | Introduction | 1 min |
| 2 | Architecture | 2–3 min |
| 3 | CI/CD and release flow | 2–3 min |
| 4 | Security | 2 min |
| 5 | Operations and reliability | 2 min |
| 6 | Trade-offs and future improvements | 1–2 min |
| 7 | Closing | 30 s |

**Before the call**, open these tabs:
- [README.md](../../README.md);
- [system-architecture.md](../architecture/system-architecture.md) and
  [delivery-pipeline.md](../architecture/delivery-pipeline.md), with the
  Mermaid diagrams rendered on GitHub;
- [deploy-api.yml](../../.github/workflows/deploy-api.yml);
- [api.tf](../../infrastructure/terraform/environments/dev/api.tf);
- [dev-api.md](../deployment/dev-api.md);
- [decisions-and-release-evidence.md](../engineering/decisions-and-release-evidence.md).

Show code and docs only. Don't open the AWS console, Terraform state or
`release.auto.tfvars` live.

---

## 1. Introduction (≈1 min)

**Screen:** README, top section.

> Thanks for the time. I'll walk you through Media Ops Platform, a project
> I built to practise end-to-end infrastructure and delivery engineering on
> AWS.
>
> The application is media-api, a Go backend for private video playback.
> The problem it solves is simple: only authorized users should be able to
> watch a given video, but the video bytes shouldn't flow through the API.
> So the API authenticates the user, checks they're allowed to see that
> video, and hands out short-lived CloudFront signed cookies. The player then
> streams straight from CloudFront, which reads a private S3 bucket.
>
> This repository is the platform side: Terraform for the AWS environment,
> the GitHub Actions that publish and deploy the backend, and the runbooks.
> The stack is Go, ECS Fargate, an Application Load Balancer, RDS
> PostgreSQL, S3, CloudFront, Cognito, Terraform and GitHub Actions.
>
> One thing up front: this is a **dev** environment. It's deployed and
> working, but I'll be clear about what's not production-ready.

**Transition:**
> Let me start with how the pieces fit together.

## 2. Architecture (≈2–3 min)

**Screen:** system-architecture.md diagram.

> Everything runs in one AWS region, `eu-central-1`. The network, load
> balancer, ECS, database, bucket, CloudFront, Cognito and the alarm are
> defined in Terraform under `environments/dev`, built from my own modules.
> A few things sit outside that on purpose: some IAM policies and the
> permissions boundaries are administrator-managed, and the alarm's email
> subscription is set up by hand. The ECR repository is also managed outside
> this Terraform; the publishing workflow pushes the API image to it.
>
> Requests come in through an internet-facing ALB on port 80 and go to an
> ECS Fargate service running the Go API, one task on port 8080. The API
> talks to RDS PostgreSQL 18, which sits in private subnets and isn't
> publicly accessible.
>
> For identity I use Cognito. Users sign in to the user pool and send an
> access token to the API. The API only *verifies* tokens; it never issues
> them.
>
> For media, there's a private, versioned S3 bucket with two prefixes:
> `uploads/` for what clients upload, and `media/` for what gets served.
> CloudFront can read only `media/*`, through Origin Access Control, and
> every request needs valid signed cookies. Uploads go directly to S3
> through presigned PUT URLs, so neither direction streams video through
> the API.
>
> I chose cookies rather than signed URLs because an HLS video is hundreds
> of objects. One wildcard policy per video covers all of them without
> rewriting playlists.

**Screen:** README, "Local development only" paragraph.

> You'll also see Kubernetes manifests in the repo. Those are for **local
> development only**: a Kind cluster with PostgreSQL and a migration job.
> Nothing on AWS runs on Kubernetes. I'll explain that choice at the end.

**Be accurate:** there is no NAT gateway, so tasks sit in public subnets
with public IPs and accept inbound traffic only from the ALB security group.
If asked, say that directly rather than describing the tasks as "private".

**Transition:**
> So that's what runs. The more interesting part is how a backend change
> gets there safely.

## 3. CI/CD and release flow (≈2–3 min)

**Screen:** delivery-pipeline.md diagram.

> There are two repositories. media-api owns the Go code and its CI: lint
> and staticcheck, tests with the race detector against PostgreSQL, a
> coverage gate, govulncheck and gosec. When a push to `main` passes, a
> `notify-infra` job sends a `repository_dispatch` to this repo with the
> exact commit SHA.
>
> Here, `publish-api.yml` validates that it's a full 40-character SHA,
> checks out exactly that commit, verifies `HEAD`, builds the image, and
> pushes it to ECR tagged with the full SHA. It won't overwrite an existing
> tag. Then it reads the digest back from ECR and outputs the image URI as
> `media-api@sha256:…`.
>
> Releases are recorded by digest, never by tag. A commit to `main` puts
> that digest in `release.auto.tfvars`, which is the single record of what
> dev should run. Terraform variable validation rejects any image that
> isn't a digest-pinned private ECR reference.

**Screen:** deploy-api.yml, scrolled to the phases and plan guards.

> Deployment is a manual workflow, and every job checks it's running from
> `main`. It authenticates to AWS with GitHub OIDC, so there are no stored
> AWS keys.
>
> It runs in two phases. Phase one plans with the API image held at its
> currently deployed value, so the only thing that can change is the DB-init
> task definition. A Python plan guard reads the plan JSON and fails if
> anything else changes. Then it runs the DB-init task, which creates roles,
> runs migrations and applies grants. Phase two only runs if all three
> containers exit zero. It updates the API task definition and service,
> under the same kind of guard.
>
> Finally it verifies the rollout: the service is stable, there's one
> primary deployment on the new revision with rollout state COMPLETED, and
> `/healthz` and `/readyz` both return 200.
>
> On rollback: ECS has the deployment circuit breaker, so a rollout that
> never gets healthy rolls back automatically, and the workflow reports that
> as a failure. But there's no automatic rollback across a migration. The
> API refuses to start against a schema newer than it knows, so those cases
> are fixed forward. There's an explicit `api_rollback` input for an API-only
> rollback, but that's an operator assertion that no migrations were added,
> not a schema check.

**Be accurate:**
- The release example in [dev-api.md](../deployment/dev-api.md#example-successful-release)
  documents one successful release: commit `5733b2f`, task definitions
  `media-api-db-init:2` and `media-api:2`, 1/1 tasks, health endpoints 200.
  It's a documented outcome. The Actions run logs aren't in the repository.
- media-api's `main.yml` has its own `publish-ecr` job, disabled. Images are
  published by this repository's `publish-api.yml`.
- Copying the digest into `release.auto.tfvars` is a manual commit.

**Transition:**
> A lot of that pipeline is really about security, so let me pull those
> threads together.

## 4. Security (≈2 min)

**Screen:** api.tf, the two IAM roles. Then the Security boundaries table in
dev-api.md.

> First, there are no long-lived AWS credentials in CI. The publish, plan
> and deploy workflows are each configured to assume a role through OIDC,
> and the repo stores no AWS keys. The publish role is defined in this repo.
> Its trust is pinned to this repository's `main` branch, and it can push
> only to the `media-api` ECR repository. The deploy and plan roles, and
> their trust policies, are administrator-managed outside the repo. So for
> those I can show you the workflow side, but I haven't independently
> audited the trust policies. Third-party actions are pinned by commit SHA.
>
> Second, the ECS task has two separate roles. The execution role is what
> ECS itself uses: pulling the image, writing logs, and injecting the
> database URL. The task role is what my Go code gets: presigning uploads
> under `uploads/*` and reading the CloudFront signing key, and nothing else.
> Terraform attaches a permissions boundary to each role. The boundaries
> themselves are managed by an administrator outside the repo. The intent
> is that editing Terraform alone can't widen either role, but I haven't
> independently verified the boundary contents, so that's the design rather
> than a confirmed restriction. The DB-init and register-user tasks have
> their own roles, so the API never touches the master or migrator
> credentials.
>
> Third, data access. The bucket blocks all public access and requires TLS,
> and CloudFront can read only `media/*`. RDS accepts connections only from
> the task security group. Database passwords are written to Secrets Manager
> with write-only arguments, so they never land in Terraform state.
>
> Fourth, authentication. The API checks the token signature against the
> Cognito JWKS, the issuer, `token_use = access` and the `client_id`. A valid
> token isn't enough on its own: the user must also be registered in the
> database. A forbidden video returns the same 404 as a missing one, so IDs
> can't be enumerated.
>
> The honest limitation: the ALB is HTTP only, because there's no custom
> domain or certificate yet. Tokens travel unencrypted to the load balancer,
> so I only use test accounts.

**Be accurate:** the deploy and plan roles' policies, the permissions
boundaries and the `dev-deploy` environment settings are managed outside
the repository and weren't independently verified for this project's docs.
Describe them as the intended design, not as audited fact.

**Transition:**
> Security is half of it. The other half is knowing when something's broken
> and how to fix it.

## 5. Operations and reliability (≈2 min)

**Screen:** dev-api.md, Monitoring section and "When the alarm fires".

> The API has two endpoints. `/healthz` means the process is up, and the ALB
> target group and the container health check both use it. `/readyz` means
> dependencies are ready, like the database and the JWKS. If the JWKS is
> unreachable, readiness fails and every token is rejected, so the service
> fails closed.
>
> Logs go to a CloudWatch log group with 14-day retention. There's one
> CloudWatch alarm: if the ALB has no healthy API target for two
> consecutive minutes, it notifies an SNS topic with an email subscription.
>
> Migrations never run at API startup. They're a separate ECS task that
> connects as a migrator role, and the API's database role has only table
> grants, so the running service can't change the schema.
>
> Terraform state is in S3 with native locking. The deploy workflow and the
> CI plan share a GitHub concurrency group, so they never run at the same
> time.
>
> Here's a concrete failure. Say a new release can't load the CloudFront
> signing key. The app fails at startup, so the new task never becomes
> healthy. The circuit breaker rolls the service back to the previous
> revision, which is still registered because I keep old task-definition
> revisions with `skip_destroy`. The workflow fails its verification step.
> To investigate, I check the ECS service events, then the stopped task's
> reason and exit code, then target health on the ALB, then the API log
> group. In this case the logs show the key error directly. If the migration
> had already run, I'd fix forward with a new image rather than roll back.

**Be accurate:**
- The SNS email subscription is created manually, not by Terraform.
- The alarm notifies on entering ALARM only; there's no recovery message.
- The failure scenario follows the documented runbook and startup
  behavior. Don't present it as an incident that actually happened.

**Transition:**
> Let me finish with the decisions I'd defend, and what I'd change.

## 6. Trade-offs and future improvements (≈1–2 min)

**Screen:** decisions-and-release-evidence.md, section 4.

> Why ECS Fargate and not EKS? The workload is one stateless HTTP service
> plus two run-to-completion jobs. ECS gives me rolling deploys, a circuit
> breaker, secret injection and per-task IAM roles, all in the same
> Terraform. EKS would add a control plane, an ingress controller and
> pod-identity wiring, without a workload that needs them. The cost is that
> local development uses Kind, so I can't rehearse the AWS release path
> locally.
>
> I also skipped NAT to keep dev cheap. That's why tasks have public IPs,
> locked down by security groups.
>
> Before anything like production, I'd want:
> - a custom domain with HTTPS, which also unlocks browser cookie playback
>   and a stricter CloudFront TLS policy;
> - Multi-AZ RDS, more than one task, and autoscaling;
> - access logging for S3 and CloudFront;
> - more alarms than the single healthy-host one;
> - a required-reviewer gate on deployment.
>
> On the product side, there's no processing pipeline from `uploads/` to
> `media/` yet, so old upload versions and abandoned uploads aren't cleaned
> up.

**Be accurate:** whether `dev-deploy` has a required reviewer depends on
GitHub settings. [dev-api.md](../deployment/dev-api.md#releasing-a-new-image)
documents it as having none, which wasn't independently verified. Say
"there's no approval step in the workflow itself".

**Transition:**
> That's the full picture. Let me wrap up.

## 7. Closing (≈30 s)

> To sum up: media-ops-platform takes a Go service from a tested commit to
> a running ECS task with an exact image digest, OIDC instead of stored
> keys, migrations sequenced before the API rollout, and plan guards that
> stop a deployment from changing anything unexpected. And I've tried to be
> explicit about what's verified and what's still dev-grade.
>
> I'm happy to go deeper anywhere. The plan guards, the IAM split and the
> migration strategy are probably the most interesting parts. Where would
> you like to start?

---

## Likely follow-up questions

| Question | Short answer | Where to point |
|---|---|---|
| How do you know a deploy didn't change something unexpected? | Each phase's plan JSON is checked against an allowlist of resources, actions and attributes | [delivery-pipeline.md: Plan guards](../architecture/delivery-pipeline.md#plan-guards) |
| What if DB init fails? | Phase 2 never runs; the API keeps its previous image; fix forward | [dev-api.md: Failure and recovery](../deployment/dev-api.md#failure-and-recovery) |
| How is the database bootstrapped? | One-off three-container task: create roles, migrate, grant | [dev-database-init.md](../deployment/dev-database-init.md) |
| What's tested? | Offline `terraform test` suites with mocked providers for the dev environment and five modules, in CI | [terraform-ci.yml](../../.github/workflows/terraform-ci.yml) |
| What's verified vs assumed? | Repo-checked, documented outcome, or unverified external config | [decisions-and-release-evidence.md: Evidence](../engineering/decisions-and-release-evidence.md#evidence) |
