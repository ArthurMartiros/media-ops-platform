data "aws_caller_identity" "current" {}

data "aws_availability_zones" "available" {
  state = "available"
}

locals {
  availability_zones = slice(
    data.aws_availability_zones.available.names,
    0,
    2
  )
}

module "networking" {
  source = "../../modules/networking"

  project_name       = var.project_name
  environment        = var.environment
  availability_zones = local.availability_zones

  tags = {
    Project     = "MediaOpsPlatform"
    Environment = var.environment
    ManagedBy   = "Terraform"
  }
}

module "security_groups" {
  source = "../../modules/security-groups"

  vpc_id       = module.networking.vpc_id
  project_name = var.project_name
  environment  = var.environment
}

module "s3" {
  source = "../../modules/s3"

  bucket_name  = "${var.project_name}-${var.environment}-${data.aws_caller_identity.current.account_id}"
  project_name = var.project_name
  environment  = var.environment

  # Browser upload origins. Empty until the dev player origin is decided;
  # no CORS configuration is created while empty.
  upload_cors_allowed_origins = []

  # Noncurrent source versions are kept until processing defines its maximum
  # delay (queueing plus retries); see docs/security/media-bucket-access.md.
  uploads_noncurrent_version_expiration_days = null
}

module "cloudfront" {
  source = "../../modules/cloudfront"

  project_name = var.project_name
  environment  = var.environment

  bucket_name = module.s3.bucket_id
  bucket_arn  = module.s3.bucket_arn
}


module "github_ecr_publisher" {
  source = "../../modules/github-ecr-publisher"

  role_name = "GitHubActions-ECR-media-api"

  oidc_provider_arn = "arn:aws:iam::099989192901:oidc-provider/token.actions.githubusercontent.com"

  github_subject = "repo:ArthurMartiros@74272558/media-ops-platform@1462870043:ref:refs/heads/main"

  repository_arn = "arn:aws:ecr:eu-central-1:099989192901:repository/media-api"

  tags = {
    Project     = "MediaOpsPlatform"
    Environment = "dev"
    ManagedBy   = "Terraform"
    Purpose     = "GitHubActionsECRPublishing"
  }
}
