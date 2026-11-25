# Offline tests: mocked AWS provider, plan only, no credentials required.
#   cd infrastructure/terraform/modules/s3 && terraform init -backend=false && terraform test

mock_provider "aws" {}

variables {
  bucket_name  = "media-ops-platform-test-111111111111"
  project_name = "media-ops-platform"
  environment  = "test"
}

run "empty_list_creates_no_cors" {
  command = plan

  assert {
    condition     = length(aws_s3_bucket_cors_configuration.this) == 0
    error_message = "No CORS configuration may exist when no origins are configured."
  }

  assert {
    condition     = output.upload_cors_enabled == false
    error_message = "upload_cors_enabled must be false without origins."
  }
}

run "valid_origins_create_narrow_rule" {
  command = plan

  variables {
    upload_cors_allowed_origins = [
      "https://app.example.com",
      "https://player.dev.example.com:8443",
    ]
  }

  assert {
    condition     = length(aws_s3_bucket_cors_configuration.this) == 1
    error_message = "Exactly one CORS configuration expected."
  }

  assert {
    condition     = length(aws_s3_bucket_cors_configuration.this[0].cors_rule) == 1
    error_message = "Exactly one CORS rule expected."
  }

  assert {
    condition     = one(aws_s3_bucket_cors_configuration.this[0].cors_rule).id == "browser-source-uploads"
    error_message = "Unexpected rule ID."
  }

  assert {
    condition     = one(aws_s3_bucket_cors_configuration.this[0].cors_rule).allowed_methods == toset(["PUT"])
    error_message = "Only PUT may be allowed."
  }

  assert {
    condition     = one(aws_s3_bucket_cors_configuration.this[0].cors_rule).allowed_headers == toset(["Content-Type"])
    error_message = "Only the Content-Type header may be allowed."
  }

  assert {
    condition     = one(aws_s3_bucket_cors_configuration.this[0].cors_rule).allowed_origins == toset(["https://app.example.com", "https://player.dev.example.com:8443"])
    error_message = "Allowed origins must be exactly the configured list."
  }

  assert {
    condition     = length(coalesce(one(aws_s3_bucket_cors_configuration.this[0].cors_rule).expose_headers, toset([]))) == 0
    error_message = "No headers may be exposed."
  }

  assert {
    condition     = one(aws_s3_bucket_cors_configuration.this[0].cors_rule).max_age_seconds == 600
    error_message = "max_age_seconds must be 600."
  }

  assert {
    condition     = output.upload_cors_enabled == true
    error_message = "upload_cors_enabled must be true with origins."
  }
}

# --- rejected origins -------------------------------------------------------

run "rejects_wildcard_origin" {
  command = plan
  variables { upload_cors_allowed_origins = ["*"] }
  expect_failures = [var.upload_cors_allowed_origins]
}

run "rejects_wildcard_subdomain" {
  command = plan
  variables { upload_cors_allowed_origins = ["https://*.example.com"] }
  expect_failures = [var.upload_cors_allowed_origins]
}

run "rejects_http" {
  command = plan
  variables { upload_cors_allowed_origins = ["http://app.example.com"] }
  expect_failures = [var.upload_cors_allowed_origins]
}

run "rejects_trailing_slash" {
  command = plan
  variables { upload_cors_allowed_origins = ["https://app.example.com/"] }
  expect_failures = [var.upload_cors_allowed_origins]
}

run "rejects_path" {
  command = plan
  variables { upload_cors_allowed_origins = ["https://app.example.com/upload"] }
  expect_failures = [var.upload_cors_allowed_origins]
}

run "rejects_query" {
  command = plan
  variables { upload_cors_allowed_origins = ["https://app.example.com?x=1"] }
  expect_failures = [var.upload_cors_allowed_origins]
}

run "rejects_fragment" {
  command = plan
  variables { upload_cors_allowed_origins = ["https://app.example.com#x"] }
  expect_failures = [var.upload_cors_allowed_origins]
}

run "rejects_userinfo" {
  command = plan
  variables { upload_cors_allowed_origins = ["https://user@app.example.com"] }
  expect_failures = [var.upload_cors_allowed_origins]
}

run "rejects_uppercase_host" {
  command = plan
  variables { upload_cors_allowed_origins = ["https://App.Example.com"] }
  expect_failures = [var.upload_cors_allowed_origins]
}

run "rejects_bare_host" {
  command = plan
  variables { upload_cors_allowed_origins = ["app.example.com"] }
  expect_failures = [var.upload_cors_allowed_origins]
}

run "rejects_single_label_host" {
  command = plan
  variables { upload_cors_allowed_origins = ["https://localhost"] }
  expect_failures = [var.upload_cors_allowed_origins]
}

run "rejects_default_port" {
  command = plan
  variables { upload_cors_allowed_origins = ["https://app.example.com:443"] }
  expect_failures = [var.upload_cors_allowed_origins]
}

run "rejects_out_of_range_port" {
  command = plan
  variables { upload_cors_allowed_origins = ["https://app.example.com:70000"] }
  expect_failures = [var.upload_cors_allowed_origins]
}

run "rejects_empty_string" {
  command = plan
  variables { upload_cors_allowed_origins = [""] }
  expect_failures = [var.upload_cors_allowed_origins]
}

run "rejects_duplicates" {
  command = plan
  variables { upload_cors_allowed_origins = ["https://app.example.com", "https://app.example.com"] }
  expect_failures = [var.upload_cors_allowed_origins]
}

run "rejects_invalid_among_valid" {
  command = plan
  variables { upload_cors_allowed_origins = ["https://app.example.com", "https://evil.example.com/*"] }
  expect_failures = [var.upload_cors_allowed_origins]
}
