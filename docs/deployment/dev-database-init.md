# Dev database initialization (`media-api-db-init`)

One-off ECS Fargate task that prepares the dev RDS PostgreSQL database for
media-api. Defined in `infrastructure/terraform/environments/dev/ecs.tf`.
Secret handling rules: [dev-database-secrets.md](dev-database-secrets.md).

## What it does

Three containers run in order. Each starts only if the previous one exited 0.
The task's result is the exit code of the last container.

| # | Container | Image | Connects as | Does |
|---|---|---|---|---|
| 1 | `create-roles` | postgres (psql 18) | RDS master user | Runs [`db-init/create-roles.sh`](../../infrastructure/terraform/environments/dev/db-init/create-roles.sh). First [`create-roles.sql`](../../infrastructure/terraform/environments/dev/db-init/create-roles.sql) creates or updates `media_api_migrator` and `media_api_app`, makes the migrator the owner of schema `public` and limits database `CONNECT` to the two roles. Then it sets both passwords from Secrets Manager with psql `\password`, hashed client-side to SCRAM-SHA-256. Finally it logs in as each role to prove the passwords work |
| 2 | `migrate` | media-api | `media_api_migrator` | `media-api migrate up` |
| 3 | `grant-privileges` | postgres (psql 18) | RDS master user | Runs [`db-init/roles.sql`](../../infrastructure/terraform/environments/dev/db-init/roles.sql) (a copy of the backend's file): least-privilege table grants for `media_api_app` |

It is idempotent. A re-run resets both passwords from the current secrets,
applies only pending migrations and re-applies the grants. It does not seed
data.

## When to run it

- **Once, after the first apply** of RDS and the secrets.
- **After every credential change:** a `db_credentials_version` bump, or any
  plan that creates or replaces `aws_secretsmanager_secret_version.db`. Until
  it runs, the app and migrations cannot log in.
- **After every release that adds migrations.** First set `db_init_image` in
  `infrastructure/terraform/environments/dev/release.auto.tfvars` to the new
  digest and apply, so the task definition runs the new image. Only then move
  `api_image` (see [dev-api.md](dev-api.md#releasing-a-new-image)). If the
  release changes `deployments/postgres/roles.sql`, resync the copy first (see
  [roles.sql copy](#rolessql-copy)).

## Prerequisites

- The permissions boundary `MediaOpsDevDbInitExecutionBoundary` exists. An
  administrator creates it outside Terraform; see
  [Permissions boundary](#permissions-boundary).
- `terraform apply` done for `environments/dev`.
- An operator identity with:
  - ECS: `ecs:RunTask` on the `media-api-db-init` task definition, and
    `ecs:DescribeTasks`
  - IAM: `iam:PassRole` on `media-ops-platform-dev-db-init-execution`
  - Logs: `logs:FilterLogEvents` / `logs:GetLogEvents` on the log group
- Fargate platform version **1.4.0** (needed for Secrets Manager JSON-key
  injection). `LATEST` resolves to 1.4.0 on Linux; the commands below pin it.

## Run

Running the task is an **explicit, one-off operational action**. It is not
part of `terraform apply`: applying only defines the task, and nothing runs
it automatically. Run it deliberately, at the times listed in
[When to run it](#when-to-run-it).

### With the script (recommended)

From the repository root:

```bash
infrastructure/scripts/run-db-init.sh
# or with another profile:
AWS_PROFILE=<profile> infrastructure/scripts/run-db-init.sh
```

[`infrastructure/scripts/run-db-init.sh`](../../infrastructure/scripts/run-db-init.sh):

- reads `aws_region`, `ecs_cluster_name`, `db_init_task_definition_arn` and
  `db_init_network_configuration` with
  `terraform -chdir=infrastructure/terraform/environments/dev output -raw`.
  This needs an initialized directory and read access to the state backend.
- uses an explicitly set `AWS_PROFILE`; otherwise environment credentials
  (for example GitHub Actions OIDC) if present; otherwise the `securemedia`
  profile.
- launches **exactly one** task: `FARGATE`, platform `1.4.0`, `--count 1`,
  `--started-by db-init-manual`. If RunTask reports failures or anything
  other than one task, it stops. It never retries or launches a second task.
- waits with `aws ecs wait tasks-stopped`, then checks that the task is
  `STOPPED`, that `create-roles`, `migrate` and `grant-privileges` all exist,
  and that each exited `0`.
- prints the task ARN, each container's exit code and the stop reason, plus
  a `SUCCESS` or `FAILURE` summary and a log-tail command. It never prints
  environment variables, secret values or credentials.

Exit status: `0` success, `1` task failed or could not be verified, `2`
missing tool (`aws`, `terraform`, `python3`) or Terraform output (nothing
launched). Required operator permissions are the same as for the manual
commands (see [Prerequisites](#prerequisites)).

After a failure, read the logs and fix the cause before running it again.
Re-running is safe, but should be a decision, not a loop.

### Manual equivalent

From `infrastructure/terraform/environments/dev`:

```bash
CLUSTER="$(terraform output -raw ecs_cluster_name)"
TASK_DEF="$(terraform output -raw db_init_task_definition_arn)"
NETWORK="$(terraform output -raw db_init_network_configuration)"

TASK_ARN="$(aws ecs run-task \
  --region eu-central-1 \
  --cluster "$CLUSTER" \
  --launch-type FARGATE \
  --platform-version 1.4.0 \
  --task-definition "$TASK_DEF" \
  --network-configuration "$NETWORK" \
  --query 'tasks[0].taskArn' --output text)"

aws ecs wait tasks-stopped --region eu-central-1 --cluster "$CLUSTER" --tasks "$TASK_ARN"

aws ecs describe-tasks --region eu-central-1 --cluster "$CLUSTER" --tasks "$TASK_ARN" \
  --query 'tasks[0].{stopped:stoppedReason,containers:containers[].[name,exitCode,reason]}'

aws logs tail "$(terraform output -raw db_init_log_group_name)" --region eu-central-1 --since 1h
```

`db_init_network_configuration` uses the two public subnets, the app
security group and a public IP. There is no NAT; the public IP is how the
task reaches ECR, ECR Public, Secrets Manager and CloudWatch Logs. Inbound
traffic is still limited by the security group, which allows none from the
internet.

## Expected result

All three containers show exit code `0`. The logs show, per container
(stream prefix `db-init/<container>/`):

- `create-roles`:
  - `media-api roles configured (media_api_migrator, media_api_app); setting passwords`
  - two pairs of `Enter new password for user "…":` / `Enter it again:`
    prompts (from `\password`; nothing typed is echoed)
  - `media-api role passwords set (SCRAM-SHA-256) and verified by login`

  On re-runs, a NOTICE that the master user is already a member of
  `media_api_migrator` is normal.
- `migrate`: `applied 000N_...` lines and `schema is now at version N`, or
  `schema is up to date (version N)` on a re-run.
- `grant-privileges`: no output.

## Failures

| Symptom | Likely cause |
|---|---|
| Task stops before any container runs, `ResourceInitializationError` | Image pull, secret retrieval or logs failed. Check the execution role, the secret ARNs and that the task has a public IP (`assignPublicIp=ENABLED`) |
| `create-roles` exits non-zero | Error text in its log; passwords are never printed. A failure after the first `\password` can leave only the migrator's password updated. Re-run the task: it is safe and completes the change. `password_encryption must be scram-sha-256` means the instance's parameter group weakened password hashing |
| `migrate` never starts | `create-roles` failed, or ran longer than its 120 s `startTimeout` |
| `migrate` fails with authentication errors | The secret and the role password differ: the task re-sets the passwords on every run, so re-run it. If it persists, check `db_credentials_version` (rule 3 in dev-database-secrets.md) |
| `grant-privileges` fails on a missing table or column | `roles.sql` and the image's migrations are out of sync; resync the copy |

## Security

- **Secrets:** ECS injects only these JSON keys, as environment variables:
  - `create-roles`: the master secret's `username` and `password`, plus the
    `password` key of `db-migrator` and `db-app`
  - `migrate`: the `database_url` key of `db-migrator`
  - `grant-privileges`: the master secret's `username` and `password`

  Values are not in the task definition, Terraform state, command arguments,
  files or logs. The SQL is passed in non-secret environment variables and
  piped to `psql`. The CloudFront secret is not referenced.
- **Plaintext passwords never reach PostgreSQL.** `create-roles.sh` pipes
  each password, via the shell builtin `printf`, into
  `psql --command='\password <role>'`.
  - With no terminal, `\password` reads the password and its confirmation
    from stdin. It hashes them client-side with the server's
    `password_encryption`, which the script requires to be `scram-sha-256`.
  - It sends only `ALTER USER … PASSWORD 'SCRAM-SHA-256$4096:<salt>$<StoredKey>:<ServerKey>'`.
  - The login check uses `PGPASSWORD` in a subshell, never an argument.
- **Execution role** `media-ops-platform-dev-db-init-execution`:
  - `ecr:GetAuthorizationToken`, on `*` (the action has no resource scoping)
  - pull from the `media-api` repository
  - write to this log group
  - `secretsmanager:GetSecretValue` on exactly the three secrets above

  There is no task role, because the containers make no AWS calls. The role
  also carries a permissions boundary that allows only these permissions; see
  [Permissions boundary](#permissions-boundary).
- **Client logs:** psql runs with `VERBOSITY terse` and `SHOW_CONTEXT never`,
  so errors are reported without statement text. CloudWatch never receives a
  password or a SCRAM verifier.
- **RDS server log: SCRAM verifiers, treated as sensitive.** The master user
  cannot switch off statement logging. The `ALTER USER … PASSWORD 'SCRAM-SHA-256$…'`
  statement is logged:
  - when `log_statement` is `ddl`, `mod` or `all`; keep the default `none`
  - when it fails, under the default `log_min_error_statement = error`

  A verifier is not the password and cannot be used to log in directly.
  However, it allows an offline guessing attack, which is impractical against
  the 40-character random passwords, and lets a holder impersonate the server
  to clients. RDS logs are not exported to CloudWatch
  (`enabled_cloudwatch_logs_exports = []`), but anyone with RDS log-download
  permission can read them. Restrict `rds:DownloadDBLogFilePortion`, and rotate
  (`db_credentials_version` bump, then re-run) if a log containing a verifier
  is exposed.
- **Transport:** `sslmode=require` (encrypted, server certificate not
  verified), matching the `database_url` in the secrets. `verify-full` would
  need the RDS CA bundle in both images.
- **Privileges:**
  - Both roles are created `LOGIN` without `SUPERUSER`, `CREATEDB`,
    `CREATEROLE`, `REPLICATION` or `BYPASSRLS`, and the script checks this.
  - The master user gains membership in `media_api_migrator` (`INHERIT`,
    `SET`) so it can hand over schema ownership and grant on the migrator's
    tables.
  - The migrator holds `CREATE` on the database only for the moment of
    taking ownership of `public`, and the script checks it was revoked.
  - `CONNECT` on `media_api` is revoked from `PUBLIC`.

## Permissions boundary

The execution role `media-ops-platform-dev-db-init-execution` has the
customer-managed permissions boundary
`arn:aws:iam::099989192901:policy/MediaOpsDevDbInitExecutionBoundary`
(Terraform variable `db_init_execution_boundary_arn`, set on the role in
`ecs.tf`).

**Why:** the Terraform identity can change this role's inline policy
(`iam:PutRolePolicy`) and pass the role to ECS (`iam:PassRole`). Without a
boundary, that would let it grant the role any permission. The role's
effective permissions are the overlap of the boundary and the inline policy,
so widening the inline policy has no effect.

**Administrator-managed, outside Terraform.** Neither Terraform nor the
Terraform identity creates or edits this policy; if the identity could edit
the boundary, it would protect nothing. The boundary must therefore:

- **exist before** Terraform creates or updates the role. Otherwise
  `CreateRole` / `PutRolePermissionsBoundary` fails because the policy does
  not exist.
- allow exactly what the inline policy grants, and nothing else:
  - `ecr:GetAuthorizationToken` on `*`
  - `ecr:BatchGetImage` and `ecr:GetDownloadUrlForLayer` on the `media-api`
    repository
  - `logs:CreateLogStream` and `logs:PutLogEvents` on
    `/ecs/media-ops-platform-dev/db-init` log streams
  - `secretsmanager:GetSecretValue` on the RDS master, `db-app` and
    `db-migrator` secrets
- be updated by an administrator when one of those changes: for example, a
  replaced RDS instance gets a new master secret ARN
  (`terraform output -raw rds_master_secret_arn`). Until then, the task fails
  at secret retrieval.

Anything the inline policy grants that the boundary does not allow is
silently ineffective. When you add a permission to the inline policy, ask an
administrator to add it to the boundary first.

The Terraform identity needs `iam:CreateRole`, `iam:PutRolePermissionsBoundary`
and `iam:PutRolePolicy` on this role, restricted with the condition
`iam:PermissionsBoundary` equal to the boundary ARN. It must not be allowed to
edit the boundary policy or remove the boundary from the role. Those IAM
changes are made outside this repository.

## roles.sql copy

`infrastructure/terraform/environments/dev/db-init/roles.sql` is a
byte-for-byte copy of `deployments/postgres/roles.sql` in the media-api
repository. The platform CI does not check out the backend, so Terraform
cannot read the original.

| | |
|---|---|
| Source commit | media-api `main` at `ad993fcfedf48a85fe1c3a11fdc3549ce3578384` |
| SHA-256 | `576f16f2233b13d7b2c0009029f943a60e999fb00dafc977ba0852e259dcbad0` |

The copy must match the migrations in the image the task runs. To resync
it:

```bash
cp ../media-api/deployments/postgres/roles.sql infrastructure/terraform/environments/dev/db-init/roles.sql
shasum -a 256 infrastructure/terraform/environments/dev/db-init/roles.sql
```

Then update the commit and hash above.
