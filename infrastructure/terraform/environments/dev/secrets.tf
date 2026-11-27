# CloudFront signing private key for media-api
# (CLOUDFRONT_PRIVATE_KEY_SOURCE=secretsmanager, AWS_SECRET_NAME=<this name>).
#
# Container only: Terraform never creates a secret version, so the key never
# enters configuration, variables, outputs or state. Populate it manually:
#   aws secretsmanager put-secret-value \
#     --secret-id media-ops-platform/dev/media-api/cloudfront-private-key \
#     --secret-string file://<path-to-private-key.pem>

resource "aws_secretsmanager_secret" "cloudfront_private_key" {
  name                    = "${local.secret_prefix}/cloudfront-private-key"
  description             = "CloudFront signed-cookie private key (PEM) for media-api; value set manually, not by Terraform"
  recovery_window_in_days = 7
}
