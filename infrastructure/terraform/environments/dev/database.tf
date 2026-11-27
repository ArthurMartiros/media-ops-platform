# RDS PostgreSQL for media-api, plus the two application DB credential
# secrets. Database roles are NOT created here: a one-off ECS task creates
# media_api_migrator / media_api_app with the passwords stored below, then
# runs `media-api migrate up`.
#
# Passwords are ephemeral and written with write-only arguments, so they never
# appear in plans or Terraform state. They are generated and written only when
# db_credentials_version changes (and on first create). After bumping it, the
# role bootstrap task must be re-run so PostgreSQL matches the new secrets.
# Operational rules: docs/deployment/dev-database-secrets.md

module "rds" {
  source = "../../modules/rds-postgres"

  identifier        = "${var.project_name}-${var.environment}"
  subnet_ids        = module.networking.private_subnet_ids
  security_group_id = module.security_groups.internal_services_sg_id
}

locals {
  secret_prefix = "${var.project_name}/${var.environment}/media-api"

  db_users = {
    app      = "media_api_app"
    migrator = "media_api_migrator"
  }
}

# URL-safe: letters and digits only, so the password needs no escaping in
# DATABASE_URL. 40 characters ~ 238 bits of entropy.
ephemeral "random_password" "db" {
  for_each = local.db_users

  length  = 40
  special = false
}

resource "aws_secretsmanager_secret" "db" {
  for_each = local.db_users

  name                    = "${local.secret_prefix}/db-${each.key}"
  description             = "media-api ${each.value} credentials: JSON keys username, password, database_url"
  recovery_window_in_days = 7
}

resource "aws_secretsmanager_secret_version" "db" {
  for_each = local.db_users

  secret_id = aws_secretsmanager_secret.db[each.key].id

  # Write-only: sent to AWS on create and whenever the version changes, never
  # stored in state. ECS injects database_url via "<secret ARN>:database_url::".
  secret_string_wo = jsonencode({
    username     = each.value
    password     = ephemeral.random_password.db[each.key].result
    database_url = "postgres://${each.value}:${ephemeral.random_password.db[each.key].result}@${module.rds.endpoint}:${module.rds.port}/${module.rds.db_name}?sslmode=require"
  })
  secret_string_wo_version = var.db_credentials_version
}
