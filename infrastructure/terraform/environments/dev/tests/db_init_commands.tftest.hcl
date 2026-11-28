# Offline test (mock providers, plan only): the exact shell commands of the three media-api-db-init
# containers (ecs.tf and db-init/create-roles.sh).
#
# Run by CI (terraform-ci.yml, dev-tests job). Locally:
#   terraform init -backend=false && terraform test -filter=tests/db_init_commands.tftest.hcl

mock_provider "random" {}

mock_provider "aws" {
  override_data {
    target = data.aws_caller_identity.current
    values = { account_id = "099989192901" }
  }
  override_data {
    target = data.aws_availability_zones.available
    values = { names = ["eu-central-1a", "eu-central-1b", "eu-central-1c"] }
  }
  override_resource {
    target          = module.rds.aws_db_instance.this
    override_during = plan
    values = {
      address            = "media-ops-platform-dev.abc123.eu-central-1.rds.amazonaws.com"
      master_user_secret = [{ secret_arn = "arn:aws:secretsmanager:eu-central-1:099989192901:secret:rds!db-x-AbCdEf", kms_key_id = "k", secret_status = "active" }]
    }
  }
  override_resource {
    target          = aws_secretsmanager_secret.db
    override_during = plan
    values          = { arn = "arn:aws:secretsmanager:eu-central-1:099989192901:secret:db-XXXXXX" }
  }
  override_resource {
    target          = aws_cloudwatch_log_group.db_init
    override_during = plan
    values          = { arn = "arn:aws:logs:eu-central-1:099989192901:log-group:/ecs/media-ops-platform-dev/db-init" }
  }
}

# Image variables have no defaults (release.auto.tfvars sets them in real
# plans). Distinct test digests show which task uses which variable.
variables {
  db_init_image = "099989192901.dkr.ecr.eu-central-1.amazonaws.com/media-api@sha256:1111111111111111111111111111111111111111111111111111111111111111"
  api_image     = "099989192901.dkr.ecr.eu-central-1.amazonaws.com/media-api@sha256:2222222222222222222222222222222222222222222222222222222222222222"
}

run "exact_shell_commands" {
  command = plan

  assert {
    condition = (
      jsondecode(aws_ecs_task_definition.db_init.container_definitions)[0].entryPoint == ["/bin/sh", "-c"] &&
      jsondecode(aws_ecs_task_definition.db_init.container_definitions)[0].command == [file("db-init/create-roles.sh")] &&
      strcontains(jsondecode(aws_ecs_task_definition.db_init.container_definitions)[0].command[0], "--command='\\password media_api_migrator'") &&
      strcontains(jsondecode(aws_ecs_task_definition.db_init.container_definitions)[0].command[0], "--command='\\password media_api_app'") &&
      jsondecode(aws_ecs_task_definition.db_init.container_definitions)[2].entryPoint == ["/bin/sh", "-c"] &&
      jsondecode(aws_ecs_task_definition.db_init.container_definitions)[2].command == [
        "set -eu\n: \"$${PGUSER:?}\" \"$${PGPASSWORD:?}\"\nprintf '%s\\n' \"$ROLES_SQL\" | psql --no-psqlrc --quiet --set=ON_ERROR_STOP=1 --set=db=\"$PGDATABASE\" --set=schema=public --set=migrator=media_api_migrator --set=runtime=media_api_app --file=-"
      ] &&
      jsondecode(aws_ecs_task_definition.db_init.container_definitions)[0].user == "postgres" &&
      jsondecode(aws_ecs_task_definition.db_init.container_definitions)[2].user == "postgres" &&
      !can(jsondecode(aws_ecs_task_definition.db_init.container_definitions)[1].user) &&
      !can(jsondecode(aws_ecs_task_definition.db_init.container_definitions)[1].entryPoint) &&
      jsondecode(aws_ecs_task_definition.db_init.container_definitions)[0].startTimeout == 120 &&
      jsondecode(aws_ecs_task_definition.db_init.container_definitions)[1].startTimeout == 120
    )
    error_message = "exact shell commands"
  }
}
