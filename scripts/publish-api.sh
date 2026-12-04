#!/usr/bin/env bash
set -Eeuo pipefail

# Configuration
AWS_REGION="${AWS_REGION:-eu-central-1}"
EXPECTED_ACCOUNT_ID="099989192901"
REPOSITORY="media-api"

# Resolve sibling backend repository
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
INFRA_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
BACKEND_DIR="${BACKEND_DIR:-${INFRA_ROOT}/../media-api}"

# Validate prerequisites
for command in aws docker git; do
  command -v "$command" >/dev/null 2>&1 || {
    echo "ERROR: Required command not found: $command" >&2
    exit 1
  }
done

if [[ ! -f "${BACKEND_DIR}/deployments/docker/Dockerfile" ]]; then
  echo "ERROR: Backend Dockerfile not found: ${BACKEND_DIR}" >&2
  exit 1
fi

# Require a clean backend repository so the image matches its Git SHA
if [[ -n "$(git -C "$BACKEND_DIR" status --porcelain)" ]]; then
  echo "ERROR: Backend repository has uncommitted changes." >&2
  echo "Commit or discard changes before publishing." >&2
  exit 1
fi

# Full 40-character commit SHA: the same image tag and VERSION as
# .github/workflows/publish-api.yml.
GIT_SHA="$(git -C "$BACKEND_DIR" rev-parse HEAD)"
if [[ ! "$GIT_SHA" =~ ^[0-9a-f]{40}$ ]]; then
  echo "ERROR: Unexpected commit SHA format: $GIT_SHA" >&2
  exit 1
fi

# Verify AWS identity
ACCOUNT_ID="$(aws sts get-caller-identity \
  --query Account --output text)"

if [[ "$ACCOUNT_ID" != "$EXPECTED_ACCOUNT_ID" ]]; then
  echo "ERROR: Unexpected AWS account: $ACCOUNT_ID" >&2
  exit 1
fi

REGISTRY="${ACCOUNT_ID}.dkr.ecr.${AWS_REGION}.amazonaws.com"
IMAGE="${REGISTRY}/${REPOSITORY}:${GIT_SHA}"

# Verify ECR repository exists
aws ecr describe-repositories \
  --repository-names "$REPOSITORY" \
  --region "$AWS_REGION" >/dev/null

echo "======================================"
echo "Backend:   $BACKEND_DIR"
echo "Commit:    $GIT_SHA"
echo "Image:     $IMAGE"
echo "Platform:  linux/amd64"
echo "======================================"

# Authenticate Docker with ECR
aws ecr get-login-password --region "$AWS_REGION" \
  | docker login \
      --username AWS \
      --password-stdin "$REGISTRY"

# Build and push
docker buildx build \
  --platform linux/amd64 \
  --build-arg VERSION="$GIT_SHA" \
  --push \
  --tag "$IMAGE" \
  --file "${BACKEND_DIR}/deployments/docker/Dockerfile" \
  "$BACKEND_DIR"

# Verify published image
aws ecr describe-images \
  --repository-name "$REPOSITORY" \
  --image-ids imageTag="$GIT_SHA" \
  --region "$AWS_REGION" \
  --query 'imageDetails[0].[imageTags[0],imageDigest,imageSizeInBytes]' \
  --output table

echo "SUCCESS: Image published to ECR."
