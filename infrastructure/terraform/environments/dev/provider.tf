
provider "aws" {
  region = var.aws_region

  default_tags {
    tags = {
      Project     = "MediaOpsPlatform"
      Environment = var.environment
      ManagedBy   = "Terraform"
    }
  }
}
