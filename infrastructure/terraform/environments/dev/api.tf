# media-api on ECS Fargate (dev): IAM roles, log group and task definition.
#
# The ECS service and ALB that run it are in api-service.tf.
# Runbook: docs/deployment/dev-api.md
#
# Network (chosen by the future service): the app security group
# (module.security_groups.private_app_sg_id), which already allows 443
# egress (ECR, Secrets Manager, Logs, S3, Cognito JWKS) and 5432 to RDS.
#
# Secrets: DATABASE_URL is injected by ECS from the db-app secret (execution
# role). The CloudFront private key is read at runtime by media-api itself
# (CLOUDFRONT_PRIVATE_KEY_SOURCE=secretsmanager, task role). No secret value
# appears in this configuration, the task definition or state.

locals {
  api_name = "${var.project_name}-${var.environment}-api"

  # ECR repository of the API image, for the execution role's pull scope
  # (pattern in ecs.tf: 0 account, 1 region, 2 repository).
  api_image_parts = regex(local.ecr_image_pattern, var.api_image)
  api_repository_arn = format(
    "arn:aws:ecr:%s:%s:repository/%s",
    local.api_image_parts[1],
    local.api_image_parts[0],
    local.api_image_parts[2]
  )

  # Upload prefix shared by the task role policy and S3_UPLOAD_PREFIX.
  api_upload_prefix = "uploads"

  # Confused-deputy guard for both API roles: only ECS acting for this
  # account, in this region.
  api_ecs_tasks_trust_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid       = "EcsTasksInThisAccount"
      Effect    = "Allow"
      Principal = { Service = "ecs-tasks.amazonaws.com" }
      Action    = "sts:AssumeRole"
      Condition = {
        StringEquals = { "aws:SourceAccount" = data.aws_caller_identity.current.account_id }
        ArnLike      = { "aws:SourceArn" = "arn:aws:ecs:${var.aws_region}:${data.aws_caller_identity.current.account_id}:*" }
      }
    }]
  })

  api_environment = [
    { name = "APP_ENV", value = var.environment },
    { name = "APP_PORT", value = "8080" },
    { name = "APP_STORAGE_DRIVER", value = "postgres" },
    { name = "AWS_REGION", value = var.aws_region },

    # Cognito access tokens (docs/deployment/dev-cognito.md).
    { name = "JWT_ISSUER", value = local.cognito_issuer },
    { name = "JWT_JWKS_URL", value = "${local.cognito_issuer}/.well-known/jwks.json" },
    { name = "JWT_AUDIENCE", value = aws_cognito_user_pool_client.api.id },
    { name = "JWT_AUDIENCE_CLAIM", value = "client_id" },

    # Signed cookies. The private key is fetched by media-api with the task
    # role; AWS_SECRET_NAME holds the secret's ARN (an identifier, not a value).
    { name = "CLOUDFRONT_DOMAIN", value = module.cloudfront.cloudfront_domain_name },
    { name = "CLOUDFRONT_PUBLIC_KEY_ID", value = module.cloudfront.cloudfront_public_key_id },
    { name = "CLOUDFRONT_PRIVATE_KEY_SOURCE", value = "secretsmanager" },
    { name = "AWS_SECRET_NAME", value = aws_secretsmanager_secret.cloudfront_private_key.arn },

    # Presigned source uploads (task role: uploads/* only).
    { name = "OBJECT_STORE_DRIVER", value = "s3" },
    { name = "S3_BUCKET", value = module.s3.bucket_id },
    { name = "S3_UPLOAD_PREFIX", value = local.api_upload_prefix },
    { name = "S3_EXPECTED_BUCKET_OWNER", value = data.aws_caller_identity.current.account_id },
  ]

  api_container = {
    name      = "media-api"
    image     = var.api_image
    essential = true

    # Image ENTRYPOINT is /usr/local/bin/media-api (serves by default) and it
    # runs as nonroot 65532.
    readonlyRootFilesystem = true
    linuxParameters        = { capabilities = { add = [], drop = ["ALL"] } }

    # hostPort and protocol are what ECS stores for awsvpc; declared so the
    # plan matches the registered revision.
    portMappings = [{ containerPort = 8080, hostPort = 8080, protocol = "tcp" }]

    environment = local.api_environment
    secrets = [
      { name = "DATABASE_URL", valueFrom = "${aws_secretsmanager_secret.db["app"].arn}:database_url::" },
    ]

    # The image's own probe (distroless has no curl); ECS ignores Docker
    # HEALTHCHECK, so it is repeated here with every field ECS stores.
    healthCheck = {
      command     = ["CMD", "/usr/local/bin/media-api", "healthcheck"]
      interval    = 30
      timeout     = 5
      retries     = 3
      startPeriod = 15
    }
    # Above APP_SHUTDOWN_TIMEOUT_SECONDS (default 20) so requests can drain.
    stopTimeout = 30

    logConfiguration = {
      logDriver = "awslogs"
      options = {
        awslogs-group         = aws_cloudwatch_log_group.api.name
        awslogs-region        = var.aws_region
        awslogs-stream-prefix = "api"
      }
    }

    # Empty defaults that ECS stores and returns (see ecs.tf).
    mountPoints    = []
    systemControls = []
    volumesFrom    = []
  }
}

resource "aws_cloudwatch_log_group" "api" {
  name              = "/ecs/${var.project_name}-${var.environment}/api"
  retention_in_days = 14
}

# --- Task execution role (used by ECS/Fargate, not by the application) ---

resource "aws_iam_role" "api_execution" {
  name        = "${local.api_name}-execution"
  description = "ECS task execution role for media-api: pull image, write logs, inject the db-app secret"

  # Administrator-managed boundary, created outside Terraform; must exist
  # before this role is created or updated. See docs/deployment/dev-api.md
  permissions_boundary = var.api_execution_boundary_arn
  assume_role_policy   = local.api_ecs_tasks_trust_policy
}

resource "aws_iam_role_policy" "api_execution" {
  name = "api-execution"
  role = aws_iam_role.api_execution.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        # Registry login token; this action has no resource-level scoping.
        Sid      = "EcrAuthToken"
        Effect   = "Allow"
        Action   = "ecr:GetAuthorizationToken"
        Resource = "*"
      },
      {
        Sid      = "EcrPullMediaApi"
        Effect   = "Allow"
        Action   = ["ecr:BatchCheckLayerAvailability", "ecr:BatchGetImage", "ecr:GetDownloadUrlForLayer"]
        Resource = local.api_repository_arn
      },
      {
        Sid      = "WriteApiLogs"
        Effect   = "Allow"
        Action   = ["logs:CreateLogStream", "logs:PutLogEvents"]
        Resource = "${aws_cloudwatch_log_group.api.arn}:log-stream:*"
      },
      {
        # db-app secret only (AWS-managed key: no KMS permission).
        Sid      = "ReadDbAppSecret"
        Effect   = "Allow"
        Action   = "secretsmanager:GetSecretValue"
        Resource = aws_secretsmanager_secret.db["app"].arn
      },
    ]
  })
}

# --- Task role (credentials media-api itself uses) ---
# The runtime-role module grants s3:PutObject/s3:GetObject on uploads/* only
# (presign + HeadObject), restricted to the bucket owner account.

module "api_task_role" {
  source = "../../modules/iam"

  role_name                = "${local.api_name}-task"
  trust_policy_json        = local.api_ecs_tasks_trust_policy
  permissions_boundary_arn = var.api_task_boundary_arn

  bucket_arn        = module.s3.bucket_arn
  bucket_account_id = data.aws_caller_identity.current.account_id
  upload_prefix     = local.api_upload_prefix
}

resource "aws_iam_role_policy" "api_task_cloudfront_key" {
  name = "api-task-cloudfront-private-key"
  role = module.api_task_role.role_name

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      # The CloudFront signing key only (AWS-managed key: no KMS permission).
      Sid      = "ReadCloudFrontPrivateKey"
      Effect   = "Allow"
      Action   = "secretsmanager:GetSecretValue"
      Resource = aws_secretsmanager_secret.cloudfront_private_key.arn
    }]
  })
}

resource "aws_ecs_task_definition" "api" {
  family                   = "media-api"
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  cpu                      = "256"
  memory                   = "512"
  execution_role_arn       = aws_iam_role.api_execution.arn
  task_role_arn            = module.api_task_role.role_arn

  # Keep superseded revisions ACTIVE when a release replaces this resource
  # (Terraform only drops them from state). ECS can't move a service onto an
  # INACTIVE revision, so deregistering would block rollbacks to the previous
  # image. Old revisions accumulate and survive `terraform destroy`; clean
  # them up deliberately. Not set on media-api-db-init: old migration
  # revisions should not stay runnable.
  skip_destroy = true

  runtime_platform {
    operating_system_family = "LINUX"
    cpu_architecture        = "X86_64"
  }

  container_definitions = jsonencode([local.api_container])
}
