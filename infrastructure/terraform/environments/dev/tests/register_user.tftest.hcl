# Offline test (mock providers, plan only): media-api-register-user task
# definition and its dedicated execution role (register-user.tf).
#
# Not run by CI (CI runs `terraform test` for modules only). Run locally with
# a backend-less init, for example:
#   terraform init -backend=false && terraform test -filter=tests/register_user.tftest.hcl

mock_provider "random" {}

mock_provider "aws" {
  override_data {
    target = data.aws_caller_identity.current
    values = { account_id = "099989192901" }
  }
  override_data {
    target = data.aws_availability_zones.available
    values = { names = ["eu-central-1a", "eu-central-1b", "eu-central-1c"] }
  }
  override_resource {
    target          = module.rds.aws_db_instance.this
    override_during = plan
    values = {
      address            = "media-ops-platform-dev.abc123.eu-central-1.rds.amazonaws.com"
      master_user_secret = [{ secret_arn = "arn:aws:secretsmanager:eu-central-1:099989192901:secret:rds!db-test-AbCdEf", kms_key_id = "k", secret_status = "active" }]
    }
  }
  # Distinct ARNs per key, so the test can tell the migrator secret apart.
  override_resource {
    target          = aws_secretsmanager_secret.db["migrator"]
    override_during = plan
    values          = { arn = "arn:aws:secretsmanager:eu-central-1:099989192901:secret:db-migrator-MiGrAt" }
  }
  override_resource {
    target          = aws_secretsmanager_secret.db["app"]
    override_during = plan
    values          = { arn = "arn:aws:secretsmanager:eu-central-1:099989192901:secret:db-app-ApPaPp" }
  }
  override_resource {
    target          = aws_cloudwatch_log_group.db_init
    override_during = plan
    values          = { arn = "arn:aws:logs:eu-central-1:099989192901:log-group:/ecs/media-ops-platform-dev/db-init" }
  }
  override_resource {
    target          = aws_iam_role.register_user_execution
    override_during = plan
    values = {
      arn = "arn:aws:iam::099989192901:role/media-ops-platform-dev-register-user-execution"
      id  = "media-ops-platform-dev-register-user-execution"
    }
  }
  override_resource {
    target          = aws_iam_role.db_init_execution
    override_during = plan
    values          = { arn = "arn:aws:iam::099989192901:role/media-ops-platform-dev-db-init-execution" }
  }
}

# Image variables have no defaults (release.auto.tfvars sets them in real
# plans). Distinct test digests show which task uses which variable.
variables {
  db_init_image = "099989192901.dkr.ecr.eu-central-1.amazonaws.com/media-api@sha256:1111111111111111111111111111111111111111111111111111111111111111"
  api_image     = "099989192901.dkr.ecr.eu-central-1.amazonaws.com/media-api@sha256:2222222222222222222222222222222222222222222222222222222222222222"
}

run "task_definition" {
  command = plan

  assert {
    condition = (
      aws_ecs_task_definition.register_user.family == "media-api-register-user" &&
      aws_ecs_task_definition.register_user.requires_compatibilities == toset(["FARGATE"]) &&
      aws_ecs_task_definition.register_user.network_mode == "awsvpc" &&
      aws_ecs_task_definition.register_user.cpu == "256" &&
      aws_ecs_task_definition.register_user.memory == "512"
    )
    error_message = "Fargate awsvpc task media-api-register-user, 256 CPU / 512 MiB"
  }

  assert {
    condition     = aws_ecs_task_definition.register_user.execution_role_arn == "arn:aws:iam::099989192901:role/media-ops-platform-dev-register-user-execution"
    error_message = "must use the dedicated register-user execution role, not the DB-init role"
  }

  assert {
    condition     = aws_ecs_task_definition.register_user.task_role_arn == null
    error_message = "no task role: the container makes no AWS API calls"
  }

  assert {
    condition = (
      length(jsondecode(aws_ecs_task_definition.register_user.container_definitions)) == 1 &&
      jsondecode(aws_ecs_task_definition.register_user.container_definitions)[0].name == "register-user" &&
      jsondecode(aws_ecs_task_definition.register_user.container_definitions)[0].image == var.db_init_postgres_image &&
      jsondecode(aws_ecs_task_definition.register_user.container_definitions)[0].essential == true
    )
    error_message = "exactly one essential container, the pinned postgres image"
  }

  assert {
    condition = (
      jsondecode(aws_ecs_task_definition.register_user.container_definitions)[0].user == "postgres" &&
      jsondecode(aws_ecs_task_definition.register_user.container_definitions)[0].readonlyRootFilesystem == true &&
      jsondecode(aws_ecs_task_definition.register_user.container_definitions)[0].linuxParameters.capabilities.drop == ["ALL"] &&
      jsondecode(aws_ecs_task_definition.register_user.container_definitions)[0].linuxParameters.capabilities.add == []
    )
    error_message = "non-root user, read-only root filesystem, all capabilities dropped"
  }
}

run "secrets_are_migrator_only" {
  command = plan

  assert {
    condition = (
      jsondecode(aws_ecs_task_definition.register_user.container_definitions)[0].secrets == [
        { name = "PGUSER", valueFrom = "arn:aws:secretsmanager:eu-central-1:099989192901:secret:db-migrator-MiGrAt:username::" },
        { name = "PGPASSWORD", valueFrom = "arn:aws:secretsmanager:eu-central-1:099989192901:secret:db-migrator-MiGrAt:password::" },
      ]
    )
    error_message = "secrets must be exactly the migrator username and password keys"
  }

  assert {
    condition = (
      !strcontains(aws_ecs_task_definition.register_user.container_definitions, "rds!db-test") &&
      !strcontains(aws_ecs_task_definition.register_user.container_definitions, "db-app-ApPaPp") &&
      !strcontains(aws_ecs_task_definition.register_user.container_definitions, "database_url")
    )
    error_message = "must not reference the RDS master secret, the app secret or the database_url key"
  }
}

run "environment_and_inputs" {
  command = plan

  assert {
    condition = (
      { for e in jsondecode(aws_ecs_task_definition.register_user.container_definitions)[0].environment : e.name => e.value }["REGISTER_USER_SQL"] ==
      file("db-init/register-user.sql")
    )
    error_message = "REGISTER_USER_SQL must be the exact contents of db-init/register-user.sql"
  }

  assert {
    condition = (
      { for e in jsondecode(aws_ecs_task_definition.register_user.container_definitions)[0].environment : e.name => e.value }["PGSSLMODE"] == "require" &&
      { for e in jsondecode(aws_ecs_task_definition.register_user.container_definitions)[0].environment : e.name => e.value }["PGREQUIREAUTH"] == "scram-sha-256"
    )
    error_message = "TLS required and SCRAM-only authentication"
  }

  assert {
    condition = (
      !contains([for e in jsondecode(aws_ecs_task_definition.register_user.container_definitions)[0].environment : e.name], "REG_USER_ID") &&
      !contains([for e in jsondecode(aws_ecs_task_definition.register_user.container_definitions)[0].environment : e.name], "REG_EMAIL")
    )
    error_message = "no user data in the task definition: REG_* come from run-time overrides only"
  }

  assert {
    condition = (
      strcontains(jsondecode(aws_ecs_task_definition.register_user.container_definitions)[0].command[0], ": \"$${PGUSER:?}\" \"$${PGPASSWORD:?}\" \"$${REG_USER_ID:?}\" \"$${REG_EMAIL:?}\"") &&
      !strcontains(jsondecode(aws_ecs_task_definition.register_user.container_definitions)[0].command[0], "$REG_") &&
      !strcontains(jsondecode(aws_ecs_task_definition.register_user.container_definitions)[0].command[0], "$PGPASSWORD")
    )
    error_message = "the command checks the inputs exist but never expands them or the password into a command line"
  }
}

run "logs" {
  command = plan

  assert {
    condition = jsondecode(aws_ecs_task_definition.register_user.container_definitions)[0].logConfiguration == {
      logDriver = "awslogs"
      options = {
        awslogs-group         = "/ecs/media-ops-platform-dev/db-init"
        awslogs-region        = "eu-central-1"
        awslogs-stream-prefix = "register-user"
      }
    }
    error_message = "awslogs to the DB-init log group with stream prefix register-user"
  }
}

run "execution_role" {
  command = plan

  assert {
    condition = (
      aws_iam_role.register_user_execution.name == "media-ops-platform-dev-register-user-execution" &&
      aws_iam_role.register_user_execution.permissions_boundary == "arn:aws:iam::099989192901:policy/MediaOpsDevRegisterUserExecutionBoundary"
    )
    error_message = "dedicated role with the MediaOpsDevRegisterUserExecutionBoundary boundary"
  }

  assert {
    condition = jsondecode(aws_iam_role.register_user_execution.assume_role_policy) == {
      Version = "2012-10-17"
      Statement = [{
        Sid       = "EcsTasksInThisAccount"
        Effect    = "Allow"
        Principal = { Service = "ecs-tasks.amazonaws.com" }
        Action    = "sts:AssumeRole"
        Condition = {
          StringEquals = { "aws:SourceAccount" = "099989192901" }
          ArnLike      = { "aws:SourceArn" = "arn:aws:ecs:eu-central-1:099989192901:*" }
        }
      }]
    }
    error_message = "trust only ecs-tasks.amazonaws.com for this account and region (SourceAccount and SourceArn)"
  }

  assert {
    condition = jsondecode(aws_iam_role_policy.register_user_execution.policy) == {
      Version = "2012-10-17"
      Statement = [
        {
          Sid      = "WriteRegisterUserLogs"
          Effect   = "Allow"
          Action   = ["logs:CreateLogStream", "logs:PutLogEvents"]
          Resource = "arn:aws:logs:eu-central-1:099989192901:log-group:/ecs/media-ops-platform-dev/db-init:log-stream:register-user/*"
        },
        {
          Sid      = "ReadMigratorSecret"
          Effect   = "Allow"
          Action   = "secretsmanager:GetSecretValue"
          Resource = "arn:aws:secretsmanager:eu-central-1:099989192901:secret:db-migrator-MiGrAt"
        },
      ]
    }
    error_message = "inline policy: register-user log streams and the migrator secret, nothing else"
  }
}

run "boundary_follows_variable" {
  command = plan

  variables {
    register_user_execution_boundary_arn = "arn:aws:iam::099989192901:policy/boundaries/OtherBoundary"
  }

  assert {
    condition     = aws_iam_role.register_user_execution.permissions_boundary == var.register_user_execution_boundary_arn
    error_message = "permissions_boundary must come from var.register_user_execution_boundary_arn"
  }
}

run "rejects_aws_managed_boundary" {
  command = plan

  variables {
    register_user_execution_boundary_arn = "arn:aws:iam::aws:policy/AdministratorAccess"
  }

  expect_failures = [var.register_user_execution_boundary_arn]
}

run "db_init_unchanged" {
  command = plan

  assert {
    condition = (
      aws_ecs_task_definition.db_init.execution_role_arn == "arn:aws:iam::099989192901:role/media-ops-platform-dev-db-init-execution" &&
      aws_iam_role.db_init_execution.permissions_boundary == "arn:aws:iam::099989192901:policy/MediaOpsDevDbInitExecutionBoundary"
    )
    error_message = "the DB-init task and role are unchanged"
  }
}
