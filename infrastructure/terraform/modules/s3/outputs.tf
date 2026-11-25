output "bucket_id" {
  description = "S3 bucket name"
  value       = aws_s3_bucket.this.id
}

output "bucket_arn" {
  description = "S3 bucket ARN"
  value       = aws_s3_bucket.this.arn
}

output "bucket_region" {
  description = "S3 bucket region"
  value       = aws_s3_bucket.this.region
}

output "upload_cors_enabled" {
  description = "Whether a browser-upload CORS rule is configured"
  value       = length(aws_s3_bucket_cors_configuration.this) > 0
}


output "uploads_noncurrent_version_expiration_days" {
  description = "Noncurrent source-version retention under uploads/ (null: kept indefinitely)"
  value       = var.uploads_noncurrent_version_expiration_days
}
