# Offline test (mock providers, plan only): the DB-init migrate image and the
# API image are independent variables (db_init_image, api_image), each
# strictly validated, each scoping its own execution role's ECR pull.
#
# Not run by CI's module job; CI's dev-tests job runs it. Locally:
#   terraform init -backend=false && terraform test -filter=tests/images.tftest.hcl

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

variables {
  db_init_image = "099989192901.dkr.ecr.eu-central-1.amazonaws.com/media-api@sha256:1111111111111111111111111111111111111111111111111111111111111111"
  api_image     = "099989192901.dkr.ecr.eu-central-1.amazonaws.com/media-api@sha256:2222222222222222222222222222222222222222222222222222222222222222"
}

run "each_task_uses_its_own_image" {
  command = plan

  assert {
    condition = (
      one([for c in jsondecode(aws_ecs_task_definition.db_init.container_definitions) : c.image if c.name == "migrate"]) == var.db_init_image &&
      jsondecode(aws_ecs_task_definition.api.container_definitions)[0].image == var.api_image
    )
    error_message = "migrate runs db_init_image; the API container runs api_image"
  }

  assert {
    condition = (
      !strcontains(aws_ecs_task_definition.db_init.container_definitions, "sha256:2222") &&
      !strcontains(aws_ecs_task_definition.api.container_definitions, "sha256:1111")
    )
    error_message = "neither task definition may use the other's image"
  }
}

run "ecr_pull_scope_follows_each_image" {
  command = plan

  variables {
    api_image = "099989192901.dkr.ecr.eu-central-1.amazonaws.com/media-api-next@sha256:2222222222222222222222222222222222222222222222222222222222222222"
  }

  assert {
    condition = (
      one([for s in jsondecode(aws_iam_role_policy.api_execution.policy).Statement : s.Resource if s.Sid == "EcrPullMediaApi"]) ==
      "arn:aws:ecr:eu-central-1:099989192901:repository/media-api-next" &&
      one([for s in jsondecode(aws_iam_role_policy.db_init_execution.policy).Statement : s.Resource if s.Sid == "EcrPullMediaApi"]) ==
      "arn:aws:ecr:eu-central-1:099989192901:repository/media-api"
    )
    error_message = "each execution role may pull only from its own image's repository"
  }
}

run "rejects_api_image_by_tag" {
  command = plan

  variables {
    api_image = "099989192901.dkr.ecr.eu-central-1.amazonaws.com/media-api:latest"
  }

  expect_failures = [var.api_image]
}

run "rejects_db_init_image_by_tag" {
  command = plan

  variables {
    db_init_image = "099989192901.dkr.ecr.eu-central-1.amazonaws.com/media-api:0123456789abcdef0123456789abcdef01234567"
  }

  expect_failures = [var.db_init_image]
}

run "rejects_non_private_ecr_api_image" {
  command = plan

  variables {
    api_image = "public.ecr.aws/docker/library/postgres@sha256:2222222222222222222222222222222222222222222222222222222222222222"
  }

  expect_failures = [var.api_image]
}

run "rejects_short_or_uppercase_digest" {
  command = plan

  variables {
    db_init_image = "099989192901.dkr.ecr.eu-central-1.amazonaws.com/media-api@sha256:ABCDEF"
  }

  expect_failures = [var.db_init_image]
}
