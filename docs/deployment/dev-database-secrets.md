# Dev database secrets (RDS + Secrets Manager)

Operational notes for `infrastructure/terraform/environments/dev/database.tf`
and `secrets.tf`.

## Secrets

| Secret | Contents | Written by |
|---|---|---|
| `media-ops-platform/dev/media-api/db-app` | JSON: `username`, `password`, `database_url` for `media_api_app` | Terraform (write-only) |
| `media-ops-platform/dev/media-api/db-migrator` | Same, for `media_api_migrator` | Terraform (write-only) |
| `media-ops-platform/dev/media-api/cloudfront-private-key` | CloudFront signing key (PEM) | Manually (`put-secret-value`); Terraform creates the container only |
| RDS-managed master secret (`rds_master_secret_arn`) | `username`, `password` | RDS (rotates every 7 days) |

Terraform does not create the database roles. The one-off ECS task
`media-api-db-init` (the "role-creation task" below) creates them from these
secrets, runs `media-api migrate up` and applies the grants. See
[dev-database-init.md](dev-database-init.md). Its execution role can read the
RDS master, `db-app` and `db-migrator` secrets. It cannot read the CloudFront
secret.

## Rules

1. **Names and keys are immutable.** Do not change the secret names (they are
   derived from `project_name`, `environment` and the `local.db_users` keys
   `app` / `migrator`) or the `local.db_users` keys. Changing them replaces
   the secrets.

2. **Any create or replace writes a new password.** Passwords are ephemeral
   and generated on every run, but only sent to AWS when
   `aws_secretsmanager_secret_version.db` is created or its
   `db_credentials_version` changes. If a plan shows that resource being
   **created or replaced** (first apply, rename, taint, destroy/recreate), a
   new password is written even though `db_credentials_version` did not
   change. **Re-run `media-api-db-init` afterwards**, or the app and
   migrations cannot log in.

3. **Bump `db_credentials_version` to rotate or to refresh contents.** Bump it
   after an intentional credential rotation, or after changing a DB username
   or the RDS endpoint (Terraform does not rewrite the stored JSON on its
   own). One bump rotates **both** the app and migrator passwords. A bump
   shows in the plan as a **replacement** of both secret versions; that is
   expected. Then re-run `media-api-db-init`.

4. **Deleted secrets stay reserved for 7 days.** All three secrets use
   `recovery_window_in_days = 7`. During that window a secret with the same
   name cannot be created, so a recreate fails. To recover, prefer restoring
   and importing:

   ```bash
   aws secretsmanager restore-secret --secret-id <name>
   terraform import 'aws_secretsmanager_secret.db["app"]' <secret-arn>
   ```

   (Use the matching address, for example `aws_secretsmanager_secret.cloudfront_private_key`.)
   For a restored DB secret, bump `db_credentials_version` (or accept that the
   re-created version resource writes a new password, rule 2) and re-run
   `media-api-db-init`.

   Force deletion (`aws secretsmanager delete-secret --force-delete-without-recovery`)
   frees the name immediately but is **deliberate and irreversible**; for the
   CloudFront secret it destroys the stored key.

5. **Values are write-only.** Terraform never reads secret values back, so it
   cannot detect out-of-band changes (manual edits, a value put by hand, or
   drift between a secret and the PostgreSQL role passwords). Verify by
   connecting, not by `terraform plan`.

## Rotation checklist

1. Bump `db_credentials_version` in `environments/dev/variables.tf` (or pass it
   with `-var`).
2. `terraform plan`: expect `aws_secretsmanager_secret_version.db["app"]` and
   `["migrator"]` to be **replaced** (`-/+`), and nothing else.
3. Apply, then immediately re-run `media-api-db-init`
   ([dev-database-init.md](dev-database-init.md#run)).
4. Restart the ECS service so tasks pick up the new `DATABASE_URL` (ECS reads
   secrets only at task start).
