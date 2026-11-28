# Offline test (mock providers, plan only): media-api-db-init task definition (ecs.tf): images, containers,
# ordering, hardening, secrets, logs, cluster and execution-role policy.
#
# Run by CI (terraform-ci.yml, dev-tests job). Locally:
#   terraform init -backend=false && terraform test -filter=tests/db_init.tftest.hcl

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
      master_user_secret = [{ secret_arn = "arn:aws:secretsmanager:eu-central-1:099989192901:secret:rds!db-11111111-aaaa-bbbb-cccc-222222222222-AbCdEf", kms_key_id = "k", secret_status = "active" }]
    }
  }
  override_resource {
    target          = aws_secretsmanager_secret.db["app"]
    override_during = plan
    values          = { arn = "arn:aws:secretsmanager:eu-central-1:099989192901:secret:media-ops-platform/dev/media-api/db-app-AAAAAA" }
  }
  override_resource {
    target          = aws_secretsmanager_secret.db["migrator"]
    override_during = plan
    values          = { arn = "arn:aws:secretsmanager:eu-central-1:099989192901:secret:media-ops-platform/dev/media-api/db-migrator-MMMMMM" }
  }
  override_resource {
    target          = aws_secretsmanager_secret.cloudfront_private_key
    override_during = plan
    values          = { arn = "arn:aws:secretsmanager:eu-central-1:099989192901:secret:media-ops-platform/dev/media-api/cloudfront-private-key-CCCCCC" }
  }
  override_resource {
    target          = module.networking.aws_subnet.public
    override_during = plan
    values          = { id = "subnet-0pub" }
  }
  override_resource {
    target          = module.security_groups.aws_security_group.private_app
    override_during = plan
    values          = { id = "sg-0072e256cc3d93f41" }
  }
  override_resource {
    target          = aws_cloudwatch_log_group.db_init
    override_during = plan
    values          = { arn = "arn:aws:logs:eu-central-1:099989192901:log-group:/ecs/media-ops-platform-dev/db-init" }
  }
}

# Image variables have no defaults (release.auto.tfvars sets them in real
# plans). Distinct test digests show which task uses which variable.
variables {
  db_init_image = "099989192901.dkr.ecr.eu-central-1.amazonaws.com/media-api@sha256:1111111111111111111111111111111111111111111111111111111111111111"
  api_image     = "099989192901.dkr.ecr.eu-central-1.amazonaws.com/media-api@sha256:2222222222222222222222222222222222222222222222222222222222222222"
  master        = "arn:aws:secretsmanager:eu-central-1:099989192901:secret:rds!db-11111111-aaaa-bbbb-cccc-222222222222-AbCdEf"
  app           = "arn:aws:secretsmanager:eu-central-1:099989192901:secret:media-ops-platform/dev/media-api/db-app-AAAAAA"
  migrator      = "arn:aws:secretsmanager:eu-central-1:099989192901:secret:media-ops-platform/dev/media-api/db-migrator-MMMMMM"
}


run "task_definition" {
  command = plan

  assert {
    condition = (
      aws_ecs_task_definition.db_init.family == "media-api-db-init" &&
      aws_ecs_task_definition.db_init.cpu == "256" &&
      aws_ecs_task_definition.db_init.memory == "512" &&
      aws_ecs_task_definition.db_init.network_mode == "awsvpc" &&
      tolist(aws_ecs_task_definition.db_init.requires_compatibilities) == tolist(["FARGATE"]) &&
      aws_ecs_task_definition.db_init.runtime_platform[0].operating_system_family == "LINUX" &&
      aws_ecs_task_definition.db_init.runtime_platform[0].cpu_architecture == "X86_64" &&
      aws_ecs_task_definition.db_init.task_role_arn == null
    )
    error_message = "task definition shape"
  }

  assert {
    condition = (
      [for c in jsondecode(aws_ecs_task_definition.db_init.container_definitions) : c.name] == ["create-roles", "migrate", "grant-privileges"] &&
      [for c in jsondecode(aws_ecs_task_definition.db_init.container_definitions) : c.essential] == [false, false, true] &&
      !can(jsondecode(aws_ecs_task_definition.db_init.container_definitions)[0].dependsOn) &&
      jsondecode(aws_ecs_task_definition.db_init.container_definitions)[1].dependsOn == [{ containerName = "create-roles", condition = "SUCCESS" }] &&
      jsondecode(aws_ecs_task_definition.db_init.container_definitions)[2].dependsOn == [{ containerName = "migrate", condition = "SUCCESS" }]
    )
    error_message = "containers must run create-roles -> migrate -> grant-privileges with SUCCESS dependencies; only the last is essential"
  }

  assert {
    condition = (
      jsondecode(aws_ecs_task_definition.db_init.container_definitions)[1].image == var.db_init_image &&
      jsondecode(aws_ecs_task_definition.db_init.container_definitions)[1].command == ["migrate", "up"] &&
      jsondecode(aws_ecs_task_definition.db_init.container_definitions)[0].image == var.db_init_postgres_image &&
      jsondecode(aws_ecs_task_definition.db_init.container_definitions)[2].image == var.db_init_postgres_image &&
      alltrue([for c in jsondecode(aws_ecs_task_definition.db_init.container_definitions) :
        c.readonlyRootFilesystem && c.linuxParameters.capabilities.drop == ["ALL"] &&
        c.logConfiguration.options["awslogs-group"] == "/ecs/media-ops-platform-dev/db-init"
      ])
    )
    error_message = "images, command, hardening, logging"
  }

  # Exactly the required JSON keys, per container.
  assert {
    condition = (
      { for s in jsondecode(aws_ecs_task_definition.db_init.container_definitions)[0].secrets : s.name => s.valueFrom } == {
        PGUSER            = "${var.master}:username::"
        PGPASSWORD        = "${var.master}:password::"
        MIGRATOR_PASSWORD = "${var.migrator}:password::"
        APP_PASSWORD      = "${var.app}:password::"
      } &&
      { for s in jsondecode(aws_ecs_task_definition.db_init.container_definitions)[1].secrets : s.name => s.valueFrom } == {
        DATABASE_URL = "${var.migrator}:database_url::"
      } &&
      { for s in jsondecode(aws_ecs_task_definition.db_init.container_definitions)[2].secrets : s.name => s.valueFrom } == {
        PGUSER     = "${var.master}:username::"
        PGPASSWORD = "${var.master}:password::"
      }
    )
    error_message = "secret injection must use exactly the required JSON keys"
  }

  # No secret value or CloudFront reference anywhere in the task definition;
  # no secret name in commands; SQL comes from env vars, not arguments.
  assert {
    condition = (
      !strcontains(aws_ecs_task_definition.db_init.container_definitions, "cloudfront") &&
      alltrue([for c in jsondecode(aws_ecs_task_definition.db_init.container_definitions) :
        !strcontains(jsonencode(try(c.command, [])), "ALTER ROLE") &&
        !can(regex("(?i)PASSWORD\\s+('[^S]|:)", jsonencode(try(c.command, [])))) &&
        !can(regex("(?i)PASSWORD\\s+('|:)", jsonencode(try(c.environment, []))))
      ]) &&
      { for e in jsondecode(aws_ecs_task_definition.db_init.container_definitions)[0].environment : e.name => e.value }["CREATE_ROLES_SQL"] == file("db-init/create-roles.sql") &&
      !strcontains(upper({ for e in jsondecode(aws_ecs_task_definition.db_init.container_definitions)[0].environment : e.name => e.value }["CREATE_ROLES_SQL"]), "PASSWORD :") &&
      !strcontains(upper({ for e in jsondecode(aws_ecs_task_definition.db_init.container_definitions)[0].environment : e.name => e.value }["CREATE_ROLES_SQL"]), "\\GETENV MIGRATOR_PASSWORD") &&
      { for e in jsondecode(aws_ecs_task_definition.db_init.container_definitions)[2].environment : e.name => e.value }["ROLES_SQL"] == file("db-init/roles.sql") &&
      { for e in jsondecode(aws_ecs_task_definition.db_init.container_definitions)[0].environment : e.name => e.value }["PGHOST"] == "media-ops-platform-dev.abc123.eu-central-1.rds.amazonaws.com" &&
      { for e in jsondecode(aws_ecs_task_definition.db_init.container_definitions)[0].environment : e.name => e.value }["PGSSLMODE"] == "require" &&
      { for e in jsondecode(aws_ecs_task_definition.db_init.container_definitions)[1].environment : e.name => e.value } == { APP_ENV = "dev" }
    )
    error_message = "no secrets or CloudFront references; SQL passed via environment"
  }

  assert {
    condition     = sha256({ for e in jsondecode(aws_ecs_task_definition.db_init.container_definitions)[2].environment : e.name => e.value }["ROLES_SQL"]) == "576f16f2233b13d7b2c0009029f943a60e999fb00dafc977ba0852e259dcbad0"
    error_message = "db-init/roles.sql differs from the documented backend source; resync it and update docs/deployment/dev-database-init.md"
  }
}

run "cluster_logs_outputs" {
  command = plan

  assert {
    condition = (
      aws_ecs_cluster.this.name == "media-ops-platform-dev" &&
      [for s in aws_ecs_cluster.this.setting : s.value if s.name == "containerInsights"] == ["disabled"] &&
      aws_cloudwatch_log_group.db_init.retention_in_days == 7 &&
      output.ecs_cluster_name == "media-ops-platform-dev" &&
      output.db_init_log_group_name == "/ecs/media-ops-platform-dev/db-init" &&
      output.db_init_network_configuration == "awsvpcConfiguration={subnets=[subnet-0pub,subnet-0pub],securityGroups=[sg-0072e256cc3d93f41],assignPublicIp=ENABLED}"
    )
    error_message = "cluster, log group, outputs"
  }
}

run "execution_role_least_privilege" {
  command = plan

  assert {
    condition = (
      jsondecode(aws_iam_role.db_init_execution.assume_role_policy).Statement[0].Principal == { Service = "ecs-tasks.amazonaws.com" } &&
      jsondecode(aws_iam_role.db_init_execution.assume_role_policy).Statement[0].Condition.StringEquals["aws:SourceAccount"] == "099989192901"
    )
    error_message = "trust policy"
  }

  assert {
    condition = (
      { for s in jsondecode(aws_iam_role_policy.db_init_execution.policy).Statement : s.Sid => s.Resource } == {
        EcrAuthToken      = "*"
        EcrPullMediaApi   = "arn:aws:ecr:eu-central-1:099989192901:repository/media-api"
        WriteDbInitLogs   = "arn:aws:logs:eu-central-1:099989192901:log-group:/ecs/media-ops-platform-dev/db-init:log-stream:*"
        ReadDbInitSecrets = [var.app, var.master, var.migrator]
      } &&
      sort(flatten([for s in jsondecode(aws_iam_role_policy.db_init_execution.policy).Statement : s.Action])) == sort([
        "ecr:GetAuthorizationToken", "ecr:BatchGetImage", "ecr:GetDownloadUrlForLayer",
        "logs:CreateLogStream", "logs:PutLogEvents", "secretsmanager:GetSecretValue",
      ]) &&
      alltrue([for s in jsondecode(aws_iam_role_policy.db_init_execution.policy).Statement : s.Effect == "Allow"]) &&
      !strcontains(aws_iam_role_policy.db_init_execution.policy, "cloudfront") &&
      !strcontains(aws_iam_role_policy.db_init_execution.policy, "kms:")
    )
    error_message = "execution role must have exactly the minimal actions on the minimal resources"
  }
}

run "rejects_tag_image" {
  command = plan
  variables { db_init_image = "099989192901.dkr.ecr.eu-central-1.amazonaws.com/media-api:latest" }
  expect_failures = [var.db_init_image]
}

run "rejects_non_ecr_public_postgres" {
  command = plan
  variables { db_init_postgres_image = "docker.io/library/postgres@sha256:68e33adb18d9962952f00d5e3b8644305e10e375f98dd652bf6ee6a1836314ba" }
  expect_failures = [var.db_init_postgres_image]
}
