# Offline test (mock providers, plan only): rendered DB-init SQL and credential versioning
# (db_credentials_version validation).
#
# Run by CI (terraform-ci.yml, dev-tests job). Locally:
#   terraform init -backend=false && terraform test -filter=tests/m32.tftest.hcl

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
      master_user_secret = [{ secret_arn = "arn:aws:secretsmanager:eu-central-1:099989192901:secret:rds!db-x", kms_key_id = "k", secret_status = "active" }]
    }
  }
  override_resource {
    target          = aws_secretsmanager_secret.db
    override_during = plan
    values          = { arn = "arn:aws:secretsmanager:eu-central-1:099989192901:secret:db" }
  }
  override_resource {
    target          = aws_secretsmanager_secret.cloudfront_private_key
    override_during = plan
    values          = { arn = "arn:aws:secretsmanager:eu-central-1:099989192901:secret:cf" }
  }
}

# Image variables have no defaults (release.auto.tfvars sets them in real
# plans). Distinct test digests show which task uses which variable.
variables {
  db_init_image = "099989192901.dkr.ecr.eu-central-1.amazonaws.com/media-api@sha256:1111111111111111111111111111111111111111111111111111111111111111"
  api_image     = "099989192901.dkr.ecr.eu-central-1.amazonaws.com/media-api@sha256:2222222222222222222222222222222222222222222222222222222222222222"
}

run "m32_rendered" {
  command = plan

  assert {
    condition = (
      aws_secretsmanager_secret.db["app"].name == "media-ops-platform/dev/media-api/db-app" &&
      aws_secretsmanager_secret.db["migrator"].name == "media-ops-platform/dev/media-api/db-migrator" &&
      aws_secretsmanager_secret.cloudfront_private_key.name == "media-ops-platform/dev/media-api/cloudfront-private-key" &&
      aws_secretsmanager_secret.db["app"].recovery_window_in_days == 7 &&
      aws_secretsmanager_secret.cloudfront_private_key.recovery_window_in_days == 7
    )
    error_message = "secret names / recovery window"
  }

  assert {
    condition = alltrue([
      for k, v in aws_secretsmanager_secret_version.db :
      v.secret_string_wo_version == 1 && v.secret_string == null && v.secret_string_wo == null && v.secret_binary == null
    ]) && length(aws_secretsmanager_secret_version.db) == 2
    error_message = "secret versions must be write-only (no value in plan/state), version 1"
  }

  assert {
    condition = (
      module.rds.endpoint == "media-ops-platform-dev.abc123.eu-central-1.rds.amazonaws.com" &&
      output.rds_port == 5432 && output.rds_db_name == "media_api" &&
      output.rds_master_secret_arn == "arn:aws:secretsmanager:eu-central-1:099989192901:secret:rds!db-x" &&
      output.db_app_secret_arn != null && output.db_migrator_secret_arn != null &&
      output.cloudfront_private_key_secret_arn == "arn:aws:secretsmanager:eu-central-1:099989192901:secret:cf"
    )
    error_message = "outputs"
  }

  assert {
    condition = (
      module.rds.endpoint != null &&
      output.rds_endpoint == "media-ops-platform-dev.abc123.eu-central-1.rds.amazonaws.com"
    )
    error_message = "endpoint output"
  }
}

run "rejects_bad_credentials_version" {
  command = plan
  variables { db_credentials_version = 0 }
  expect_failures = [var.db_credentials_version]
}
