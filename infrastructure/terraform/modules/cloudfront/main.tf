resource "aws_cloudfront_origin_access_control" "this" {
  name                              = "${var.project_name}-${var.environment}-oac"
  description                       = "Secure CloudFront access to private S3 bucket"
  origin_access_control_origin_type = "s3"
  signing_behavior                  = "always"
  signing_protocol                  = "sigv4"
}

resource "aws_cloudfront_distribution" "this" {
  enabled         = true
  is_ipv6_enabled = true
  comment         = "${var.project_name}-${var.environment} media CDN"
  price_class     = "PriceClass_100"

  origin {
    domain_name              = "${var.bucket_name}.s3.eu-central-1.amazonaws.com"
    origin_id                = "private-s3-origin"
    origin_access_control_id = aws_cloudfront_origin_access_control.this.id
  }

  default_cache_behavior {
    target_origin_id       = "private-s3-origin"
    viewer_protocol_policy = "redirect-to-https"

    allowed_methods = ["GET", "HEAD", "OPTIONS"]
    cached_methods  = ["GET", "HEAD"]

    compress = true

    trusted_key_groups = [
      aws_cloudfront_key_group.this.id
    ]

    forwarded_values {
      query_string = false
      cookies {
        forward = "none"
      }
    }

    min_ttl     = 0
    default_ttl = 3600
    max_ttl     = 86400
  }

  restrictions {
    geo_restriction {
      restriction_type = "none"
    }
  }

  viewer_certificate {
    cloudfront_default_certificate = true
  }

  tags = {
    Name        = "${var.project_name}-${var.environment}-cdn"
    Project     = var.project_name
    Environment = var.environment
  }
}

# The bucket's only policy (a bucket has exactly one; never add a second
# aws_s3_bucket_policy for this bucket elsewhere, it would overwrite this one).
resource "aws_s3_bucket_policy" "cloudfront_access" {
  bucket = var.bucket_name

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        # Served media only. Source uploads (e.g. uploads/*) are never
        # readable through CloudFront.
        Sid    = "AllowCloudFrontServicePrincipalReadOnly"
        Effect = "Allow"

        Principal = {
          Service = "cloudfront.amazonaws.com"
        }

        Action = [
          "s3:GetObject"
        ]

        Resource = "${var.bucket_arn}/${var.media_path_prefix}/*"

        Condition = {
          StringEquals = {
            "AWS:SourceArn" = aws_cloudfront_distribution.this.arn
          }
        }
      },
      {
        # Reject any request not made over TLS, from every principal.
        # CloudFront reaches S3 REST origins with the viewer's protocol, and
        # viewer_protocol_policy is redirect-to-https, so origin fetches are
        # always HTTPS. Keep it that way (never "allow-all").
        Sid       = "DenyInsecureTransport"
        Effect    = "Deny"
        Principal = "*"
        Action    = "s3:*"
        Resource = [
          var.bucket_arn,
          "${var.bucket_arn}/*"
        ]
        Condition = {
          Bool = {
            "aws:SecureTransport" = "false"
          }
        }
      }
    ]
  })
}

resource "aws_cloudfront_public_key" "this" {
  name        = "${var.project_name}-${var.environment}-signing-key"
  comment     = "RSA public key for CloudFront signed cookies"
  encoded_key = file("${path.root}/../../keys/cloudfront-public-key.pem")
}

resource "aws_cloudfront_key_group" "this" {
  name    = "${var.project_name}-${var.environment}-trusted-keys"
  comment = "Trusted keys for private media delivery"

  items = [
    aws_cloudfront_public_key.this.id
  ]
}
