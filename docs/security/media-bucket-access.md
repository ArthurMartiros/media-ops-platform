# Media bucket access model

Bucket: `media-ops-platform-<env>-<account-id>` (private, versioned, SSE-S3,
public access blocked, `BucketOwnerEnforced`).

## Prefixes

| Prefix | Contents | Who can access it |
|---|---|---|
| `media/` | Processed media served to viewers | CloudFront (OAC) `s3:GetObject`, limited to this distribution |
| `uploads/` | Unverified source uploads | media-api runtime role `s3:PutObject` and `s3:GetObject` (presigned PUT and HeadObject) |

The prefixes must never overlap. Source uploads are never readable through
CloudFront, and the API cannot touch served media. media-api enforces the same
rule (`S3_UPLOAD_PREFIX` and `CLOUDFRONT_MEDIA_PATH_PREFIX`), and so does the
`iam` module's precondition.

## Bucket policy

Defined in `infrastructure/terraform/modules/cloudfront/main.tf`. It is the
bucket's **only** policy. Do not create a second `aws_s3_bucket_policy` for
this bucket, because it would replace this one. It has two statements:

1. **`AllowCloudFrontServicePrincipalReadOnly`**: `s3:GetObject` on
   `<bucket>/media/*` for `cloudfront.amazonaws.com`, with
   `AWS:SourceArn = <distribution ARN>`.
2. **`DenyInsecureTransport`**: denies `s3:*` on the bucket and its objects for
   every principal when `aws:SecureTransport = false`. CloudFront reaches S3
   REST origins using the viewer's protocol. The distribution uses
   `redirect-to-https`, so origin requests are always HTTPS. Never change
   `viewer_protocol_policy` to `allow-all`; the CloudFront module test asserts it.

## IAM roles

| Role | Module | Status | S3 access |
|---|---|---|---|
| `GitHubActions-ECR-media-api` | `github-ecr-publisher` | Deployed | None (ECR push for `media-api` only) |
| media-api runtime | `iam` | Module only, not instantiated | `PutObject` and `GetObject` on `uploads/*` |
| Processing (future) | — | Not designed | Will need `s3:GetObjectVersion` on `uploads/*` and write access to `media/*` |

## Not implemented yet

- Runtime role instantiation and its trust policy. This depends on the compute
  platform (ECS, EKS Pod Identity or IRSA).
- Lifecycle rules: expire noncurrent versions under `uploads/` (keep them longer
  than the maximum processing delay) and abort incomplete multipart uploads.
- CORS for direct browser uploads.
