output "role_arn" {
  description = "media-api runtime IAM role ARN"
  value       = aws_iam_role.this.arn
}

output "role_name" {
  description = "media-api runtime IAM role name"
  value       = aws_iam_role.this.name
}

output "upload_objects_arn" {
  description = "Object ARN pattern the role may PutObject/GetObject"
  value       = local.upload_objects_arn
}
