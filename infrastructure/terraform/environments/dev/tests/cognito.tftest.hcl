# Offline test (mock providers, plan only): Cognito user pool, app client and
# outputs (cognito.tf). The pool and client IDs below are test placeholders.
#
# Not run by CI (CI runs `terraform test` for modules only). Run locally with
# a backend-less init, for example:
#   terraform init -backend=false && terraform test -filter=tests/cognito.tftest.hcl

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
}

# Image variables have no defaults (release.auto.tfvars sets them in real
# plans). Distinct test digests show which task uses which variable.
variables {
  db_init_image = "099989192901.dkr.ecr.eu-central-1.amazonaws.com/media-api@sha256:1111111111111111111111111111111111111111111111111111111111111111"
  api_image     = "099989192901.dkr.ecr.eu-central-1.amazonaws.com/media-api@sha256:2222222222222222222222222222222222222222222222222222222222222222"
}

run "user_pool_settings" {
  command = plan

  assert {
    condition = (
      aws_cognito_user_pool.this.name == "media-ops-platform-dev" &&
      aws_cognito_user_pool.this.user_pool_tier == "LITE" &&
      aws_cognito_user_pool.this.deletion_protection == "ACTIVE"
    )
    error_message = "pool name, LITE tier and ACTIVE deletion protection"
  }

  assert {
    condition = (
      aws_cognito_user_pool.this.username_attributes == toset(["email"]) &&
      aws_cognito_user_pool.this.auto_verified_attributes == toset(["email"]) &&
      length(coalesce(aws_cognito_user_pool.this.alias_attributes, toset([]))) == 0 &&
      aws_cognito_user_pool.this.username_configuration[0].case_sensitive == false
    )
    error_message = "email usernames, email auto-verification, case-insensitive usernames"
  }

  assert {
    condition     = aws_cognito_user_pool.this.admin_create_user_config[0].allow_admin_create_user_only == true
    error_message = "only administrators may create users (no self sign-up)"
  }

  assert {
    condition = (
      aws_cognito_user_pool.this.password_policy[0].minimum_length == 12 &&
      aws_cognito_user_pool.this.password_policy[0].require_lowercase == true &&
      aws_cognito_user_pool.this.password_policy[0].require_uppercase == true &&
      aws_cognito_user_pool.this.password_policy[0].require_numbers == true &&
      aws_cognito_user_pool.this.password_policy[0].require_symbols == true &&
      aws_cognito_user_pool.this.password_policy[0].temporary_password_validity_days == 3
    )
    error_message = "password policy: 12 characters, all classes, 3-day temporary passwords"
  }

  assert {
    condition = (
      aws_cognito_user_pool.this.account_recovery_setting[0].recovery_mechanism ==
      toset([{ name = "verified_email", priority = 1 }])
    )
    error_message = "account recovery by verified email only"
  }

  assert {
    condition = (
      aws_cognito_user_pool.this.mfa_configuration == "OPTIONAL" &&
      aws_cognito_user_pool.this.software_token_mfa_configuration[0].enabled == true &&
      length(aws_cognito_user_pool.this.sms_configuration) == 0
    )
    error_message = "MFA OPTIONAL with software TOTP, no SMS"
  }

  assert {
    condition = (
      length(aws_cognito_user_pool.this.email_configuration) == 0 &&
      length(aws_cognito_user_pool.this.lambda_config) == 0
    )
    error_message = "default Cognito email sender; no Lambda triggers"
  }
}

run "app_client_settings" {
  command = plan

  assert {
    condition = (
      aws_cognito_user_pool_client.api.name == "media-api-dev" &&
      aws_cognito_user_pool_client.api.user_pool_id == "eu-central-1_TestPool1" &&
      aws_cognito_user_pool_client.api.generate_secret == false
    )
    error_message = "public client media-api-dev on this pool, without a secret"
  }

  assert {
    condition = aws_cognito_user_pool_client.api.explicit_auth_flows == toset([
      "ALLOW_USER_SRP_AUTH",
      "ALLOW_USER_PASSWORD_AUTH",
      "ALLOW_REFRESH_TOKEN_AUTH",
    ])
    error_message = "exactly the three approved auth flows"
  }

  assert {
    condition = (
      aws_cognito_user_pool_client.api.prevent_user_existence_errors == "ENABLED" &&
      aws_cognito_user_pool_client.api.enable_token_revocation == true
    )
    error_message = "user-existence errors hidden; token revocation enabled"
  }

  assert {
    condition = (
      aws_cognito_user_pool_client.api.allowed_oauth_flows_user_pool_client == false &&
      length(coalesce(aws_cognito_user_pool_client.api.allowed_oauth_flows, toset([]))) == 0 &&
      length(coalesce(aws_cognito_user_pool_client.api.callback_urls, toset([]))) == 0
    )
    error_message = "OAuth disabled: no OAuth flows or callback URLs"
  }

  assert {
    condition = (
      aws_cognito_user_pool_client.api.read_attributes == toset(["email", "email_verified"]) &&
      aws_cognito_user_pool_client.api.write_attributes == toset(["name"])
    )
    error_message = "least-privilege attribute permissions (users cannot change their email)"
  }

  assert {
    condition = (
      aws_cognito_user_pool_client.api.access_token_validity == 60 &&
      aws_cognito_user_pool_client.api.id_token_validity == 60 &&
      aws_cognito_user_pool_client.api.refresh_token_validity == 30 &&
      aws_cognito_user_pool_client.api.token_validity_units[0].access_token == "minutes" &&
      aws_cognito_user_pool_client.api.token_validity_units[0].id_token == "minutes" &&
      aws_cognito_user_pool_client.api.token_validity_units[0].refresh_token == "days"
    )
    error_message = "access/ID tokens 60 minutes, refresh tokens 30 days"
  }
}

run "outputs" {
  command = plan

  assert {
    condition = (
      output.cognito_user_pool_id == "eu-central-1_TestPool1" &&
      output.cognito_user_pool_arn == "arn:aws:cognito-idp:eu-central-1:099989192901:userpool/eu-central-1_TestPool1" &&
      output.cognito_app_client_id == "testclientid0000000000000"
    )
    error_message = "pool ID, pool ARN and app client ID outputs"
  }

  assert {
    condition = (
      output.cognito_issuer == "https://cognito-idp.eu-central-1.amazonaws.com/eu-central-1_TestPool1" &&
      output.cognito_jwks_url == "https://cognito-idp.eu-central-1.amazonaws.com/eu-central-1_TestPool1/.well-known/jwks.json"
    )
    error_message = "issuer and JWKS URL must use the exact Cognito issuer format"
  }
}

run "issuer_follows_region" {
  command = plan

  variables {
    aws_region = "eu-west-1"
  }

  assert {
    condition     = output.cognito_issuer == "https://cognito-idp.eu-west-1.amazonaws.com/eu-central-1_TestPool1"
    error_message = "issuer must be built from var.aws_region and the pool ID"
  }
}
