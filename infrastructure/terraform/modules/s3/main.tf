resource "aws_s3_bucket" "this" {
  bucket        = var.bucket_name
  force_destroy = false

  tags = {
    Name        = var.bucket_name
    Project     = var.project_name
    Environment = var.environment
    ManagedBy   = "Terraform"
  }
}

resource "aws_s3_bucket_versioning" "this" {
  bucket = aws_s3_bucket.this.id

  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "this" {
  bucket = aws_s3_bucket.this.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_bucket_public_access_block" "this" {
  bucket = aws_s3_bucket.this.id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_ownership_controls" "this" {
  bucket = aws_s3_bucket.this.id

  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

# Browser uploads: presigned PUT from the player origin only. media-api signs
# host, content-length and content-type; the browser sets Host and
# Content-Length itself, so Content-Type is the only header a preflight asks
# for. S3 answers OPTIONS preflights from this rule automatically. No read
# methods (playback CORS belongs in CloudFront) and no exposed headers
# (uploads are verified server-side via POST /v1/media/{id}/complete).
# CORS is bucket-wide; writes stay limited to uploads/* by the presigned
# signature and the runtime IAM policy.
resource "aws_s3_bucket_cors_configuration" "this" {
  count = length(var.upload_cors_allowed_origins) > 0 ? 1 : 0

  bucket = aws_s3_bucket.this.id

  cors_rule {
    id              = "browser-source-uploads"
    allowed_methods = ["PUT"]
    allowed_origins = var.upload_cors_allowed_origins
    allowed_headers = ["Content-Type"]
    max_age_seconds = 600
  }
}


# Lifecycle. A bucket has exactly one lifecycle configuration: never add a
# second aws_s3_bucket_lifecycle_configuration for this bucket.
#
# Deliberately absent: any expiration of current objects (uploads/ sources
# awaiting processing, served media/) and any rule targeting media/.
locals {
  uploads_lifecycle_prefix = "uploads/"
}

resource "aws_s3_bucket_lifecycle_configuration" "this" {
  bucket = aws_s3_bucket.this.id

  # Lifecycle rules for versioned buckets must be applied after versioning.
  depends_on = [aws_s3_bucket_versioning.this]

  # Whole bucket: clean up abandoned multipart uploads. Presigned uploads are
  # single PUTs; this only affects incomplete multipart sessions.
  rule {
    id     = "abort-incomplete-multipart-uploads"
    status = "Enabled"

    filter {}

    abort_incomplete_multipart_upload {
      days_after_initiation = 1
    }
  }

  # uploads/ only, opt-in: permanently delete noncurrent source versions after
  # the configured days, then remove orphaned delete markers. Day-based only:
  # a newer_noncurrent_versions limit could let repeated PUTs through a valid
  # presigned URL push the verified version out.
  dynamic "rule" {
    for_each = var.uploads_noncurrent_version_expiration_days == null ? [] : [var.uploads_noncurrent_version_expiration_days]

    content {
      id     = "expire-noncurrent-upload-versions"
      status = "Enabled"

      filter {
        prefix = local.uploads_lifecycle_prefix
      }

      noncurrent_version_expiration {
        noncurrent_days = rule.value
      }

      # Removes a delete marker once no noncurrent versions remain. This is
      # not a current-version expiration (no days or date).
      expiration {
        expired_object_delete_marker = true
      }
    }
  }
}
