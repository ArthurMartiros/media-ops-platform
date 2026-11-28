# Amazon Cognito user pool and public app client for media-api (dev).
#
# media-api validates Cognito ACCESS tokens: JWT_AUDIENCE_CLAIM=client_id,
# JWT_AUDIENCE=<app client ID>, JWT_ISSUER / JWT_JWKS_URL from the outputs.
# Users are created by administrators only, and each user's `sub` must be
# registered in the media-api `users` table before the API authorizes them.
#
# No domain, hosted UI, OAuth flows, resource server, custom scopes, identity
# pool or Lambda triggers. Runbook: docs/deployment/dev-cognito.md

resource "aws_cognito_user_pool" "this" {
  name           = "${var.project_name}-${var.environment}"
  user_pool_tier = "LITE"

  # Destroy needs an apply with "INACTIVE" first: the provider does not
  # switch protection off before DeleteUserPool.
  deletion_protection = "ACTIVE"

  username_attributes      = ["email"]
  auto_verified_attributes = ["email"]

  # Immutable (forces a new pool, and new user `sub`s): set before creation.
  username_configuration {
    case_sensitive = false
  }

  admin_create_user_config {
    allow_admin_create_user_only = true
  }

  password_policy {
    minimum_length                   = 12
    require_lowercase                = true
    require_uppercase                = true
    require_numbers                  = true
    require_symbols                  = true
    temporary_password_validity_days = 3
  }

  account_recovery_setting {
    recovery_mechanism {
      name     = "verified_email"
      priority = 1
    }
  }

  mfa_configuration = "OPTIONAL"
  software_token_mfa_configuration {
    enabled = true
  }

  # email_configuration omitted: Cognito default sender (COGNITO_DEFAULT).
}

resource "aws_cognito_user_pool_client" "api" {
  name         = "media-api-dev"
  user_pool_id = aws_cognito_user_pool.this.id

  # Public client: no secret (client_secret is never output).
  generate_secret = false

  # USER_PASSWORD_AUTH enables CLI testing (aws cognito-idp initiate-auth);
  # it prints tokens to the terminal, see the runbook.
  explicit_auth_flows = [
    "ALLOW_USER_SRP_AUTH",
    "ALLOW_USER_PASSWORD_AUTH",
    "ALLOW_REFRESH_TOKEN_AUTH",
  ]

  prevent_user_existence_errors        = "ENABLED"
  enable_token_revocation              = true
  allowed_oauth_flows_user_pool_client = false

  # Explicit lists: the defaults let users read all standard attributes and
  # change all attributes themselves, including their sign-in email.
  # write_attributes is deliberately non-empty (empty-list handling is not
  # documented); administrators can still change email.
  read_attributes  = ["email", "email_verified"]
  write_attributes = ["name"]

  access_token_validity  = 60
  id_token_validity      = 60
  refresh_token_validity = 30
  token_validity_units {
    access_token  = "minutes"
    id_token      = "minutes"
    refresh_token = "days"
  }
}

locals {
  # Exact Cognito issuer (the `iss` claim) for this pool.
  cognito_issuer = "https://cognito-idp.${var.aws_region}.amazonaws.com/${aws_cognito_user_pool.this.id}"
}
