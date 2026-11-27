output "endpoint" {
  description = "Instance hostname (without port)"
  value       = aws_db_instance.this.address
}

output "port" {
  description = "PostgreSQL port"
  value       = aws_db_instance.this.port
}

output "db_name" {
  description = "Application database name"
  value       = aws_db_instance.this.db_name
}

output "master_secret_arn" {
  description = "ARN of the RDS-managed Secrets Manager secret holding the master credentials (rotated by RDS every 7 days; always read the current value)"
  value       = one(aws_db_instance.this.master_user_secret[*].secret_arn)
}
