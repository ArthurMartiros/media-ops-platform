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
}

module "cloudfront" {
  source = "../../modules/cloudfront"

  project_name = var.project_name
  environment  = var.environment

  bucket_name = module.s3.bucket_id
  bucket_arn  = module.s3.bucket_arn
}