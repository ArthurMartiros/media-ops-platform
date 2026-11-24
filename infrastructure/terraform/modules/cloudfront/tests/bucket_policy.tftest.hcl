# Offline tests: mocked AWS provider, plan only, no credentials required.
#   cd infrastructure/terraform/modules/cloudfront && terraform init -backend=false && terraform test

mock_provider "aws" {
  # The distribution ARN is computed; make it known at plan time so the
  # bucket policy can be asserted.
  override_resource {
    target          = aws_cloudfront_distribution.this
    override_during = plan
    values = {
      arn = "arn:aws:cloudfront::111111111111:distribution/ETEST"
    }
  }
}

variables {
  project_name = "media-ops-platform"
  environment  = "test"
  bucket_name  = "media-ops-platform-test-111111111111"
  bucket_arn   = "arn:aws:s3:::media-ops-platform-test-111111111111"
}

run "bucket_policy_restricted" {
  command = plan

  assert {
    condition     = length(jsondecode(aws_s3_bucket_policy.cloudfront_access.policy).Statement) == 2
    error_message = "Expected the CloudFront read statement and the TLS deny."
  }

  # CloudFront read: media/* only, this distribution only.
  assert {
    condition = jsondecode(aws_s3_bucket_policy.cloudfront_access.policy).Statement[0] == {
      Sid       = "AllowCloudFrontServicePrincipalReadOnly"
      Effect    = "Allow"
      Principal = { Service = "cloudfront.amazonaws.com" }
      Action    = ["s3:GetObject"]
      Resource  = "arn:aws:s3:::media-ops-platform-test-111111111111/media/*"
      Condition = { StringEquals = { "AWS:SourceArn" = "arn:aws:cloudfront::111111111111:distribution/ETEST" } }
    }
    error_message = "CloudFront read statement must be GetObject on media/* restricted to this distribution."
  }

  # HTTPS-only deny for every principal, bucket and objects.
  assert {
    condition = jsondecode(aws_s3_bucket_policy.cloudfront_access.policy).Statement[1] == {
      Sid       = "DenyInsecureTransport"
      Effect    = "Deny"
      Principal = "*"
      Action    = "s3:*"
      Resource = [
        "arn:aws:s3:::media-ops-platform-test-111111111111",
        "arn:aws:s3:::media-ops-platform-test-111111111111/*",
      ]
      Condition = { Bool = { "aws:SecureTransport" = "false" } }
    }
    error_message = "TLS deny statement is missing or wrong."
  }

  assert {
    condition     = aws_cloudfront_distribution.this.default_cache_behavior[0].viewer_protocol_policy == "redirect-to-https"
    error_message = "Viewer protocol must stay HTTPS-only: origin fetches use the viewer protocol and the bucket denies non-TLS."
  }
}

run "rejects_media_prefix_with_slash" {
  command = plan

  variables {
    media_path_prefix = "media/"
  }

  expect_failures = [var.media_path_prefix]
}
