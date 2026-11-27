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

# --- Database and secrets (ARNs and connection metadata only; no values) ---

output "rds_endpoint" {
  description = "RDS PostgreSQL hostname"
  value       = module.rds.endpoint
}

output "rds_port" {
  value = module.rds.port
}

output "rds_db_name" {
  value = module.rds.db_name
}

output "rds_master_secret_arn" {
  description = "RDS-managed master credentials secret (bootstrap only)"
  value       = module.rds.master_secret_arn
}

output "db_app_secret_arn" {
  description = "media_api_app credentials secret (runtime DATABASE_URL)"
  value       = aws_secretsmanager_secret.db["app"].arn
}

output "db_migrator_secret_arn" {
  description = "media_api_migrator credentials secret (migration DATABASE_URL)"
  value       = aws_secretsmanager_secret.db["migrator"].arn
}

output "cloudfront_private_key_secret_arn" {
  description = "CloudFront private key secret container (populated manually)"
  value       = aws_secretsmanager_secret.cloudfront_private_key.arn
}
# --- media-api-db-init (ecs.tf) ---

output "ecs_cluster_name" {
  value = aws_ecs_cluster.this.name
}

output "db_init_task_definition_arn" {
  description = "media-api-db-init task definition (revision-qualified)"
  value       = aws_ecs_task_definition.db_init.arn
}

output "db_init_log_group_name" {
  value = aws_cloudwatch_log_group.db_init.name
}

output "db_init_network_configuration" {
  description = "Value for aws ecs run-task --network-configuration (public subnets, app security group, public IP)"
  value = format(
    "awsvpcConfiguration={subnets=[%s],securityGroups=[%s],assignPublicIp=ENABLED}",
    join(",", module.networking.public_subnet_ids),
    module.security_groups.private_app_sg_id
  )
}
