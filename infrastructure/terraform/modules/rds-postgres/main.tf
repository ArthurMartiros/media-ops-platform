# Lean single-AZ RDS for PostgreSQL for media-api.
#
# - Private only: existing private subnets and an existing security group
#   (ingress is managed in modules/security-groups).
# - The master password is generated and stored by RDS in Secrets Manager;
#   it never appears in Terraform configuration or state. RDS rotates it
#   every 7 days by default, so the role bootstrap must fetch the current
#   value from the secret each time it runs and never reuse a saved copy.
# - The master user is for bootstrap only. media-api uses its own
#   media_api_migrator and media_api_app roles.
# - Engine version is pinned exactly and minor auto-upgrade is off. If AWS
#   force-upgrades an end-of-support minor version, update engine_version to
#   the new version, otherwise plans will try (and fail) to downgrade.
# - Every destroy leaves a final snapshot, named once at creation time so
#   repeated destroy/recreate cycles never collide. Final snapshots are kept
#   (and billed as snapshot storage) until deleted manually.

locals {
  db_name         = "media_api"
  master_username = "media_admin"
  port            = 5432

  # UTC, non-overlapping. Backups run first, maintenance afterwards.
  backup_window      = "02:00-03:00"
  maintenance_window = "sun:03:30-sun:04:30"

  tags = merge(var.tags, { Name = var.identifier })
}

resource "aws_db_subnet_group" "this" {
  name        = "${var.identifier}-subnets"
  description = "Private subnets for ${var.identifier}"
  subnet_ids  = var.subnet_ids

  tags = local.tags
}

resource "aws_db_instance" "this" {
  identifier = var.identifier

  engine         = "postgres"
  engine_version = var.engine_version
  instance_class = var.instance_class

  # Exact version pin: automatic minor upgrades would drift from it.
  auto_minor_version_upgrade  = false
  allow_major_version_upgrade = false

  storage_type      = "gp3"
  allocated_storage = var.allocated_storage
  storage_encrypted = true

  db_name  = local.db_name
  username = local.master_username
  port     = local.port

  manage_master_user_password = true
  ca_cert_identifier          = "rds-ca-rsa2048-g1"

  db_subnet_group_name   = aws_db_subnet_group.this.name
  vpc_security_group_ids = [var.security_group_id]
  publicly_accessible    = false
  multi_az               = false

  backup_retention_period = var.backup_retention_period
  backup_window           = local.backup_window
  maintenance_window      = local.maintenance_window
  copy_tags_to_snapshot   = true

  deletion_protection       = var.deletion_protection
  skip_final_snapshot       = false
  final_snapshot_identifier = "${var.identifier}-final-${formatdate("YYYYMMDDhhmmss", timestamp())}"

  # Class and storage changes wait for the maintenance window.
  apply_immediately = false

  performance_insights_enabled    = false
  monitoring_interval             = 0
  enabled_cloudwatch_logs_exports = [] # PostgreSQL log export disabled (cost)

  tags = local.tags

  lifecycle {
    # Keep the snapshot name chosen at creation; timestamp() would otherwise
    # change it on every plan.
    ignore_changes = [final_snapshot_identifier]
  }
}
