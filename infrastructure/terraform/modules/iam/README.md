# Module: `iam` (media-api runtime role)

Creates the IAM role the media-api assumes at runtime, plus an inline policy
that only allows presigned source uploads.

| Granted | On | Why |
|---|---|---|
| `s3:PutObject` | `<bucket>/<upload_prefix>/*` | S3 authorises a presigned `PUT` with the signer's permissions |
| `s3:GetObject` | `<bucket>/<upload_prefix>/*` | `HeadObject` (upload verification) is authorised by `s3:GetObject` |

The statement is also restricted with `s3:ResourceAccount = bucket_account_id`.

**Deliberately not granted:**
- `s3:ListBucket`. Without it, `HeadObject` on a missing key returns 403, which media-api treats as "not uploaded yet".
- `s3:GetObjectVersion`. That belongs to the future processing role.
- Delete, ACL, tagging and bucket-configuration actions.
- Anything under the served `media/` prefix.
- KMS. The bucket uses SSE-S3.

## Trust policy

The caller supplies the complete trust policy as `trust_policy_json`. The module
does not choose a compute platform. Validation rejects invalid JSON, a missing
`Statement`, `Principal: "*"`, `Principal.AWS: "*"` and `NotPrincipal`.

Example trust policies for the eventual platform:

```hcl
# ECS task role
trust_policy_json = jsonencode({
  Version = "2012-10-17"
  Statement = [{
    Effect    = "Allow"
    Principal = { Service = "ecs-tasks.amazonaws.com" }
    Action    = "sts:AssumeRole"
    Condition = { StringEquals = { "aws:SourceAccount" = "<account-id>" } }
  }]
})

# EKS Pod Identity
trust_policy_json = jsonencode({
  Version = "2012-10-17"
  Statement = [{
    Effect    = "Allow"
    Principal = { Service = "pods.eks.amazonaws.com" }
    Action    = ["sts:AssumeRole", "sts:TagSession"]
  }]
})
```

## Inputs

| Name | Default | Notes |
|---|---|---|
| `role_name` | — | IAM role name |
| `trust_policy_json` | — | Full assume-role policy (JSON) |
| `bucket_arn` | — | Bucket ARN, no key path |
| `bucket_account_id` | — | 12-digit owner account |
| `upload_prefix` | `uploads` | Must match media-api `S3_UPLOAD_PREFIX` |
| `media_path_prefix` | `media` | Must match `CLOUDFRONT_MEDIA_PATH_PREFIX`; must not overlap `upload_prefix` |
| `permissions_boundary_arn` | `null` | Optional |
| `max_session_duration` | `3600` | 3600–43200 seconds |
| `tags` | `{}` | |

Outputs: `role_arn`, `role_name`, `upload_objects_arn`, `permissions_boundary_arn`, `assume_role_policy`.

## Usage

Used by `environments/dev/api.tf` (`module.api_task_role`, the media-api ECS task role).

```hcl
module "media_api_runtime_role" {
  source = "../../modules/iam"

  role_name         = "media-api-runtime-dev"
  trust_policy_json = jsonencode({ ... }) # chosen with the compute platform
  bucket_arn        = module.s3.bucket_arn
  bucket_account_id = data.aws_caller_identity.current.account_id
}
```

Matching media-api settings: `OBJECT_STORE_DRIVER=s3`, `S3_BUCKET=<bucket>`,
`S3_UPLOAD_PREFIX=uploads`, `S3_EXPECTED_BUCKET_OWNER=<account-id>`.

## Tests

The tests use a mocked provider and need no AWS credentials:

```sh
cd infrastructure/terraform/modules/iam
terraform init -backend=false && terraform test
```
