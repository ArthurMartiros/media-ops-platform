# Offline tests: mocked AWS provider, plan only, no credentials required.
#   cd infrastructure/terraform/modules/s3 && terraform init -backend=false && terraform test

mock_provider "aws" {}

variables {
  bucket_name  = "media-ops-platform-test-111111111111"
  project_name = "media-ops-platform"
  environment  = "test"
}

run "default_only_aborts_multipart_uploads" {
  command = plan

  assert {
    condition     = aws_s3_bucket_versioning.this.versioning_configuration[0].status == "Enabled"
    error_message = "Versioning must stay enabled."
  }

  assert {
    condition     = length(aws_s3_bucket_lifecycle_configuration.this.rule) == 1
    error_message = "Default must have exactly one lifecycle rule."
  }

  assert {
    condition     = aws_s3_bucket_lifecycle_configuration.this.rule[0].id == "abort-incomplete-multipart-uploads"
    error_message = "Unexpected rule ID."
  }

  assert {
    condition     = aws_s3_bucket_lifecycle_configuration.this.rule[0].status == "Enabled"
    error_message = "Multipart cleanup rule must be enabled."
  }

  assert {
    condition     = aws_s3_bucket_lifecycle_configuration.this.rule[0].abort_incomplete_multipart_upload[0].days_after_initiation == 1
    error_message = "Incomplete multipart uploads must be aborted after 1 day."
  }

  # Empty filter: whole bucket. (filter.prefix is provider-computed and
  # unknown at plan time when unset, so only the known parts are asserted.)
  assert {
    condition = (
      length(aws_s3_bucket_lifecycle_configuration.this.rule[0].filter) == 1 &&
      length(aws_s3_bucket_lifecycle_configuration.this.rule[0].filter[0].and) == 0 &&
      length(aws_s3_bucket_lifecycle_configuration.this.rule[0].filter[0].tag) == 0
    )
    error_message = "Multipart cleanup rule must use an empty filter."
  }

  assert {
    condition = (
      length(aws_s3_bucket_lifecycle_configuration.this.rule[0].expiration) == 0 &&
      length(aws_s3_bucket_lifecycle_configuration.this.rule[0].noncurrent_version_expiration) == 0 &&
      length(aws_s3_bucket_lifecycle_configuration.this.rule[0].transition) == 0 &&
      length(aws_s3_bucket_lifecycle_configuration.this.rule[0].noncurrent_version_transition) == 0
    )
    error_message = "Multipart cleanup rule must not expire or transition anything."
  }

  assert {
    condition     = output.uploads_noncurrent_version_expiration_days == null
    error_message = "Noncurrent retention must be disabled by default."
  }
}

run "configured_noncurrent_expiration_for_uploads" {
  command = plan

  variables {
    # Test value only; not a retention recommendation.
    uploads_noncurrent_version_expiration_days = 45
  }

  assert {
    condition     = length(aws_s3_bucket_lifecycle_configuration.this.rule) == 2
    error_message = "Expected the multipart rule plus the uploads/ noncurrent rule."
  }

  assert {
    condition     = aws_s3_bucket_lifecycle_configuration.this.rule[0].id == "abort-incomplete-multipart-uploads"
    error_message = "Multipart cleanup rule must remain."
  }

  assert {
    condition = (
      aws_s3_bucket_lifecycle_configuration.this.rule[1].id == "expire-noncurrent-upload-versions" &&
      aws_s3_bucket_lifecycle_configuration.this.rule[1].status == "Enabled" &&
      aws_s3_bucket_lifecycle_configuration.this.rule[1].filter[0].prefix == "uploads/"
    )
    error_message = "Noncurrent rule must be enabled and filtered to uploads/."
  }

  assert {
    condition = (
      aws_s3_bucket_lifecycle_configuration.this.rule[1].noncurrent_version_expiration[0].noncurrent_days == 45 &&
      try(aws_s3_bucket_lifecycle_configuration.this.rule[1].noncurrent_version_expiration[0].newer_noncurrent_versions, null) == null
    )
    error_message = "Noncurrent expiration must be day-based only, with no newer_noncurrent_versions limit."
  }

  assert {
    condition     = aws_s3_bucket_lifecycle_configuration.this.rule[1].expiration[0].expired_object_delete_marker == true
    error_message = "Expired object delete markers must be cleaned up."
  }

  assert {
    condition = (
      length(aws_s3_bucket_lifecycle_configuration.this.rule[1].transition) == 0 &&
      length(aws_s3_bucket_lifecycle_configuration.this.rule[1].noncurrent_version_transition) == 0 &&
      length(aws_s3_bucket_lifecycle_configuration.this.rule[1].abort_incomplete_multipart_upload) == 0
    )
    error_message = "Noncurrent rule must not transition objects or duplicate multipart cleanup."
  }

  assert {
    condition     = output.uploads_noncurrent_version_expiration_days == 45
    error_message = "Output must report the configured retention."
  }
}

# Invariants checked for both shapes of the configuration.
run "invariants_default" {
  command = plan

  assert {
    condition = alltrue([
      for r in aws_s3_bucket_lifecycle_configuration.this.rule :
      !startswith(r.filter[0].prefix, "media")
      if r.id != "abort-incomplete-multipart-uploads"
    ])
    error_message = "No prefix-filtered lifecycle rule may target media/."
  }

  # The whole-bucket rule may only abort multipart uploads: it can never
  # expire, transition or delete any object version (including media/).
  assert {
    condition = alltrue([
      for r in aws_s3_bucket_lifecycle_configuration.this.rule :
      length(r.expiration) == 0 && length(r.noncurrent_version_expiration) == 0 &&
      length(r.transition) == 0 && length(r.noncurrent_version_transition) == 0
      if r.id == "abort-incomplete-multipart-uploads"
    ])
    error_message = "The whole-bucket rule must only abort incomplete multipart uploads."
  }

  # No current-version expiration: every expiration block must be a
  # delete-marker cleanup without a date. S3 rejects ExpiredObjectDeleteMarker
  # combined with Days or Date, so this also excludes Days (which the provider
  # computes and leaves unknown at plan time).
  assert {
    condition = alltrue(flatten([
      for r in aws_s3_bucket_lifecycle_configuration.this.rule : [
        for e in r.expiration : e.expired_object_delete_marker == true && e.date == null
      ]
    ]))
    error_message = "No rule may expire current object versions."
  }
}

run "invariants_configured" {
  command = plan

  variables {
    uploads_noncurrent_version_expiration_days = 1
  }

  assert {
    condition = alltrue([
      for r in aws_s3_bucket_lifecycle_configuration.this.rule :
      !startswith(r.filter[0].prefix, "media")
      if r.id != "abort-incomplete-multipart-uploads"
    ])
    error_message = "No prefix-filtered lifecycle rule may target media/."
  }

  # The whole-bucket rule may only abort multipart uploads: it can never
  # expire, transition or delete any object version (including media/).
  assert {
    condition = alltrue([
      for r in aws_s3_bucket_lifecycle_configuration.this.rule :
      length(r.expiration) == 0 && length(r.noncurrent_version_expiration) == 0 &&
      length(r.transition) == 0 && length(r.noncurrent_version_transition) == 0
      if r.id == "abort-incomplete-multipart-uploads"
    ])
    error_message = "The whole-bucket rule must only abort incomplete multipart uploads."
  }

  # No current-version expiration: every expiration block must be a
  # delete-marker cleanup without a date. S3 rejects ExpiredObjectDeleteMarker
  # combined with Days or Date, so this also excludes Days (which the provider
  # computes and leaves unknown at plan time).
  assert {
    condition = alltrue(flatten([
      for r in aws_s3_bucket_lifecycle_configuration.this.rule : [
        for e in r.expiration : e.expired_object_delete_marker == true && e.date == null
      ]
    ]))
    error_message = "No rule may expire current object versions."
  }
}

# --- rejected inputs --------------------------------------------------------

run "rejects_zero_days" {
  command = plan
  variables { uploads_noncurrent_version_expiration_days = 0 }
  expect_failures = [var.uploads_noncurrent_version_expiration_days]
}

run "rejects_negative_days" {
  command = plan
  variables { uploads_noncurrent_version_expiration_days = -7 }
  expect_failures = [var.uploads_noncurrent_version_expiration_days]
}

run "rejects_fractional_days" {
  command = plan
  variables { uploads_noncurrent_version_expiration_days = 1.5 }
  expect_failures = [var.uploads_noncurrent_version_expiration_days]
}
