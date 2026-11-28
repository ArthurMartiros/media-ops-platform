# Offline test (mock providers, plan only): media-api ECS task definition,
# execution and task roles, and log group (api.tf). All IDs and ARNs below
# are test placeholders.
#
# Not run by CI (CI runs `terraform test` for modules only). Run locally with
# a backend-less init, for example:
#   terraform init -backend=false && terraform test -filter=tests/api.tftest.hcl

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
  override_resource {
    target          = aws_secretsmanager_secret.db["app"]
    override_during = plan
    values          = { arn = "arn:aws:secretsmanager:eu-central-1:099989192901:secret:media-ops-platform/dev/media-api/db-app-ApPaPp" }
  }
  override_resource {
    target          = aws_secretsmanager_secret.db["migrator"]
    override_during = plan
    values          = { arn = "arn:aws:secretsmanager:eu-central-1:099989192901:secret:media-ops-platform/dev/media-api/db-migrator-MiGrAt" }
  }
  override_resource {
    target          = aws_secretsmanager_secret.cloudfront_private_key
    override_during = plan
    values          = { arn = "arn:aws:secretsmanager:eu-central-1:099989192901:secret:media-ops-platform/dev/media-api/cloudfront-private-key-CfKeY1" }
  }
  override_resource {
    target          = aws_cloudwatch_log_group.db_init
    override_during = plan
    values          = { arn = "arn:aws:logs:eu-central-1:099989192901:log-group:/ecs/media-ops-platform-dev/db-init" }
  }
  override_resource {
    target          = aws_cloudwatch_log_group.api
    override_during = plan
    values          = { arn = "arn:aws:logs:eu-central-1:099989192901:log-group:/ecs/media-ops-platform-dev/api" }
  }
  override_resource {
    target          = module.s3.aws_s3_bucket.this
    override_during = plan
    values = {
      id  = "media-ops-platform-dev-099989192901"
      arn = "arn:aws:s3:::media-ops-platform-dev-099989192901"
    }
  }
  override_resource {
    target          = module.cloudfront.aws_cloudfront_distribution.this
    override_during = plan
    values          = { domain_name = "d111111abcdef8.cloudfront.net" }
  }
  override_resource {
    target          = module.cloudfront.aws_cloudfront_public_key.this
    override_during = plan
    values          = { id = "K2JCJMDEHXQW5F" }
  }
  override_resource {
    target          = aws_cognito_user_pool.this
    override_during = plan
    values = {
      id  = "eu-central-1_TestPool1"
      arn = "arn:aws:cognito-idp:eu-central-1:099989192901:userpool/eu-central-1_TestPool1"
    }
  }
  override_resource {
    target          = aws_cognito_user_pool_client.api
    override_during = plan
    values          = { id = "testclientid0000000000000" }
  }
  override_resource {
    target          = aws_iam_role.api_execution
    override_during = plan
    values = {
      arn = "arn:aws:iam::099989192901:role/media-ops-platform-dev-api-execution"
      id  = "media-ops-platform-dev-api-execution"
    }
  }
  override_resource {
    target          = module.api_task_role.aws_iam_role.this
    override_during = plan
    values = {
      arn = "arn:aws:iam::099989192901:role/media-ops-platform-dev-api-task"
      id  = "media-ops-platform-dev-api-task"
    }
  }
  override_resource {
    target          = aws_iam_role.db_init_execution
    override_during = plan
    values          = { arn = "arn:aws:iam::099989192901:role/media-ops-platform-dev-db-init-execution" }
  }
  override_resource {
    target          = aws_iam_role.register_user_execution
    override_during = plan
    values          = { arn = "arn:aws:iam::099989192901:role/media-ops-platform-dev-register-user-execution" }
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
      aws_ecs_task_definition.api.family == "media-api" &&
      aws_ecs_task_definition.api.requires_compatibilities == toset(["FARGATE"]) &&
      aws_ecs_task_definition.api.network_mode == "awsvpc" &&
      aws_ecs_task_definition.api.cpu == "256" &&
      aws_ecs_task_definition.api.memory == "512" &&
      aws_ecs_task_definition.api.runtime_platform[0].cpu_architecture == "X86_64"
    )
    error_message = "Fargate awsvpc task family media-api, 256 CPU / 512 MiB, X86_64"
  }

  assert {
    condition = (
      aws_ecs_task_definition.api.skip_destroy == true &&
      !coalesce(aws_ecs_task_definition.db_init.skip_destroy, false)
    )
    error_message = "the API task definition keeps superseded revisions (skip_destroy); DB-init does not"
  }

  assert {
    condition = (
      aws_ecs_task_definition.api.execution_role_arn == "arn:aws:iam::099989192901:role/media-ops-platform-dev-api-execution" &&
      aws_ecs_task_definition.api.task_role_arn == "arn:aws:iam::099989192901:role/media-ops-platform-dev-api-task"
    )
    error_message = "separate API execution and task roles"
  }

  assert {
    condition = (
      length(jsondecode(aws_ecs_task_definition.api.container_definitions)) == 1 &&
      jsondecode(aws_ecs_task_definition.api.container_definitions)[0].name == "media-api" &&
      jsondecode(aws_ecs_task_definition.api.container_definitions)[0].essential == true &&
      jsondecode(aws_ecs_task_definition.api.container_definitions)[0].image == var.api_image &&
      can(regex("@sha256:[0-9a-f]{64}$", jsondecode(aws_ecs_task_definition.api.container_definitions)[0].image))
    )
    error_message = "one essential container running the digest-pinned media-api image"
  }

  assert {
    condition     = jsondecode(aws_ecs_task_definition.api.container_definitions)[0].portMappings == [{ containerPort = 8080, hostPort = 8080, protocol = "tcp" }]
    error_message = "container port 8080/tcp only"
  }

  assert {
    condition = (
      jsondecode(aws_ecs_task_definition.api.container_definitions)[0].readonlyRootFilesystem == true &&
      jsondecode(aws_ecs_task_definition.api.container_definitions)[0].linuxParameters.capabilities.drop == ["ALL"] &&
      jsondecode(aws_ecs_task_definition.api.container_definitions)[0].linuxParameters.capabilities.add == [] &&
      !can(jsondecode(aws_ecs_task_definition.api.container_definitions)[0].user)
    )
    error_message = "read-only root filesystem, all capabilities dropped, image's nonroot user kept"
  }

  assert {
    condition = jsondecode(aws_ecs_task_definition.api.container_definitions)[0].healthCheck == {
      command     = ["CMD", "/usr/local/bin/media-api", "healthcheck"]
      interval    = 30
      timeout     = 5
      retries     = 3
      startPeriod = 15
    }
    error_message = "health check uses the image's own healthcheck subcommand"
  }
}

run "configuration_and_secrets" {
  command = plan

  assert {
    condition = (
      jsondecode(aws_ecs_task_definition.api.container_definitions)[0].secrets == [
        { name = "DATABASE_URL", valueFrom = "arn:aws:secretsmanager:eu-central-1:099989192901:secret:media-ops-platform/dev/media-api/db-app-ApPaPp:database_url::" },
      ]
    )
    error_message = "the only injected secret is DATABASE_URL from the db-app secret"
  }

  assert {
    condition = (
      !strcontains(aws_ecs_task_definition.api.container_definitions, "db-migrator") &&
      !strcontains(aws_ecs_task_definition.api.container_definitions, "rds!db") &&
      !strcontains(aws_ecs_task_definition.api.container_definitions, "BEGIN") &&
      !contains([for e in jsondecode(aws_ecs_task_definition.api.container_definitions)[0].environment : e.name], "DATABASE_URL") &&
      length([for e in jsondecode(aws_ecs_task_definition.api.container_definitions)[0].environment : e.name if strcontains(e.name, "PASSWORD")]) == 0
    )
    error_message = "no migrator/master secret, key material, DATABASE_URL or password in plaintext environment"
  }

  assert {
    condition = (
      { for e in jsondecode(aws_ecs_task_definition.api.container_definitions)[0].environment : e.name => e.value } == {
        APP_ENV                       = "dev"
        APP_PORT                      = "8080"
        APP_STORAGE_DRIVER            = "postgres"
        AWS_REGION                    = "eu-central-1"
        JWT_ISSUER                    = "https://cognito-idp.eu-central-1.amazonaws.com/eu-central-1_TestPool1"
        JWT_JWKS_URL                  = "https://cognito-idp.eu-central-1.amazonaws.com/eu-central-1_TestPool1/.well-known/jwks.json"
        JWT_AUDIENCE                  = "testclientid0000000000000"
        JWT_AUDIENCE_CLAIM            = "client_id"
        CLOUDFRONT_DOMAIN             = "d111111abcdef8.cloudfront.net"
        CLOUDFRONT_PUBLIC_KEY_ID      = "K2JCJMDEHXQW5F"
        CLOUDFRONT_PRIVATE_KEY_SOURCE = "secretsmanager"
        AWS_SECRET_NAME               = "arn:aws:secretsmanager:eu-central-1:099989192901:secret:media-ops-platform/dev/media-api/cloudfront-private-key-CfKeY1"
        OBJECT_STORE_DRIVER           = "s3"
        S3_BUCKET                     = "media-ops-platform-dev-099989192901"
        S3_UPLOAD_PREFIX              = "uploads"
        S3_EXPECTED_BUCKET_OWNER      = "099989192901"
      }
    )
    error_message = "exact environment: Cognito JWT, CloudFront, S3 uploads (identifiers only)"
  }
}

run "logs" {
  command = plan

  assert {
    condition = (
      aws_cloudwatch_log_group.api.name == "/ecs/media-ops-platform-dev/api" &&
      aws_cloudwatch_log_group.api.retention_in_days == 14
    )
    error_message = "API log group /ecs/media-ops-platform-dev/api with 14-day retention"
  }

  assert {
    condition = jsondecode(aws_ecs_task_definition.api.container_definitions)[0].logConfiguration == {
      logDriver = "awslogs"
      options = {
        awslogs-group         = "/ecs/media-ops-platform-dev/api"
        awslogs-region        = "eu-central-1"
        awslogs-stream-prefix = "api"
      }
    }
    error_message = "awslogs to the API log group, stream prefix api"
  }
}

run "execution_role" {
  command = plan

  assert {
    condition = (
      aws_iam_role.api_execution.name == "media-ops-platform-dev-api-execution" &&
      aws_iam_role.api_execution.permissions_boundary == "arn:aws:iam::099989192901:policy/MediaOpsDevApiExecutionBoundary"
    )
    error_message = "execution role name and MediaOpsDevApiExecutionBoundary"
  }

  assert {
    condition = jsondecode(aws_iam_role.api_execution.assume_role_policy) == {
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
    error_message = "trust ecs-tasks.amazonaws.com with SourceAccount and SourceArn"
  }

  assert {
    condition = jsondecode(aws_iam_role_policy.api_execution.policy) == {
      Version = "2012-10-17"
      Statement = [
        {
          Sid      = "EcrAuthToken"
          Effect   = "Allow"
          Action   = "ecr:GetAuthorizationToken"
          Resource = "*"
        },
        {
          Sid      = "EcrPullMediaApi"
          Effect   = "Allow"
          Action   = ["ecr:BatchCheckLayerAvailability", "ecr:BatchGetImage", "ecr:GetDownloadUrlForLayer"]
          Resource = "arn:aws:ecr:eu-central-1:099989192901:repository/media-api"
        },
        {
          Sid      = "WriteApiLogs"
          Effect   = "Allow"
          Action   = ["logs:CreateLogStream", "logs:PutLogEvents"]
          Resource = "arn:aws:logs:eu-central-1:099989192901:log-group:/ecs/media-ops-platform-dev/api:log-stream:*"
        },
        {
          Sid      = "ReadDbAppSecret"
          Effect   = "Allow"
          Action   = "secretsmanager:GetSecretValue"
          Resource = "arn:aws:secretsmanager:eu-central-1:099989192901:secret:media-ops-platform/dev/media-api/db-app-ApPaPp"
        },
      ]
    }
    error_message = "execution policy: media-api ECR pull, API log streams, db-app secret only"
  }

  assert {
    condition = (
      toset(one([for st in jsondecode(aws_iam_role_policy.api_execution.policy).Statement : st.Action if st.Sid == "EcrPullMediaApi"])) ==
      toset(["ecr:BatchCheckLayerAvailability", "ecr:BatchGetImage", "ecr:GetDownloadUrlForLayer"]) &&
      one([for st in jsondecode(aws_iam_role_policy.api_execution.policy).Statement : st.Resource if st.Sid == "EcrPullMediaApi"]) ==
      "arn:aws:ecr:eu-central-1:099989192901:repository/media-api"
    )
    error_message = "EcrPullMediaApi grants exactly BatchCheckLayerAvailability, BatchGetImage and GetDownloadUrlForLayer on the media-api repository"
  }
}

run "task_role" {
  command = plan

  # The upload policy itself is tested in modules/iam/tests (exact actions,
  # uploads/* resource, s3:ResourceAccount); here the wiring is checked.
  assert {
    condition = (
      module.api_task_role.role_name == "media-ops-platform-dev-api-task" &&
      module.api_task_role.permissions_boundary_arn == "arn:aws:iam::099989192901:policy/MediaOpsDevApiTaskBoundary" &&
      module.api_task_role.assume_role_policy == aws_iam_role.api_execution.assume_role_policy
    )
    error_message = "task role name, MediaOpsDevApiTaskBoundary and the same ECS trust policy"
  }

  assert {
    condition     = module.api_task_role.upload_objects_arn == "arn:aws:s3:::media-ops-platform-dev-099989192901/uploads/*"
    error_message = "S3 access limited to the media bucket's uploads/* prefix"
  }

  assert {
    condition = jsondecode(aws_iam_role_policy.api_task_cloudfront_key.policy) == {
      Version = "2012-10-17"
      Statement = [{
        Sid      = "ReadCloudFrontPrivateKey"
        Effect   = "Allow"
        Action   = "secretsmanager:GetSecretValue"
        Resource = "arn:aws:secretsmanager:eu-central-1:099989192901:secret:media-ops-platform/dev/media-api/cloudfront-private-key-CfKeY1"
      }]
    }
    error_message = "task role reads only the CloudFront private-key secret"
  }

  assert {
    condition     = aws_iam_role_policy.api_task_cloudfront_key.role == "media-ops-platform-dev-api-task"
    error_message = "CloudFront key policy is attached to the task role, not the execution role"
  }
}

run "boundaries_follow_variables" {
  command = plan

  variables {
    api_execution_boundary_arn = "arn:aws:iam::099989192901:policy/boundaries/OtherExec"
    api_task_boundary_arn      = "arn:aws:iam::099989192901:policy/boundaries/OtherTask"
  }

  assert {
    condition = (
      aws_iam_role.api_execution.permissions_boundary == var.api_execution_boundary_arn &&
      module.api_task_role.permissions_boundary_arn == var.api_task_boundary_arn
    )
    error_message = "boundaries must come from the variables"
  }
}

run "rejects_aws_managed_boundaries" {
  command = plan

  variables {
    api_execution_boundary_arn = "arn:aws:iam::aws:policy/AdministratorAccess"
    api_task_boundary_arn      = "arn:aws:iam::099989192901:role/NotAPolicy"
  }

  expect_failures = [var.api_execution_boundary_arn, var.api_task_boundary_arn]
}

run "other_tasks_unchanged" {
  command = plan

  assert {
    condition = (
      aws_ecs_task_definition.db_init.execution_role_arn == "arn:aws:iam::099989192901:role/media-ops-platform-dev-db-init-execution" &&
      aws_ecs_task_definition.register_user.execution_role_arn == "arn:aws:iam::099989192901:role/media-ops-platform-dev-register-user-execution" &&
      aws_cloudwatch_log_group.db_init.retention_in_days == 7
    )
    error_message = "DB-init and register-user tasks keep their own roles and log group"
  }
}
