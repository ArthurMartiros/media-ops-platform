# Register a Cognito user in the dev database (`media-api-register-user`)

One-off ECS Fargate task that adds one existing Cognito user to the
media-api `users` table, so the API authorizes them. Defined in
`infrastructure/terraform/environments/dev/register-user.tf`. Cognito
setup: [dev-cognito.md](dev-cognito.md).

## What it does

One container (postgres image, psql 18) connects as `media_api_migrator`,
which owns the table, and runs
[`db-init/register-user.sql`](../../infrastructure/terraform/environments/dev/db-init/register-user.sql):

| Situation | Result | Exit |
|---|---|---|
| New `sub` | Inserts `users(id, email)` with `id` = Cognito `sub`. `display_name` is `''`, `disabled` is `false` | 0 |
| `sub` exists with the same email | Nothing changes | 0 |
| `sub` exists with a different email | Nothing changes; the log says so. The existing email is not printed | non-zero |
| Invalid `sub` or email | Nothing changes | non-zero |

It never updates or deletes rows and never touches media or grants. The
email is compared exactly, including letter case. Rerunning it is safe.

- **Inputs:** `REG_USER_ID` (the `sub`, a lowercase UUID) and `REG_EMAIL`.
  They are passed by the script as run-time environment overrides, so the
  task definition holds no user data. psql sends them to the server as
  quoted values, never as SQL.
- **Credentials:** only the `username` and `password` keys of the
  `media-ops-platform/dev/media-api/db-migrator` secret, injected by ECS.
  TLS is required (`PGSSLMODE=require`) and only SCRAM authentication is
  accepted (`PGREQUIREAUTH=scram-sha-256`).
- **Network:** the same as `media-api-db-init`: public subnets with a public
  IP, the app security group, port 5432 to RDS only. RDS stays private.
- **Logs:** the `/ecs/media-ops-platform-dev/db-init` log group, streams
  `register-user/register-user/<task id>`.

## Prerequisites

- `media-api-db-init` has run, so the roles and the `users` table exist.
- The permissions boundary `MediaOpsDevRegisterUserExecutionBoundary` exists
  (see [Permissions boundary](#permissions-boundary)), then `terraform apply`
  done for `environments/dev`.
- The user exists in Cognito. Get their `sub` and check the email:

  ```bash
  aws cognito-idp admin-get-user --region eu-central-1 \
    --user-pool-id "$(terraform -chdir=infrastructure/terraform/environments/dev output -raw cognito_user_pool_id)" \
    --username "<email>" --query "UserAttributes[?Name=='sub'||Name=='email'].[Name,Value]" --output text
  ```

- An operator identity with, **only for the duration of the run**:
  - `ecs:RunTask` on `task-definition/media-api-register-user:*`, condition
    `ecs:cluster` = the `media-ops-platform-dev` cluster ARN
  - `iam:PassRole` on `media-ops-platform-dev-register-user-execution`,
    condition `iam:PassedToService` = `ecs-tasks.amazonaws.com`
  - `ecs:DescribeTasks` and `ecs:StopTask` on the cluster's tasks
    (`task/media-ops-platform-dev/*`)
  - Optional: `logs:GetLogEvents` / `logs:FilterLogEvents` on the
    `register-user/*` streams

  Being able to run this task means being able to write to the database as
  the migrator (see [Security](#security)). Remove the permissions afterwards.

## Run

From the repository root:

```bash
infrastructure/scripts/run-register-user.sh \
  --sub "<cognito sub>" --email "<email>"
# another profile:
AWS_PROFILE=<profile> infrastructure/scripts/run-register-user.sh --sub ... --email ...
```

The script checks the arguments, reads the cluster, task definition, network
configuration and log group from the Terraform outputs, then starts exactly
one task. It waits for it to stop and checks that the single container
exited 0.

| Exit | Meaning |
|---|---|
| 0 | Registered: inserted, or already registered with this email |
| 1 | The task failed or could not be checked. Read the log line it prints |
| 2 | Bad arguments, missing tool or missing Terraform output. Nothing was started |

If it reports that the launch outcome is unknown or that the task has not
stopped, **don't rerun it** until you have checked the cluster for a task
with `startedBy=register-user-manual`.

Read the result:

```bash
aws logs tail /ecs/media-ops-platform-dev/db-init --region eu-central-1 --since 1h \
  --log-stream-names register-user/register-user/<task id>
```

Expect `register-user: inserted user <sub>` or
`register-user: user <sub> already registered with this email; nothing changed`.

## When the email differs

The task does not change an existing row. If the user's email really
changed in Cognito, decide whether `users.email` should follow. There is no
task for that yet; it is a deliberate data change, not a registration.

## Security

- **Running the task is privileged.** Anyone allowed to `ecs:RunTask` this
  task definition can also override its command and environment. They can
  then run any SQL as `media_api_migrator`, or point the client at another
  host. IAM can't restrict run-task overrides. Grant `RunTask` only
  temporarily, to trusted operators.
- **The sub and email are recorded.** They appear in the ECS task details,
  CloudTrail (`RunTask` request), the task log and, with statement logging
  enabled on RDS, the database log. They are identifiers, not secrets; no
  password is logged.
- **TLS without server verification.** `PGSSLMODE=require` encrypts the
  connection but does not verify the RDS certificate; the image has no RDS
  CA bundle. SCRAM authentication means the password itself is never sent.

## Permissions boundary

The execution role `media-ops-platform-dev-register-user-execution` has the
customer-managed permissions boundary
`arn:aws:iam::099989192901:policy/MediaOpsDevRegisterUserExecutionBoundary`
(Terraform variable `register_user_execution_boundary_arn`). It works like
the [DB-init boundary](dev-database-init.md#permissions-boundary): an
administrator creates it outside Terraform, before the role is created, and
the Terraform identity can't edit it.

It allows exactly what the role's inline policy grants:

- `logs:CreateLogStream` and `logs:PutLogEvents` on
  `arn:aws:logs:eu-central-1:099989192901:log-group:/ecs/media-ops-platform-dev/db-init:log-stream:register-user/*`
- `secretsmanager:GetSecretValue` on the `db-migrator` secret only
  (`terraform output -raw db_migrator_secret_arn`)

No ECR permission: the only image comes from ECR Public, which needs none.
No KMS permission: the secret uses the AWS-managed key. The role can't read
the RDS master or `db-app` secrets.
