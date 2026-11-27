# Offline tests: mocked AWS provider, no credentials required.
#   cd infrastructure/terraform/modules/rds-postgres && terraform init -backend=false && terraform test
#
# Plan runs assert resource arguments. The final snapshot name uses
# timestamp(), which is unknown until apply, so it is asserted in a mocked
# apply run (last, because apply runs share state with later runs).

mock_provider "aws" {
  # Computed attributes made known at plan time so outputs can be asserted.
  override_resource {
    target          = aws_db_instance.this
    override_during = plan
    values = {
      address = "media-ops-platform-dev.abc123.eu-central-1.rds.amazonaws.com"
      master_user_secret = [{
        secret_arn    = "arn:aws:secretsmanager:eu-central-1:111111111111:secret:rds!db-test"
        kms_key_id    = "alias/aws/secretsmanager"
        secret_status = "active"
      }]
    }
  }
}

mock_provider "aws" {
  alias = "apply"
}

variables {
  identifier        = "media-ops-platform-dev"
  subnet_ids        = ["subnet-0aaa1111", "subnet-0bbb2222"]
  security_group_id = "sg-07df47c5"
}

run "defaults" {
  command = plan

  assert {
    condition = (
      aws_db_instance.this.engine == "postgres" &&
      aws_db_instance.this.engine_version == "18.7" &&
      aws_db_instance.this.instance_class == "db.t4g.micro" &&
      aws_db_instance.this.auto_minor_version_upgrade == false &&
      aws_db_instance.this.allow_major_version_upgrade == false
    )
    error_message = "Expected PostgreSQL 18.7 on db.t4g.micro with no automatic upgrades."
  }

  assert {
    condition = (
      aws_db_instance.this.storage_type == "gp3" &&
      aws_db_instance.this.allocated_storage == 20 &&
      aws_db_instance.this.storage_encrypted == true
    )
    error_message = "Expected 20 GiB encrypted gp3 storage."
  }

  assert {
    condition = (
      aws_db_instance.this.publicly_accessible == false &&
      aws_db_instance.this.multi_az == false &&
      aws_db_instance.this.vpc_security_group_ids == toset(["sg-07df47c5"]) &&
      aws_db_instance.this.db_subnet_group_name == "media-ops-platform-dev-subnets" &&
      aws_db_subnet_group.this.subnet_ids == toset(["subnet-0aaa1111", "subnet-0bbb2222"])
    )
    error_message = "Instance must be private, single-AZ, in the supplied subnets and security group."
  }

  assert {
    condition = (
      aws_db_subnet_group.this.name == "media-ops-platform-dev-subnets" &&
      aws_db_subnet_group.this.description == "Private subnets for media-ops-platform-dev"
    )
    error_message = "Unexpected subnet group name or description."
  }

  assert {
    condition = (
      aws_db_instance.this.db_name == "media_api" &&
      aws_db_instance.this.port == 5432 &&
      aws_db_instance.this.manage_master_user_password == true &&
      aws_db_instance.this.password == null &&
      aws_db_instance.this.ca_cert_identifier == "rds-ca-rsa2048-g1"
    )
    error_message = "Expected database media_api on 5432, RDS-managed master password and the pinned CA."
  }

  assert {
    condition = (
      aws_db_instance.this.backup_retention_period == 1 &&
      aws_db_instance.this.backup_window == "02:00-03:00" &&
      aws_db_instance.this.maintenance_window == "sun:03:30-sun:04:30" &&
      aws_db_instance.this.copy_tags_to_snapshot == true &&
      aws_db_instance.this.deletion_protection == true &&
      aws_db_instance.this.skip_final_snapshot == false
    )
    error_message = "Expected 1-day backups, fixed windows, tagged snapshots, deletion protection and a required final snapshot."
  }

  assert {
    condition = (
      aws_db_instance.this.performance_insights_enabled == false &&
      aws_db_instance.this.monitoring_interval == 0 &&
      length(aws_db_instance.this.enabled_cloudwatch_logs_exports) == 0 &&
      aws_db_instance.this.apply_immediately == false
    )
    error_message = "Performance Insights, Enhanced Monitoring and log exports must be off; changes must not apply immediately."
  }

  assert {
    condition = (
      aws_db_instance.this.tags == tomap({ Name = "media-ops-platform-dev" }) &&
      aws_db_subnet_group.this.tags == tomap({ Name = "media-ops-platform-dev" })
    )
    error_message = "Both resources must carry the Name tag."
  }

  assert {
    condition = (
      output.endpoint == "media-ops-platform-dev.abc123.eu-central-1.rds.amazonaws.com" &&
      output.port == 5432 &&
      output.db_name == "media_api" &&
      output.master_secret_arn == "arn:aws:secretsmanager:eu-central-1:111111111111:secret:rds!db-test"
    )
    error_message = "Outputs must expose endpoint, port, database name and master secret ARN."
  }
}

run "configurable_values" {
  command = plan

  variables {
    identifier              = "media-api-test"
    engine_version          = "18.8"
    instance_class          = "db.t4g.small"
    allocated_storage       = 50
    backup_retention_period = 7
    deletion_protection     = false
    tags                    = { Purpose = "test", Name = "overridden" }
  }

  assert {
    condition = (
      aws_db_instance.this.identifier == "media-api-test" &&
      aws_db_instance.this.engine_version == "18.8" &&
      aws_db_instance.this.instance_class == "db.t4g.small" &&
      aws_db_instance.this.allocated_storage == 50 &&
      aws_db_instance.this.backup_retention_period == 7 &&
      aws_db_instance.this.deletion_protection == false
    )
    error_message = "Configurable inputs must be passed through."
  }

  # Turning off deletion protection must not skip the final snapshot.
  assert {
    condition     = aws_db_instance.this.skip_final_snapshot == false
    error_message = "A final snapshot is always required."
  }

  # Name always follows the identifier, even if callers pass a Name tag.
  assert {
    condition = (
      aws_db_instance.this.tags == tomap({ Purpose = "test", Name = "media-api-test" }) &&
      aws_db_subnet_group.this.tags == tomap({ Purpose = "test", Name = "media-api-test" })
    )
    error_message = "Caller tags must be merged with Name = identifier."
  }
}

run "accepts_max_length_identifier" {
  command = plan

  variables {
    identifier = "media-ops-platform-dev-identifier-ok-1234" # 41 characters
  }

  assert {
    condition     = aws_db_instance.this.identifier == "media-ops-platform-dev-identifier-ok-1234"
    error_message = "A 41-character identifier must be accepted."
  }
}

# --- rejected inputs --------------------------------------------------------

run "rejects_bad_identifier" {
  command = plan
  variables { identifier = "Media_DB" }
  expect_failures = [var.identifier]
}

run "rejects_identifier_trailing_hyphen" {
  command = plan
  variables { identifier = "media-db-" }
  expect_failures = [var.identifier]
}

run "rejects_identifier_double_hyphen" {
  command = plan
  variables { identifier = "media--db" }
  expect_failures = [var.identifier]
}

run "rejects_identifier_leading_digit" {
  command = plan
  variables { identifier = "1media-db" }
  expect_failures = [var.identifier]
}

run "rejects_identifier_too_long" {
  command = plan
  variables { identifier = "media-ops-platform-dev-identifier-ok-12345" } # 42 characters
  expect_failures = [var.identifier]
}

run "rejects_single_subnet" {
  command = plan
  variables { subnet_ids = ["subnet-0aaa1111"] }
  expect_failures = [var.subnet_ids]
}

run "rejects_duplicate_subnets" {
  command = plan
  variables { subnet_ids = ["subnet-0aaa1111", "subnet-0aaa1111"] }
  expect_failures = [var.subnet_ids]
}

run "rejects_malformed_subnet_id" {
  command = plan
  variables { subnet_ids = ["subnet-0aaa1111", "subnet-ZZZZ"] }
  expect_failures = [var.subnet_ids]
}

run "rejects_bad_security_group" {
  command = plan
  variables { security_group_id = "internal-services" }
  expect_failures = [var.security_group_id]
}

run "rejects_malformed_security_group_id" {
  command = plan
  variables { security_group_id = "sg-GHIJ" }
  expect_failures = [var.security_group_id]
}

run "rejects_major_only_engine_version" {
  command = plan
  variables { engine_version = "18" }
  expect_failures = [var.engine_version]
}

run "rejects_bad_instance_class" {
  command = plan
  variables { instance_class = "t4g.micro" }
  expect_failures = [var.instance_class]
}

run "rejects_small_storage" {
  command = plan
  variables { allocated_storage = 10 }
  expect_failures = [var.allocated_storage]
}

run "rejects_large_storage" {
  command = plan
  variables { allocated_storage = 1001 }
  expect_failures = [var.allocated_storage]
}

run "rejects_fractional_storage" {
  command = plan
  variables { allocated_storage = 20.5 }
  expect_failures = [var.allocated_storage]
}

run "rejects_disabled_backups" {
  command = plan
  variables { backup_retention_period = 0 }
  expect_failures = [var.backup_retention_period]
}

run "rejects_excessive_backup_retention" {
  command = plan
  variables { backup_retention_period = 36 }
  expect_failures = [var.backup_retention_period]
}

run "rejects_fractional_backup_retention" {
  command = plan
  variables { backup_retention_period = 1.5 }
  expect_failures = [var.backup_retention_period]
}

# --- final snapshot name (mocked apply; keep last) ---------------------------

run "final_snapshot_name_is_timestamped" {
  command = apply

  # Separate mock without plan-time overrides, so apply-time values stay
  # consistent with the plan.
  providers = {
    aws = aws.apply
  }

  assert {
    condition = (
      startswith(aws_db_instance.this.final_snapshot_identifier, "media-ops-platform-dev-final-") &&
      can(regex("^media-ops-platform-dev-final-[0-9]{14}$", aws_db_instance.this.final_snapshot_identifier))
    )
    error_message = "Final snapshot must be <identifier>-final-YYYYMMDDhhmmss."
  }

  assert {
    condition     = aws_db_instance.this.skip_final_snapshot == false
    error_message = "A final snapshot is always required."
  }
}
