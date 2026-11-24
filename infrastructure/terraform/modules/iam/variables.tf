variable "role_name" {
  description = "Name of the media-api runtime IAM role"
  type        = string

  validation {
    condition     = can(regex("^[A-Za-z0-9+=,.@_-]{1,64}$", var.role_name))
    error_message = "role_name must be 1-64 characters of [A-Za-z0-9+=,.@_-]."
  }
}

variable "trust_policy_json" {
  description = <<-EOT
    Complete assume-role (trust) policy document as JSON. Chosen by the caller
    for the compute platform (e.g. ECS tasks, EKS Pod Identity, IRSA); this
    module deliberately does not pick one.
  EOT
  type        = string

  validation {
    condition     = can(jsondecode(var.trust_policy_json).Statement)
    error_message = "trust_policy_json must be a JSON policy document with a Statement."
  }

  # Every statement must name an explicit principal: no "*", no AWS "*",
  # no NotPrincipal.
  validation {
    condition = try(alltrue([
      for s in flatten([jsondecode(var.trust_policy_json).Statement]) :
      can(s.Principal) && !can(s.NotPrincipal) &&
      try(s.Principal != "*", true) &&
      !contains(flatten([try(s.Principal.AWS, [])]), "*")
    ]), false)
    error_message = "trust_policy_json statements must each name an explicit Principal (no wildcard principal, no NotPrincipal)."
  }
}

variable "bucket_arn" {
  description = "ARN of the media bucket, e.g. arn:aws:s3:::media-ops-platform-dev-123456789012"
  type        = string

  validation {
    condition     = can(regex("^arn:aws[a-z-]*:s3:::[a-z0-9][a-z0-9.-]{1,61}[a-z0-9]$", var.bucket_arn))
    error_message = "bucket_arn must be a bucket ARN without a key path."
  }
}

variable "bucket_account_id" {
  description = "AWS account ID that owns the bucket (enforced with s3:ResourceAccount)"
  type        = string

  validation {
    condition     = can(regex("^[0-9]{12}$", var.bucket_account_id))
    error_message = "bucket_account_id must be a 12-digit AWS account ID."
  }
}

variable "upload_prefix" {
  description = "Key prefix for source uploads, without slashes (media-api S3_UPLOAD_PREFIX)"
  type        = string
  default     = "uploads"

  # Same rule as media-api's S3_UPLOAD_PREFIX validation.
  validation {
    condition     = can(regex("^[a-z0-9][a-z0-9_-]{0,63}(/[a-z0-9][a-z0-9_-]{0,63}){0,4}$", var.upload_prefix))
    error_message = "upload_prefix must be 1-5 lowercase path segments such as \"uploads\", without leading or trailing slashes."
  }
}

variable "media_path_prefix" {
  description = "Key prefix CloudFront serves (media-api CLOUDFRONT_MEDIA_PATH_PREFIX); must not overlap upload_prefix"
  type        = string
  default     = "media"

  validation {
    condition     = can(regex("^[a-z0-9][a-z0-9_-]{0,63}(/[a-z0-9][a-z0-9_-]{0,63}){0,4}$", var.media_path_prefix))
    error_message = "media_path_prefix must be 1-5 lowercase path segments such as \"media\"."
  }
}

variable "permissions_boundary_arn" {
  description = "Optional IAM permissions boundary ARN for the role"
  type        = string
  default     = null
}

variable "max_session_duration" {
  description = "Maximum session duration in seconds (3600-43200)"
  type        = number
  default     = 3600

  validation {
    condition     = var.max_session_duration >= 3600 && var.max_session_duration <= 43200
    error_message = "max_session_duration must be between 3600 and 43200 seconds."
  }
}

variable "tags" {
  description = "Tags applied to the IAM role"
  type        = map(string)
  default     = {}
}
