# One-off ECS Fargate task that initializes the media-api database:
#
#   1. create-roles      (postgres image, RDS master user)  db-init/create-roles.sh
#   2. migrate           (media-api image, migrator role)   media-api migrate up
#   3. grant-privileges  (postgres image, RDS master user)  db-init/roles.sql
#
# Each step starts only after the previous one exited 0 (SUCCESS dependency).
# The task's result is the exit code of the last, essential container.
# Idempotent: re-run after credential rotation and after every release that
# adds migrations. Runbook: docs/deployment/dev-database-init.md
#
# Network: reuses the public subnets (public IP, no NAT) and the app security
# group, which already allows 443 egress (ECR, Secrets Manager, Logs) and
# 5432 to the RDS security group. Both are chosen at run-task time.
#
# Secrets: ECS injects single JSON keys from the existing secrets (Fargate
# platform 1.4.0+; LATEST is 1.4.0). Values exist only in the container
# environment: never in this configuration, the task definition, state,
# command arguments or logs. The CloudFront secret is not referenced.

locals {
  db_init_name = "${var.project_name}-${var.environment}-db-init"

  # Digest-pinned private ECR image reference. Capture groups:
  # 0: account, 1: region, 2: repository. Also used by api.tf; the variables
  # (variables.tf) validate the same format.
  ecr_image_pattern = "^([0-9]{12})\\.dkr\\.ecr\\.([a-z0-9-]+)\\.amazonaws\\.com/([a-z0-9][a-z0-9._/-]*)@sha256:[0-9a-f]{64}$"

  # ECR repository of the migrate image, for the execution role's pull scope.
  db_init_image_parts = regex(local.ecr_image_pattern, var.db_init_image)
  db_init_repository_arn = format(
    "arn:aws:ecr:%s:%s:repository/%s",
    local.db_init_image_parts[1],
    local.db_init_image_parts[0],
    local.db_init_image_parts[2]
  )

  # Secrets the execution role may read, and nothing else.
  db_init_secret_arns = {
    master   = module.rds.master_secret_arn
    migrator = aws_secretsmanager_secret.db["migrator"].arn
    app      = aws_secretsmanager_secret.db["app"].arn
  }

  # Plain (non-secret) connection settings for psql.
  db_init_pg_environment = [
    { name = "PGHOST", value = module.rds.endpoint },
    { name = "PGPORT", value = tostring(module.rds.port) },
    { name = "PGDATABASE", value = module.rds.db_name },
    { name = "PGSSLMODE", value = "require" },
    { name = "PGCONNECT_TIMEOUT", value = "10" },
    { name = "PGAPPNAME", value = "media-api-db-init" },
  ]

  # RDS master credentials, as individual JSON keys of the RDS-managed secret.
  db_init_master_secrets = [
    { name = "PGUSER", valueFrom = "${local.db_init_secret_arns.master}:username::" },
    { name = "PGPASSWORD", valueFrom = "${local.db_init_secret_arns.master}:password::" },
  ]

  # Shared hardening for all three containers.
  db_init_container_base = {
    readonlyRootFilesystem = true
    linuxParameters        = { capabilities = { add = [], drop = ["ALL"] } }

    # Empty defaults that ECS stores and returns for every container. Declared
    # explicitly so the plan matches the registered revision; without them the
    # provider sees a container_definitions diff and replaces the task.
    mountPoints    = []
    portMappings   = []
    systemControls = []
    volumesFrom    = []
  }

  # psql reads the SQL from an environment variable via stdin, so neither the
  # script nor any value is passed as an argument. ${VAR:?} fails fast (it
  # names the variable, never a value) if a secret was not injected.
  # create-roles has its own script: db-init/create-roles.sh.
  db_init_psql = "psql --no-psqlrc --quiet --set=ON_ERROR_STOP=1"

  db_init_containers = [
    merge(local.db_init_container_base, {
      name       = "create-roles"
      image      = var.db_init_postgres_image
      essential  = false
      user       = "postgres"
      entryPoint = ["/bin/sh", "-c"]
      # SQL for roles and ownership, then client-side SCRAM passwords via
      # \password (plaintext never sent to the server), then a login check.
      command = [file("${path.module}/db-init/create-roles.sh")]
      environment = concat(local.db_init_pg_environment, [
        { name = "CREATE_ROLES_SQL", value = file("${path.module}/db-init/create-roles.sql") },
      ])
      secrets = concat(local.db_init_master_secrets, [
        { name = "MIGRATOR_PASSWORD", valueFrom = "${local.db_init_secret_arns.migrator}:password::" },
        { name = "APP_PASSWORD", valueFrom = "${local.db_init_secret_arns.app}:password::" },
      ])
      # Upper bound for this step to exit before "migrate" gives up waiting.
      startTimeout     = 120
      logConfiguration = local.db_init_log_configuration
    }),

    merge(local.db_init_container_base, {
      name      = "migrate"
      image     = var.db_init_image
      essential = false
      # Image ENTRYPOINT is /usr/local/bin/media-api; runs as nonroot (65532).
      command   = ["migrate", "up"]
      dependsOn = [{ containerName = "create-roles", condition = "SUCCESS" }]
      environment = [
        { name = "APP_ENV", value = "dev" },
      ]
      secrets = [
        { name = "DATABASE_URL", valueFrom = "${local.db_init_secret_arns.migrator}:database_url::" },
      ]
      startTimeout     = 120
      logConfiguration = local.db_init_log_configuration
    }),

    merge(local.db_init_container_base, {
      name       = "grant-privileges"
      image      = var.db_init_postgres_image
      essential  = true
      user       = "postgres"
      entryPoint = ["/bin/sh", "-c"]
      command = [join("\n", [
        "set -eu",
        ": \"$${PGUSER:?}\" \"$${PGPASSWORD:?}\"",
        "printf '%s\\n' \"$ROLES_SQL\" | ${local.db_init_psql} --set=db=\"$PGDATABASE\" --set=schema=public --set=migrator=media_api_migrator --set=runtime=media_api_app --file=-",
      ])]
      dependsOn = [{ containerName = "migrate", condition = "SUCCESS" }]
      environment = concat(local.db_init_pg_environment, [
        { name = "ROLES_SQL", value = file("${path.module}/db-init/roles.sql") },
      ])
      secrets          = local.db_init_master_secrets
      logConfiguration = local.db_init_log_configuration
    }),
  ]

  db_init_log_configuration = {
    logDriver = "awslogs"
    options = {
      awslogs-group         = aws_cloudwatch_log_group.db_init.name
      awslogs-region        = var.aws_region
      awslogs-stream-prefix = "db-init"
    }
  }
}

resource "aws_ecs_cluster" "this" {
  name = "${var.project_name}-${var.environment}"

  setting {
    name  = "containerInsights"
    value = "disabled"
  }
}

resource "aws_cloudwatch_log_group" "db_init" {
  name              = "/ecs/${var.project_name}-${var.environment}/db-init"
  retention_in_days = 7
}

# --- Task execution role (used by ECS/Fargate, not by the containers) ---
# No task role: the containers make no AWS API calls.

resource "aws_iam_role" "db_init_execution" {
  name        = "${local.db_init_name}-execution"
  description = "ECS task execution role for media-api-db-init: pull images, write logs, inject DB secrets"

  # Administrator-managed boundary, created outside Terraform. It allows only
  # what the inline policy below grants, so a widened inline policy has no
  # effect. It must exist before this role is created or updated.
  # See docs/deployment/dev-database-init.md#permissions-boundary
  permissions_boundary = var.db_init_execution_boundary_arn

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid       = "EcsTasksInThisAccount"
      Effect    = "Allow"
      Principal = { Service = "ecs-tasks.amazonaws.com" }
      Action    = "sts:AssumeRole"
      # Confused-deputy guard: only ECS acting for tasks in this account.
      Condition = {
        StringEquals = { "aws:SourceAccount" = data.aws_caller_identity.current.account_id }
      }
    }]
  })
}

resource "aws_iam_role_policy" "db_init_execution" {
  name = "db-init-execution"
  role = aws_iam_role.db_init_execution.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        # Registry login token; this action has no resource-level scoping.
        Sid      = "EcrAuthToken"
        Effect   = "Allow"
        Action   = "ecr:GetAuthorizationToken"
        Resource = "*"
      },
      {
        # media-api image only. The postgres image is pulled anonymously from
        # ECR Public and needs no permission.
        Sid      = "EcrPullMediaApi"
        Effect   = "Allow"
        Action   = ["ecr:BatchGetImage", "ecr:GetDownloadUrlForLayer"]
        Resource = local.db_init_repository_arn
      },
      {
        Sid      = "WriteDbInitLogs"
        Effect   = "Allow"
        Action   = ["logs:CreateLogStream", "logs:PutLogEvents"]
        Resource = "${aws_cloudwatch_log_group.db_init.arn}:log-stream:*"
      },
      {
        # RDS master, migrator and app secrets only (not the CloudFront key).
        # All use the AWS-managed key aws/secretsmanager: no KMS permission.
        Sid      = "ReadDbInitSecrets"
        Effect   = "Allow"
        Action   = "secretsmanager:GetSecretValue"
        Resource = values(local.db_init_secret_arns)
      },
    ]
  })
}

resource "aws_ecs_task_definition" "db_init" {
  family                   = "media-api-db-init"
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  cpu                      = "256"
  memory                   = "512"
  execution_role_arn       = aws_iam_role.db_init_execution.arn

  runtime_platform {
    operating_system_family = "LINUX"
    cpu_architecture        = "X86_64"
  }

  container_definitions = jsonencode(local.db_init_containers)
}
