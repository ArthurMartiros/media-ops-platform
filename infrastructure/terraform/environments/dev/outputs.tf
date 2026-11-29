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

output "db_init_image" {
  description = "Digest-pinned media-api image of the DB-init migrate step, as last applied (release.auto.tfvars)"
  value       = var.db_init_image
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

# --- media-api-register-user (register-user.tf). Network: db_init_network_configuration. ---

output "register_user_task_definition_arn" {
  description = "media-api-register-user task definition (revision-qualified)"
  value       = aws_ecs_task_definition.register_user.arn
}

# --- media-api on ECS (api.tf) ---

output "api_task_definition_arn" {
  description = "media-api task definition (revision-qualified)"
  value       = aws_ecs_task_definition.api.arn
}

output "api_image" {
  description = "Digest-pinned media-api image of the API service task, as last applied (release.auto.tfvars)"
  value       = var.api_image
}

output "api_log_group_name" {
  value = aws_cloudwatch_log_group.api.name
}

output "api_execution_role_arn" {
  value = aws_iam_role.api_execution.arn
}

output "api_task_role_arn" {
  value = module.api_task_role.role_arn
}

# --- media-api ALB and ECS service (api-service.tf) ---

output "api_alb_dns_name" {
  description = "Public DNS name of the media-api ALB"
  value       = aws_lb.api.dns_name
}

output "api_url" {
  description = "media-api base URL (HTTP only in dev)"
  value       = "http://${aws_lb.api.dns_name}"
}

output "api_alb_arn" {
  value = aws_lb.api.arn
}

output "api_target_group_arn" {
  value = aws_lb_target_group.api.arn
}

output "api_ecs_service_name" {
  value = aws_ecs_service.api.name
}

# --- Cognito (cognito.tf). No client secret is output (public client). ---

output "cognito_user_pool_id" {
  value = aws_cognito_user_pool.this.id
}

output "cognito_user_pool_arn" {
  value = aws_cognito_user_pool.this.arn
}

output "cognito_app_client_id" {
  description = "media-api JWT_AUDIENCE (with JWT_AUDIENCE_CLAIM=client_id)"
  value       = aws_cognito_user_pool_client.api.id
}

output "cognito_issuer" {
  description = "media-api JWT_ISSUER"
  value       = local.cognito_issuer
}

output "cognito_jwks_url" {
  description = "media-api JWT_JWKS_URL"
  value       = "${local.cognito_issuer}/.well-known/jwks.json"
}
