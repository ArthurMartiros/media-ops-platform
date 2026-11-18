output "aws_account_id" {
  value = data.aws_caller_identity.current.account_id
}

output "aws_region" {
  value = var.aws_region
}

output "terraform_project" {
  value = var.project_name
}
output "vpc_id" {
  value = module.networking.vpc_id
}

output "vpc_cidr" {
  value = module.networking.vpc_cidr
}

output "public_subnet_ids" {
  value = module.networking.public_subnet_ids
}

output "private_subnet_ids" {
  value = module.networking.private_subnet_ids
}


output "public_edge_sg_id" {
  value = module.security_groups.public_edge_sg_id
}

output "private_app_sg_id" {
  value = module.security_groups.private_app_sg_id
}

output "internal_services_sg_id" {
  value = module.security_groups.internal_services_sg_id
}

output "media_bucket_name" {
  description = "Private media storage bucket"
  value       = module.s3.bucket_id
}

output "media_bucket_arn" {
  description = "Private media storage bucket ARN"
  value       = module.s3.bucket_arn
}

output "cloudfront_distribution_id" {
  value = module.cloudfront.cloudfront_distribution_id
}

output "cloudfront_domain_name" {
  value = module.cloudfront.cloudfront_domain_name
}

output "cloudfront_distribution_arn" {
  value = module.cloudfront.cloudfront_distribution_arn
}

output "cloudfront_public_key_id" {
  value = module.cloudfront.cloudfront_public_key_id
}

output "cloudfront_key_group_id" {
  value = module.cloudfront.cloudfront_key_group_id
}