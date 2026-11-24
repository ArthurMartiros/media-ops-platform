# media-api runtime role: presigned source uploads only.
#
# media-api presigns PUT uploads (S3 authorises a presigned request with the
# signer's permissions -> s3:PutObject) and verifies them with HeadObject
# (authorised by s3:GetObject). Keys are always
# {upload_prefix}/{mediaID}/source.{ext}.
#
# Intentionally NOT granted: s3:ListBucket (HeadObject on a missing key then
# returns 403, which media-api treats as "not uploaded yet"), versions,
# delete, ACL/tagging, bucket configuration, the served media prefix, KMS
# (the bucket uses SSE-S3).

locals {
  upload_objects_arn = "${var.bucket_arn}/${var.upload_prefix}/*"

  prefixes_overlap = (
    var.upload_prefix == var.media_path_prefix ||
    startswith("${var.upload_prefix}/", "${var.media_path_prefix}/") ||
    startswith("${var.media_path_prefix}/", "${var.upload_prefix}/")
  )

  upload_policy = {
    Version = "2012-10-17"
    Statement = [
      {
        Sid      = "PresignAndVerifySourceUploads"
        Effect   = "Allow"
        Action   = ["s3:PutObject", "s3:GetObject"]
        Resource = local.upload_objects_arn
        Condition = {
          StringEquals = {
            "s3:ResourceAccount" = var.bucket_account_id
          }
        }
      }
    ]
  }
}

resource "aws_iam_role" "this" {
  name                 = var.role_name
  description          = "media-api runtime: presigned uploads to ${var.upload_prefix}/*"
  assume_role_policy   = var.trust_policy_json
  permissions_boundary = var.permissions_boundary_arn
  max_session_duration = var.max_session_duration

  tags = var.tags
}

resource "aws_iam_role_policy" "uploads" {
  name   = "${var.role_name}-SourceUploads"
  role   = aws_iam_role.this.id
  policy = jsonencode(local.upload_policy)

  lifecycle {
    precondition {
      condition     = !local.prefixes_overlap
      error_message = "upload_prefix must not overlap media_path_prefix: uploaded sources must never sit under a path CloudFront serves."
    }
  }
}
