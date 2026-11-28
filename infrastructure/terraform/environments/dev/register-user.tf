# One-off ECS Fargate task that registers one existing Cognito user in the
# media-api `users` table (users.id = Cognito `sub`), as media_api_migrator.
#
#   register-user  (postgres image, migrator role)  db-init/register-user.sql
#
# Generic: the task definition holds no user data. The operator script passes
# REG_USER_ID and REG_EMAIL as container environment overrides at run time.
# Runbook: docs/deployment/dev-register-user.md
#
# Network: same as media-api-db-init (public subnets with a public IP, no NAT,
# app security group with 443 egress and 5432 to the RDS security group),
# chosen at run-task time from the db_init_network_configuration output.
#
# Secrets: only the username and password keys of the db-migrator secret.
# Logs: the existing DB-init log group, stream prefix "register-user".

locals {
  register_user_name = "${var.project_name}-${var.environment}-register-user"

  # Stream names are <prefix>/<container name>/<task id>.
  register_user_log_stream_prefix = "register-user"

  register_user_container = merge(local.db_init_container_base, {
    name       = "register-user"
    image      = var.db_init_postgres_image
    essential  = true
    user       = "postgres"
    entryPoint = ["/bin/sh", "-c"]
    # Fails fast (naming the variable, never a value) if a secret or an input
    # is missing. The SQL reads the inputs itself with \getenv.
    command = [join("\n", [
      "set -eu",
      ": \"$${PGUSER:?}\" \"$${PGPASSWORD:?}\" \"$${REG_USER_ID:?}\" \"$${REG_EMAIL:?}\"",
      "printf '%s\\n' \"$REGISTER_USER_SQL\" | ${local.db_init_psql} --set=VERBOSITY=terse --set=SHOW_CONTEXT=never --file=-",
    ])]
    environment = concat(local.db_init_pg_environment, [
      { name = "REGISTER_USER_SQL", value = file("${path.module}/db-init/register-user.sql") },
      # libpq 16+: refuse any authentication method other than SCRAM, so the
      # password is never sent in clear text, even to an unexpected server.
      { name = "PGREQUIREAUTH", value = "scram-sha-256" },
    ])
    secrets = [
      { name = "PGUSER", valueFrom = "${aws_secretsmanager_secret.db["migrator"].arn}:username::" },
      { name = "PGPASSWORD", valueFrom = "${aws_secretsmanager_secret.db["migrator"].arn}:password::" },
    ]
    logConfiguration = {
      logDriver = "awslogs"
      options = {
        awslogs-group         = aws_cloudwatch_log_group.db_init.name
        awslogs-region        = var.aws_region
        awslogs-stream-prefix = local.register_user_log_stream_prefix
      }
    }
  })
}

# --- Task execution role (used by ECS/Fargate, not by the container) ---
# Dedicated: cannot read the RDS master or app secrets. No task role: the
# container makes no AWS API calls.

resource "aws_iam_role" "register_user_execution" {
  name        = "${local.register_user_name}-execution"
  description = "ECS task execution role for media-api-register-user: write logs, inject the migrator DB secret"

  # Administrator-managed boundary, created outside Terraform; must exist
  # before this role is created or updated.
  # See docs/deployment/dev-register-user.md#permissions-boundary
  permissions_boundary = var.register_user_execution_boundary_arn

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid       = "EcsTasksInThisAccount"
      Effect    = "Allow"
      Principal = { Service = "ecs-tasks.amazonaws.com" }
      Action    = "sts:AssumeRole"
      # Confused-deputy guard: only ECS acting for this account, in this region.
      Condition = {
        StringEquals = { "aws:SourceAccount" = data.aws_caller_identity.current.account_id }
        ArnLike      = { "aws:SourceArn" = "arn:aws:ecs:${var.aws_region}:${data.aws_caller_identity.current.account_id}:*" }
      }
    }]
  })
}

resource "aws_iam_role_policy" "register_user_execution" {
  name = "register-user-execution"
  role = aws_iam_role.register_user_execution.id

  # No ECR permission: the only image is pulled anonymously from ECR Public.
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        # Only this task's streams in the DB-init log group.
        Sid      = "WriteRegisterUserLogs"
        Effect   = "Allow"
        Action   = ["logs:CreateLogStream", "logs:PutLogEvents"]
        Resource = "${aws_cloudwatch_log_group.db_init.arn}:log-stream:${local.register_user_log_stream_prefix}/*"
      },
      {
        # The db-migrator secret only (AWS-managed key: no KMS permission).
        Sid      = "ReadMigratorSecret"
        Effect   = "Allow"
        Action   = "secretsmanager:GetSecretValue"
        Resource = aws_secretsmanager_secret.db["migrator"].arn
      },
    ]
  })
}

resource "aws_ecs_task_definition" "register_user" {
  family                   = "media-api-register-user"
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  cpu                      = "256"
  memory                   = "512"
  execution_role_arn       = aws_iam_role.register_user_execution.arn

  runtime_platform {
    operating_system_family = "LINUX"
    cpu_architecture        = "X86_64"
  }

  container_definitions = jsonencode([local.register_user_container])
}
