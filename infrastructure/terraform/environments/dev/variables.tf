variable "aws_region" {
  description = "AWS deployment region"
  type        = string
  default     = "eu-central-1"
}

variable "environment" {
  description = "Deployment environment"
  type        = string
  default     = "dev"
}

variable "project_name" {
  description = "Project identifier"
  type        = string
  default     = "media-ops-platform"
}

variable "db_credentials_version" {
  description = "Bump to generate and write new media-api DB passwords (write-only secrets). Re-run the role bootstrap task afterwards."
  type        = number
  default     = 1

  validation {
    condition     = var.db_credentials_version == floor(var.db_credentials_version) && var.db_credentials_version >= 1
    error_message = "db_credentials_version must be a positive integer."
  }
}
# --- media-api-db-init (ecs.tf). Images are pinned by digest: immutable. ---

variable "media_api_image" {
  description = "media-api image for the migrate step, as <account>.dkr.ecr.<region>.amazonaws.com/<repository>@sha256:<digest>"
  type        = string
  default     = "099989192901.dkr.ecr.eu-central-1.amazonaws.com/media-api@sha256:b61a24c996555e5a0f752b21c4e058650a7a120198457fa651a552ddf5205086"

  validation {
    condition     = can(regex("^[0-9]{12}\\.dkr\\.ecr\\.[a-z0-9-]+\\.amazonaws\\.com/[a-z0-9][a-z0-9._/-]*@sha256:[0-9a-f]{64}$", var.media_api_image))
    error_message = "media_api_image must be a private ECR image pinned by digest (<account>.dkr.ecr.<region>.amazonaws.com/<repository>@sha256:<64 hex>)."
  }
}

variable "db_init_postgres_image" {
  description = "PostgreSQL client image (psql 18, linux/amd64) for the role steps, from ECR Public, pinned by digest"
  type        = string
  default     = "public.ecr.aws/docker/library/postgres@sha256:68e33adb18d9962952f00d5e3b8644305e10e375f98dd652bf6ee6a1836314ba"

  validation {
    condition     = can(regex("^public\\.ecr\\.aws/[a-z0-9][a-z0-9._/-]*@sha256:[0-9a-f]{64}$", var.db_init_postgres_image))
    error_message = "db_init_postgres_image must be an ECR Public image pinned by digest (public.ecr.aws/<repository>@sha256:<64 hex>)."
  }
}

variable "db_init_execution_boundary_arn" {
  description = "Customer-managed permissions boundary for the media-api-db-init execution role. Administrator-managed outside Terraform; must exist before the role is created or updated."
  type        = string
  default     = "arn:aws:iam::099989192901:policy/MediaOpsDevDbInitExecutionBoundary"

  validation {
    condition     = can(regex("^arn:aws:iam::[0-9]{12}:policy/([A-Za-z0-9+=,.@_-]+/)*[A-Za-z0-9+=,.@_-]+$", var.db_init_execution_boundary_arn))
    error_message = "db_init_execution_boundary_arn must be an IAM managed policy ARN (arn:aws:iam::<account>:policy/[<path>/]<name>)."
  }
}

# --- media-api-register-user (register-user.tf) ---

variable "register_user_execution_boundary_arn" {
  description = "Customer-managed permissions boundary for the media-api-register-user execution role. Administrator-managed outside Terraform; must exist before the role is created or updated."
  type        = string
  default     = "arn:aws:iam::099989192901:policy/MediaOpsDevRegisterUserExecutionBoundary"

  validation {
    condition     = can(regex("^arn:aws:iam::[0-9]{12}:policy/([A-Za-z0-9+=,.@_-]+/)*[A-Za-z0-9+=,.@_-]+$", var.register_user_execution_boundary_arn))
    error_message = "register_user_execution_boundary_arn must be an IAM managed policy ARN (arn:aws:iam::<account>:policy/[<path>/]<name>)."
  }
}

# --- media-api on ECS (api.tf). The image is var.media_api_image (digest). ---

variable "api_execution_boundary_arn" {
  description = "Customer-managed permissions boundary for the media-api ECS execution role. Administrator-managed outside Terraform; must exist before the role is created or updated."
  type        = string
  default     = "arn:aws:iam::099989192901:policy/MediaOpsDevApiExecutionBoundary"

  validation {
    condition     = can(regex("^arn:aws:iam::[0-9]{12}:policy/([A-Za-z0-9+=,.@_-]+/)*[A-Za-z0-9+=,.@_-]+$", var.api_execution_boundary_arn))
    error_message = "api_execution_boundary_arn must be an IAM managed policy ARN (arn:aws:iam::<account>:policy/[<path>/]<name>)."
  }
}

variable "api_task_boundary_arn" {
  description = "Customer-managed permissions boundary for the media-api ECS task role. Administrator-managed outside Terraform; must exist before the role is created or updated."
  type        = string
  default     = "arn:aws:iam::099989192901:policy/MediaOpsDevApiTaskBoundary"

  validation {
    condition     = can(regex("^arn:aws:iam::[0-9]{12}:policy/([A-Za-z0-9+=,.@_-]+/)*[A-Za-z0-9+=,.@_-]+$", var.api_task_boundary_arn))
    error_message = "api_task_boundary_arn must be an IAM managed policy ARN (arn:aws:iam::<account>:policy/[<path>/]<name>)."
  }
}
