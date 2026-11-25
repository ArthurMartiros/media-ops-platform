variable "bucket_name" {
  description = "Globally unique S3 bucket name"
  type        = string
}

variable "project_name" {
  description = "Project identifier"
  type        = string
}

variable "environment" {
  description = "Deployment environment"
  type        = string
}

variable "upload_cors_allowed_origins" {
  description = <<-EOT
    Exact browser origins (https://host[:port]) allowed to PUT presigned
    source uploads directly to the bucket. Must match media-api
    APP_ALLOWED_ORIGINS for the environment. Empty: no CORS configuration.
  EOT
  type        = list(string)
  default     = []
  nullable    = false

  # Exact HTTPS origin: lowercase DNS host with at least one dot, optional
  # port; no wildcard, userinfo, path, query, fragment or trailing slash.
  validation {
    condition = alltrue([
      for o in var.upload_cors_allowed_origins :
      can(regex("^https://[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?(\\.[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?)+(:[0-9]{1,5})?$", o))
    ])
    error_message = "upload_cors_allowed_origins entries must be exact origins like https://app.example.com or https://app.example.com:8443: https only, lowercase host, no wildcard, path, query, fragment or trailing slash."
  }

  # Browsers omit the default port from Origin, so ":443" would never match.
  validation {
    condition = alltrue([
      for o in var.upload_cors_allowed_origins :
      !can(regex(":[0-9]+$", o)) || (
        tonumber(regex(":([0-9]+)$", o)[0]) >= 1 &&
        tonumber(regex(":([0-9]+)$", o)[0]) <= 65535 &&
        tonumber(regex(":([0-9]+)$", o)[0]) != 443
      )
    ])
    error_message = "upload_cors_allowed_origins ports must be 1-65535 and must not be the default :443 (omit it)."
  }

  validation {
    condition     = length(distinct(var.upload_cors_allowed_origins)) == length(var.upload_cors_allowed_origins)
    error_message = "upload_cors_allowed_origins must not contain duplicates."
  }
}


variable "uploads_noncurrent_version_expiration_days" {
  description = <<-EOT
    Days after a source version under uploads/ becomes noncurrent before it is
    permanently deleted. null (default): noncurrent source versions are kept
    indefinitely. Must exceed the maximum processing delay (queueing plus
    retries), because processing reads the exact verified version, which can
    become noncurrent if the uploader PUTs again through a still-valid URL.
  EOT
  type        = number
  default     = null

  validation {
    condition = (
      var.uploads_noncurrent_version_expiration_days == null ||
      try(
        var.uploads_noncurrent_version_expiration_days >= 1 &&
        floor(var.uploads_noncurrent_version_expiration_days) == var.uploads_noncurrent_version_expiration_days,
        false
      )
    )
    error_message = "uploads_noncurrent_version_expiration_days must be null or a positive integer number of days."
  }
}
