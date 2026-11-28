# Release record for dev: the media-api images Terraform deploys.
#
# Loaded automatically by Terraform. This is the only place these values
# are set. Change them through a reviewed commit.
# Release order: docs/deployment/dev-api.md#releasing-a-new-image

# Matches the currently registered media-api-db-init task definition.
# This does not confirm that DB init has been run with this image.
db_init_image = "099989192901.dkr.ecr.eu-central-1.amazonaws.com/media-api@sha256:b61a24c996555e5a0f752b21c4e058650a7a120198457fa651a552ddf5205086"

# Matches the currently registered media-api task definition.
api_image = "099989192901.dkr.ecr.eu-central-1.amazonaws.com/media-api@sha256:b61a24c996555e5a0f752b21c4e058650a7a120198457fa651a552ddf5205086"
