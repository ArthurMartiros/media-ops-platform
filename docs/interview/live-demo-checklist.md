# Live demo checklist

For a 10–15 minute live interview demo of the `dev` environment. Pairs with
the [demo script](demo-script.md) (what to say) and
[architecture explanations](architecture-explanations.md) (follow-up
answers).

Everything here is **read-only**. Run commands from the repository root
unless noted.

Commands marked **(repo)** are copied from the repository's workflows or
runbooks. Commands marked **(standard)** are ordinary read-only AWS CLI
calls that aren't used anywhere in the repository. Dry-run those before the
interview.

---

## 1. Before the demo (30–60 min earlier)

### Prerequisites

- [ ] An AWS CLI session for the dev account in `eu-central-1` that has
      read-only access to ECS, ELB, CloudWatch and CloudWatch Logs. Use a
      read-only identity, not one that can deploy. The demo needs no
      Terraform state access.
- [ ] The API URL, cluster name, service name and target group ARN,
      resolved before the interview and recorded securely, for example in
      a password manager. Don't keep them in a file in the repository.
      - **Optional preparation (not a live-demo prerequisite):** resolve them
        with `terraform output -raw api_url`, `ecs_cluster_name`,
        `api_ecs_service_name` and `api_target_group_arn`, from
        `infrastructure/terraform/environments/dev` with an identity that
        can read state.
- [ ] Browser tabs open:
      - the [README](../../README.md);
      - both [architecture diagrams](../architecture/);
      - [deploy-api.yml](../../.github/workflows/deploy-api.yml);
      - [api.tf](../../infrastructure/terraform/environments/dev/api.tf);
      - [dev-api.md](../deployment/dev-api.md);
      - the latest "Deploy media-api to ECS (dev)" run on GitHub Actions.
- [ ] A terminal with a large font and a clean history. Close anything that
      shows credentials, profiles or `release.auto.tfvars`.
- [ ] The fallback material from [section 5](#5-fallback) ready offline.

### Health checks

Set the recorded values in the demo shell **off screen** first. The ARN
contains the account ID, so never echo these variables while sharing.

```bash
export API_URL='<recorded api_url>' CLUSTER='<recorded cluster>' \
       SERVICE='<recorded service>' TG_ARN='<recorded target group ARN>'

curl -sS -o /dev/null -w '%{http_code}\n' "$API_URL/healthz"      # (repo) expect 200
curl -sS "$API_URL/readyz"                                         # expect 200; jwks and repository "ok"

aws ecs describe-services --region eu-central-1 \
  --cluster "$CLUSTER" \
  --services "$SERVICE" \
  --query 'services[0].{running:runningCount,desired:desiredCount,deployments:deployments[].{status:status,rollout:rolloutState,td:taskDefinition}}'
                                                                   # (repo, query added) expect 1/1, one PRIMARY, COMPLETED

aws elbv2 describe-target-health --region eu-central-1 \
  --target-group-arn "$TG_ARN" \
  --query 'TargetHealthDescriptions[].TargetHealth.State'           # (standard) expect ["healthy"]

aws cloudwatch describe-alarms --region eu-central-1 \
  --alarm-names media-ops-platform-dev-api-healthy-hosts \
  --query 'MetricAlarms[0].StateValue'                              # (standard) expect "OK"
```

- [ ] `/healthz` returns 200 and `/readyz` returns 200 with `jwks` (keys
      loaded) and `repository` (database ping) `ok`. The response also
      shows `signing_key`, but that entry always reports `ok`; the key was
      validated at startup, and the app wouldn't be running if it had
      failed.
- [ ] The service shows 1 running of 1 desired, one PRIMARY deployment and
      `rolloutState` `COMPLETED`.
- [ ] The target is `healthy`.
- [ ] The alarm is `OK`. That's the expected healthy state once the alarm
      has evaluated enough metric data. `INSUFFICIENT_DATA` is
      inconclusive, not proof of health: rely on the other checks, and use
      the fallback plan for the alarm step.
- [ ] If any check fails, **don't fix it live**. Switch to the fallback plan
      and say so.

Never run plain `terraform output` without a name: it lists every output,
including the account ID and secret ARNs. Only run `-raw <name>` for the
outputs above.

## 2. Demo sequence

| # | Time | Show | Command / location | Expected result |
|---|---|---|---|---|
| 1 | 1 min | README intro | Browser | Purpose, stack, "dev environment" stated |
| 2 | 2–3 min | System architecture diagram | [system-architecture.md](../architecture/system-architecture.md) | Request paths; Kind is local only |
| 3 | 1 min | Live health | `curl "$API_URL/healthz"` and `curl "$API_URL/readyz"` | 200; `jwks` and `repository` `ok` (`signing_key` is validated at startup, not by `/readyz`) |
| 4 | 30 s | Auth is enforced | `curl -sS -o /dev/null -w '%{http_code}\n' "$API_URL/v1/me"` (no token) | `401` |
| 5 | 2–3 min | Delivery pipeline | [delivery-pipeline.md](../architecture/delivery-pipeline.md), then [deploy-api.yml](../../.github/workflows/deploy-api.yml) phases and plan guards | Two phases, guards, verification step |
| 6 | 1 min | Last successful deploy | GitHub → Actions → "Deploy media-api to ECS (dev)" → latest green run (summary, verify step) | Verify step green (health checks run there); summary lists the task definitions and job status. Its ARNs contain the account ID, so show a cropped screenshot |
| 7 | 1 min | Service state | `aws ecs describe-services …` from the health checks | 1/1, PRIMARY, `COMPLETED` |
| 8 | 2 min | IAM split | [api.tf](../../infrastructure/terraform/environments/dev/api.tf): execution role vs task role policies | Task role: `uploads/*` and the CloudFront key secret only |
| 9 | 1 min | Monitoring | CloudWatch → Alarms → `media-ops-platform-dev-api-healthy-hosts`; log group `/ecs/media-ops-platform-dev/api` | Alarm `OK`; recent startup log lines |
| 10 | 1–2 min | Trade-offs | [decisions-and-release-evidence.md §4](../engineering/decisions-and-release-evidence.md#4-known-limitations-and-future-improvements) | Limitations stated plainly |

**Notes:**
- **Step 4** shows that authentication is enforced without exposing a
  token. Don't sign in with `USER_PASSWORD_AUTH` live: the password is a
  command-line argument, and the response prints tokens
  ([dev-cognito.md](../deployment/dev-cognito.md#cli-testing-user_password_auth)).
- **Step 9:** scan the logs before the interview. Show only lines you've
  already checked contain no user emails or identifiers.

## 3. Evidence worth showing

- **Health:** the `/readyz` JSON with `jwks` and `repository` `ok` (live).
  Explain that `repository` is a connectivity ping, not a schema check, and
  that `signing_key` always reports `ok` because the key is checked at
  startup.
- **Service state:** the `describe-services` output with 1/1, one PRIMARY
  deployment and `COMPLETED` (live).
- **Last deploy:** the GitHub Actions run, with the phase 1 and phase 2
  guard steps, the DB-init step and the verify step all green.
- **Release history:** commit `5733b2f`, which changes only
  `release.auto.tfvars`, shown as a diff stat. Don't open the file's
  contents.
- **Recorded outcome:** the release example in
  [dev-api.md](../deployment/dev-api.md#example-successful-release). Call
  it a documented result.
- **Code evidence:** the variable validation in
  [variables.tf](../../infrastructure/terraform/environments/dev/variables.tf)
  that rejects images without a digest, and the plan guard in
  `deploy-api.yml`.
- **Tests:** the `terraform test` files in
  [environments/dev/tests](../../infrastructure/terraform/environments/dev/tests)
  and the latest green Terraform CI run.

**Pre-capture as screenshots** (with account IDs, ARNs and emails
cropped):
- the green deploy run;
- the ECS service Deployments tab;
- the alarm in `OK`;
- the `/readyz` response.

## 4. Safe boundaries: never live

| Don't | Why |
|---|---|
| `terraform apply`, `terraform destroy` | Change infrastructure; never run during the interview |
| `terraform plan` against real state | Does not apply changes, but reads real state and can expose infrastructure details or sensitive configuration in output, saved plans and artifacts |
| `terraform state` commands | Some subcommands modify state; others expose state contents. Avoid all of them during the interview |
| Run `deploy-api.yml` or `publish-api.yml` | Real deployment; not reversible across migrations |
| `run-db-init.sh`, `run-register-user.sh`, `aws ecs run-task`, `update-service` | Changes the database or the service |
| Open `release.auto.tfvars`, Terraform state or saved plan files | Release values and state stay off screen |
| `aws secretsmanager get-secret-value`, viewing secret values in the console | Exposes database passwords or the CloudFront private key |
| Sign in with a password on the CLI, or print access, ID or refresh tokens | Credentials in history, the process list or the screen share |
| `terraform output` without a name; showing account IDs or role ARNs | Account-sensitive identifiers |
| Upload a file, delete S3 objects, force the alarm state | Writes data or triggers alerts |
| Show IAM policies of the deploy or plan roles, or the permissions boundaries, as verified | They're externally managed and not independently verified |

## 5. Fallback

| If this fails | Show instead |
|---|---|
| No AWS access | Screenshots from section 3; the [example release](../deployment/dev-api.md#example-successful-release) in dev-api.md; the green GitHub Actions run |
| `/healthz` or `/readyz` not 200 | Say so. Then walk through the runbook [When the alarm fires](../deployment/dev-api.md#monitoring): service events, stopped-task reason, target health, logs. Turn it into the failure-investigation discussion |
| Service not 1/1 or deployment not `COMPLETED` | The ECS service Events tab, read only. Explain the circuit breaker and [Failure and recovery](../deployment/dev-api.md#failure-and-recovery) |
| `/v1/me` doesn't return `401` | Skip it; show the token-verification settings in [api.tf](../../infrastructure/terraform/environments/dev/api.tf) (`JWT_*` variables) and [dev-cognito.md](../deployment/dev-cognito.md#media-api-configuration) |
| GitHub unavailable | Workflow files in the editor; [delivery-pipeline.md](../architecture/delivery-pipeline.md) |
| Screen share problems | Talk through the [system architecture](../architecture/system-architecture.md) diagram from memory, using the [demo script](demo-script.md) |

## 6. Closing

**Emphasize:**
- **Exact commits:** an exact commit SHA becomes a digest-pinned image, and
  the deployed digest is recorded in Git.
- **No stored keys:** the workflows authenticate with OIDC. The publish
  role's trust and policy are in Terraform.
- **Safe ordering:** two-phase deploys with plan guards, and migrations run
  before the API rollout.
- **Role separation:** separate execution and task roles. The task role can
  reach only `uploads/*` and the signing key.
- **No video through the API:** private S3 and CloudFront with signed
  cookies. Uploads are presigned, and the verified object version is
  recorded.
- **Evidence:** a live health check and service state, plus a documented
  release.

**Disclose:**
- **Not production:** this is a dev environment.
- **HTTP only:** there's no custom domain, so browser cookie playback
  doesn't work and the CloudFront TLS minimum is the default.
- **Availability:** single-AZ RDS, one task, no autoscaling, one alarm.
- **No processing pipeline:** uploads stay `uploaded` and never reach
  `ready`. Upload and playback have **not** been shown working together end
  to end.
- **Cleanup:** `PendingUploadCleaner` only marks stale uploads `failed` in
  the database. It deletes nothing from S3.
- **Browser uploads:** no CORS is configured, so browser uploads don't work.
- **No rollback across migrations:** releases with migrations are fixed
  forward.
- **External, not verified:** the deploy and plan role policies, the
  permissions boundaries, and the `dev-deploy` environment settings
  (including any required reviewer).
