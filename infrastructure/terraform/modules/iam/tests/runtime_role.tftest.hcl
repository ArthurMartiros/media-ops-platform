# Offline tests: mocked AWS provider, plan only, no credentials required.
#   cd infrastructure/terraform/modules/iam && terraform init -backend=false && terraform test

mock_provider "aws" {}

variables {
  role_name         = "media-api-runtime-test"
  bucket_arn        = "arn:aws:s3:::media-ops-platform-test-111111111111"
  bucket_account_id = "111111111111"
  trust_policy_json = <<-EOT
    {
      "Version": "2012-10-17",
      "Statement": [{
        "Effect": "Allow",
        "Principal": { "Service": "ecs-tasks.amazonaws.com" },
        "Action": "sts:AssumeRole",
        "Condition": { "StringEquals": { "aws:SourceAccount": "111111111111" } }
      }]
    }
  EOT
}

run "upload_policy_is_least_privilege" {
  command = plan

  assert {
    condition     = length(jsondecode(aws_iam_role_policy.uploads.policy).Statement) == 1
    error_message = "Expected exactly one policy statement."
  }

  assert {
    condition     = toset(jsondecode(aws_iam_role_policy.uploads.policy).Statement[0].Action) == toset(["s3:PutObject", "s3:GetObject"])
    error_message = "Only s3:PutObject and s3:GetObject may be granted."
  }

  assert {
    condition     = jsondecode(aws_iam_role_policy.uploads.policy).Statement[0].Resource == "arn:aws:s3:::media-ops-platform-test-111111111111/uploads/*"
    error_message = "Access must be limited to the uploads/ prefix."
  }

  assert {
    condition     = jsondecode(aws_iam_role_policy.uploads.policy).Statement[0].Effect == "Allow"
    error_message = "Statement must be an Allow."
  }

  assert {
    condition     = jsondecode(aws_iam_role_policy.uploads.policy).Statement[0].Condition.StringEquals["s3:ResourceAccount"] == "111111111111"
    error_message = "Bucket account must be pinned with s3:ResourceAccount."
  }

  assert {
    condition     = aws_iam_role.this.assume_role_policy == var.trust_policy_json
    error_message = "Trust policy must be passed through unchanged."
  }

  assert {
    condition     = output.upload_objects_arn == "arn:aws:s3:::media-ops-platform-test-111111111111/uploads/*"
    error_message = "upload_objects_arn output is wrong."
  }
}

run "custom_upload_prefix" {
  command = plan

  variables {
    upload_prefix = "incoming/source"
  }

  assert {
    condition     = jsondecode(aws_iam_role_policy.uploads.policy).Statement[0].Resource == "arn:aws:s3:::media-ops-platform-test-111111111111/incoming/source/*"
    error_message = "Custom prefix not applied."
  }
}

run "rejects_prefix_overlapping_media" {
  command = plan

  variables {
    upload_prefix = "media/uploads"
  }

  expect_failures = [aws_iam_role_policy.uploads]
}

run "rejects_prefix_with_slashes" {
  command = plan

  variables {
    upload_prefix = "/uploads/"
  }

  expect_failures = [var.upload_prefix]
}

run "rejects_object_arn_as_bucket" {
  command = plan

  variables {
    bucket_arn = "arn:aws:s3:::media-ops-platform-test-111111111111/*"
  }

  expect_failures = [var.bucket_arn]
}

run "rejects_wildcard_trust" {
  command = plan

  variables {
    trust_policy_json = "{\"Version\":\"2012-10-17\",\"Statement\":[{\"Effect\":\"Allow\",\"Principal\":{\"AWS\":\"*\"},\"Action\":\"sts:AssumeRole\"}]}"
  }

  expect_failures = [var.trust_policy_json]
}

run "rejects_bare_wildcard_principal" {
  command = plan

  variables {
    trust_policy_json = "{\"Version\":\"2012-10-17\",\"Statement\":{\"Effect\":\"Allow\",\"Principal\":\"*\",\"Action\":\"sts:AssumeRole\"}}"
  }

  expect_failures = [var.trust_policy_json]
}

run "rejects_invalid_trust_json" {
  command = plan

  variables {
    trust_policy_json = "not json"
  }

  expect_failures = [var.trust_policy_json]
}

run "permissions_boundary_passthrough" {
  command = plan

  variables {
    permissions_boundary_arn = "arn:aws:iam::111111111111:policy/TestBoundary"
  }

  assert {
    condition     = aws_iam_role.this.permissions_boundary == "arn:aws:iam::111111111111:policy/TestBoundary" && output.permissions_boundary_arn == "arn:aws:iam::111111111111:policy/TestBoundary"
    error_message = "permissions_boundary_arn must be set on the role and exposed as an output"
  }

  assert {
    condition     = output.assume_role_policy == var.trust_policy_json
    error_message = "assume_role_policy output must be the applied trust policy"
  }
}
