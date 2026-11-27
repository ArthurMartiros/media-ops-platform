terraform {
  # 1.11+: ephemeral resources and write-only arguments (database.tf).
  required_version = ">= 1.11.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }

    # 3.7+: ephemeral "random_password".
    random = {
      source  = "hashicorp/random"
      version = "~> 3.7"
    }
  }
}