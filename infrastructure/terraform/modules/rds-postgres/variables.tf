variable "identifier" {
  description = "RDS instance identifier. Also prefixes the subnet group and final snapshot names. Treat as immutable: changing it replaces the subnet group while the instance still uses it."
  type        = string

  validation {
    condition = (
      can(regex("^[a-z][a-z0-9-]{0,40}$", var.identifier)) &&
      !strcontains(var.identifier, "--") &&
      !endswith(var.identifier, "-")
    )
    error_message = "identifier must start with a lowercase letter, use only lowercase letters, digits and single hyphens, not end with a hyphen, and be at most 41 characters (room for the -final-YYYYMMDDhhmmss snapshot suffix)."
  }
}

variable "subnet_ids" {
  description = "Existing private subnet IDs for the DB subnet group. At least two; AWS rejects them at apply time unless they span two availability zones."
  type        = list(string)

  validation {
    condition = (
      length(var.subnet_ids) >= 2 &&
      length(distinct(var.subnet_ids)) == length(var.subnet_ids) &&
      alltrue([for s in var.subnet_ids : can(regex("^subnet-[0-9a-f]+$", s))])
    )
    error_message = "subnet_ids must contain at least two distinct subnet IDs (subnet-...)."
  }
}

variable "security_group_id" {
  description = "Existing security group attached to the instance. Ingress rules are managed elsewhere."
  type        = string

  validation {
    condition     = can(regex("^sg-[0-9a-f]+$", var.security_group_id))
    error_message = "security_group_id must be a security group ID (sg-...)."
  }
}

variable "engine_version" {
  description = "Exact PostgreSQL engine version (major.minor). Minor auto-upgrade is disabled so this pin does not drift. If AWS force-upgrades an end-of-support minor version, update this value to match."
  type        = string
  default     = "18.7"

  validation {
    condition     = can(regex("^[1-9][0-9]*\\.[0-9]+$", var.engine_version))
    error_message = "engine_version must be an exact major.minor version, for example 18.7."
  }
}

variable "instance_class" {
  description = "RDS instance class."
  type        = string
  default     = "db.t4g.micro"

  validation {
    condition     = can(regex("^db\\.[a-z0-9]+\\.[a-z0-9]+$", var.instance_class))
    error_message = "instance_class must look like db.<family>.<size>, for example db.t4g.micro."
  }
}

variable "allocated_storage" {
  description = "gp3 storage in GiB (no storage autoscaling). May only be increased: RDS cannot shrink allocated storage."
  type        = number
  default     = 20

  validation {
    condition     = var.allocated_storage == floor(var.allocated_storage) && var.allocated_storage >= 20 && var.allocated_storage <= 1000
    error_message = "allocated_storage must be a whole number of GiB between 20 (gp3 minimum) and 1000."
  }
}

variable "backup_retention_period" {
  description = "Automated backup retention in days. Backups cannot be disabled."
  type        = number
  default     = 1

  validation {
    condition     = var.backup_retention_period == floor(var.backup_retention_period) && var.backup_retention_period >= 1 && var.backup_retention_period <= 35
    error_message = "backup_retention_period must be a whole number of days between 1 and 35."
  }
}

variable "deletion_protection" {
  description = "Block instance deletion. Must be set to false (and applied) before the instance can be destroyed. A final snapshot is always taken and is billed until deleted manually."
  type        = bool
  default     = true
  nullable    = false
}

variable "tags" {
  description = "Tags applied to the subnet group and instance."
  type        = map(string)
  default     = {}
}
