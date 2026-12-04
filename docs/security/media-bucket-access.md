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
| `media-ops-platform-dev-api-task` (media-api ECS task role) | `iam`, as `module.api_task_role` in `environments/dev/api.tf` | Deployed | `PutObject` and `GetObject` on `uploads/*` |
| `media-api-b5-verification-dev` (B5 S3 verification role; separate from the ECS API task role and not used by the ECS service). Trust: only the IAM user `securemedia-terraform` may assume it | `iam`, as `module.b5_verification_role` in `environments/dev/b5_verification.tf` | Deployed (verification fixture) | `PutObject` and `GetObject` on `uploads/*`, with `s3:ResourceAccount` pinned to the bucket owner account |
| Processing (future) | — | Not designed | Will need `s3:GetObjectVersion` on `uploads/*` and write access to `media/*` |

## Browser upload CORS

Defined in `infrastructure/terraform/modules/s3/main.tf`
(`aws_s3_bucket_cors_configuration.this`) and controlled by the module input
`upload_cors_allowed_origins`. Dev sets it to `[]`, so no CORS configuration
exists yet.

When origins are configured, there is a single rule:

| Field | Value |
|---|---|
| Allowed origins | Exactly the configured list |
| Allowed methods | `PUT` |
| Allowed headers | `Content-Type` |
| Expose headers | none |
| Max age | 600 s |

- **Origins** must be exact `https://host[:port]` values: lowercase host, no
  wildcard, path, query, fragment, userinfo, trailing slash or default `:443`.
  Invalid entries fail at plan time. Use the same values as media-api's
  `APP_ALLOWED_ORIGINS`.
- **Preflight:** S3 answers `OPTIONS` preflights from this rule automatically.
  The browser sets `Host` and `Content-Length` itself, so `Content-Type` is the
  only header it asks for. The expected bucket owner travels in the signed
  query string, not a header.
- **Scope:** CORS applies to the whole bucket. Writes stay limited to `uploads/*`
  by the presigned signature and the runtime IAM policy.
- **Playback** CORS (HLS from `media/`) belongs in a CloudFront response-headers
  policy, not here.
- **Before enabling it**, check the live bucket with
  `aws s3api get-bucket-cors --bucket <bucket>`. Terraform replaces any CORS
  configuration that was set by hand.

## Versioning and lifecycle

Versioning is always `Enabled` (`aws_s3_bucket_versioning.this`). Lifecycle is
`aws_s3_bucket_lifecycle_configuration.this` in `modules/s3/main.tf`. It is the
bucket's only lifecycle configuration, and it replaces any rules set by hand.

| Rule | Scope | Action | Dev |
|---|---|---|---|
| `abort-incomplete-multipart-uploads` | Whole bucket (empty filter) | Abort incomplete multipart uploads 1 day after initiation | Always on |
| `expire-noncurrent-upload-versions` | `uploads/` | Delete noncurrent versions after `uploads_noncurrent_version_expiration_days`, then remove orphaned delete markers | **Off** (`null`) |

Guarantees (enforced by module tests):

- **No current object versions ever expire.** Neither sources under `uploads/`
  waiting to be processed nor served media under `media/` are touched.
- **No rule targets `media/`.** The whole-bucket rule only aborts incomplete
  multipart uploads and cannot delete or transition any object version.
- **Noncurrent expiry is day-based only.** There is no
  `newer_noncurrent_versions` limit: repeated PUTs through a still-valid
  presigned URL could otherwise push the verified version out.
- Presigned uploads are single PUTs, so the multipart rule only cleans up
  abandoned multipart sessions started with credentials. 1 day is the value
  media-api documents; presigned URLs last at most 1 hour.

### Why source-version retention stays disabled

media-api records the verified upload's `source_version_id`. Processing must
read exactly that version and never fall back to the latest one. The verified
version becomes **noncurrent** if the uploader PUTs again through a still-valid
URL (up to 1 hour) after `complete`. Expiring noncurrent versions under
`uploads/` is therefore only safe after more than the **maximum processing
delay** (queueing plus retries).

Processing does not exist yet, so that delay is undefined and any number would
be a guess. The risks are lopsided: expiring too early permanently loses a
user's upload and fails processing, while keeping versions too long only costs
storage for rare re-uploads. Dev therefore passes
`uploads_noncurrent_version_expiration_days = null`. Set it (a positive integer
of days, clearly above the maximum processing delay) once processing defines
that delay.

Orphaned *current* sources (abandoned or failed uploads) are not expired by
lifecycle. Removing them needs an app- or processing-driven design.

## Not implemented yet

- Noncurrent source-version retention (`uploads_noncurrent_version_expiration_days`),
  pending the processing delay.
- Cleanup of orphaned current sources under `uploads/`.
- The dev player origin for `upload_cors_allowed_origins`.
- Playback CORS (CloudFront response-headers policy).
