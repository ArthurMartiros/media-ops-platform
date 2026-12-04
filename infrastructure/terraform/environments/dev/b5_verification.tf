# B5 real-S3 verification role, retained as a reusable infrastructure
# verification fixture: it allows repeatable, narrowly scoped upload and
# read-back checks against the dev bucket.
#
# Grants exactly the media-api runtime upload policy from modules/iam:
# s3:PutObject and s3:GetObject on <dev bucket>/uploads/* with
# s3:ResourceAccount pinned. No listing, deletion, ACL or media/* access.
# Test-object cleanup is done with a separate administrator identity.
#
# Separate from the ECS API runtime role (module.api_task_role in api.tf):
# the running media-api service never uses this role.

module "b5_verification_role" {
  source = "../../modules/iam"

  role_name            = "media-api-b5-verification-dev"
  max_session_duration = 3600

  bucket_arn        = module.s3.bucket_arn
  bucket_account_id = data.aws_caller_identity.current.account_id
  upload_prefix     = "uploads"
  media_path_prefix = "media"

  # Only this exact IAM user may assume the role.
  trust_policy_json = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid       = "AllowB5TestIdentityOnly"
        Effect    = "Allow"
        Principal = { AWS = "arn:aws:iam::099989192901:user/securemedia-terraform" }
        Action    = "sts:AssumeRole"
      }
    ]
  })

  tags = {
    Purpose = "B5RealS3Verification"
  }
}

output "b5_verification_role_arn" {
  description = "Retained B5 S3 verification role ARN"
  value       = module.b5_verification_role.role_arn
}
