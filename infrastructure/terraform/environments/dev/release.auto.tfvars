# Release record for dev: the media-api images Terraform deploys.
#
# Loaded automatically by Terraform. This is the only place these values
# are set. Change them through a reviewed commit.
# Release order: docs/deployment/dev-api.md#releasing-a-new-image

# Matches the currently registered media-api-db-init task definition.
# This does not confirm that DB init has been run with this image.
db_init_image = "099989192901.dkr.ecr.eu-central-1.amazonaws.com/media-api@sha256:17fb85d79b594f8146ca5a6d88c477abeb080ae66384154952c2e7808d958054"

# Matches the currently registered media-api task definition.
api_image = "099989192901.dkr.ecr.eu-central-1.amazonaws.com/media-api@sha256:17fb85d79b594f8146ca5a6d88c477abeb080ae66384154952c2e7808d958054"
