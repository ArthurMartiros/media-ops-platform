variable "role_name" {
  description = "IAM role assumed by GitHub Actions to publish media-api images"
  type        = string
}

variable "oidc_provider_arn" {
  description = "Existing GitHub Actions OIDC provider ARN"
  type        = string
}

variable "github_subject" {
  description = "Exact GitHub OIDC subject allowed to assume this role"
  type        = string
}

variable "repository_arn" {
  description = "ECR repository ARN allowed for image publishing"
  type        = string
}

variable "tags" {
  description = "Tags applied to the IAM role"
  type        = map(string)
  default     = {}
}
