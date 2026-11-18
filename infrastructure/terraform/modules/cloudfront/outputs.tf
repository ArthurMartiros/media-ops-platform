output "cloudfront_distribution_id" {
  description = "CloudFront distribution ID"
  value       = aws_cloudfront_distribution.this.id
}

output "cloudfront_domain_name" {
  description = "CloudFront distribution domain name"
  value       = aws_cloudfront_distribution.this.domain_name
}

output "cloudfront_distribution_arn" {
  description = "CloudFront distribution ARN"
  value       = aws_cloudfront_distribution.this.arn
}

output "cloudfront_oac_id" {
  description = "CloudFront Origin Access Control ID"
  value       = aws_cloudfront_origin_access_control.this.id
}

output "cloudfront_public_key_id" {
  description = "CloudFront signing public key ID"
  value       = aws_cloudfront_public_key.this.id
}

output "cloudfront_key_group_id" {
  description = "CloudFront trusted key group ID"
  value       = aws_cloudfront_key_group.this.id
}