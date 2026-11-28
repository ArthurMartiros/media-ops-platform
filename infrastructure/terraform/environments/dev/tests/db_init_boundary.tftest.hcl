# Offline test (mock providers, plan only): the media-api-db-init execution
# role carries the administrator-managed permissions boundary.
#
# Not run by CI (CI runs `terraform test` for modules only). Run locally with
# a backend-less init, for example:
#   terraform init -backend=false && terraform test -filter=tests/db_init_boundary.tftest.hcl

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
    target          = aws_secretsmanager_secret.db
    override_during = plan
    values          = { arn = "arn:aws:secretsmanager:eu-central-1:099989192901:secret:db-test-XXXXXX" }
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
}

run "execution_role_uses_default_boundary" {
  command = plan

  assert {
    condition     = aws_iam_role.db_init_execution.permissions_boundary == "arn:aws:iam::099989192901:policy/MediaOpsDevDbInitExecutionBoundary"
    error_message = "db-init execution role must use the MediaOpsDevDbInitExecutionBoundary permissions boundary"
  }

  assert {
    condition     = aws_iam_role.db_init_execution.name == "media-ops-platform-dev-db-init-execution"
    error_message = "boundary must be on the media-ops-platform-dev-db-init-execution role"
  }
}

run "execution_role_follows_configured_boundary" {
  command = plan

  variables {
    db_init_execution_boundary_arn = "arn:aws:iam::099989192901:policy/boundaries/OtherBoundary"
  }

  assert {
    condition     = aws_iam_role.db_init_execution.permissions_boundary == var.db_init_execution_boundary_arn
    error_message = "permissions_boundary must come from var.db_init_execution_boundary_arn"
  }
}

run "rejects_non_policy_arn" {
  command = plan

  variables {
    db_init_execution_boundary_arn = "arn:aws:iam::099989192901:role/MediaOpsDevDbInitExecutionBoundary"
  }

  expect_failures = [var.db_init_execution_boundary_arn]
}

run "rejects_aws_managed_policy_arn" {
  command = plan

  variables {
    db_init_execution_boundary_arn = "arn:aws:iam::aws:policy/AdministratorAccess"
  }

  expect_failures = [var.db_init_execution_boundary_arn]
}
