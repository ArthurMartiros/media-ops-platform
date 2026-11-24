variable "project_name" {
  description = "Project identifier"
  type        = string
}

variable "environment" {
  description = "Deployment environment"
  type        = string
}

variable "bucket_name" {
  description = "S3 bucket name used as CloudFront origin"
  type        = string
}

variable "bucket_arn" {
  description = "S3 bucket ARN"
  type        = string
}

variable "media_path_prefix" {
  description = "Key prefix CloudFront may read (media-api CLOUDFRONT_MEDIA_PATH_PREFIX), without slashes"
  type        = string
  default     = "media"

  validation {
    condition     = can(regex("^[a-z0-9][a-z0-9_-]{0,63}(/[a-z0-9][a-z0-9_-]{0,63}){0,4}$", var.media_path_prefix))
    error_message = "media_path_prefix must be 1-5 lowercase path segments such as \"media\", without leading or trailing slashes."
  }
}
