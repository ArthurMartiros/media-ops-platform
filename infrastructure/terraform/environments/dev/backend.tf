
terraform {
  backend "s3" {
    bucket       = "media-ops-platform-tfstate-099989192901"
    key          = "dev/terraform.tfstate"
    region       = "eu-central-1"
    encrypt      = true
    use_lockfile = true
  }
}
