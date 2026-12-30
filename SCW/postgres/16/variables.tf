# Qovery-injected variables (auto-filled from cluster context)
variable "region" {
  type        = string
  description = "Scaleway region"
}

variable "qovery_cluster_name" {
  type        = string
  description = "Qovery cluster name, used as a prefix for resource naming"
}

variable "qovery_cluster_long_id" {
  type        = string
  description = "Qovery cluster long id."
}

variable "qovery_cluster_id" {
  type        = string
  description = "Qovery cluster short id (engine kubernetes_cluster_id)."
}

# User-provided variables
variable "instance_name" {
  type        = string
  description = "Letters, digits, hyphens, underscores; must start with a letter or digit; max 100 chars."

  validation {
    condition     = length(var.instance_name) >= 1 && length(var.instance_name) <= 100
    error_message = "instance_name must be between 1 and 100 characters."
  }

  validation {
    condition     = can(regex("^[a-zA-Z0-9][a-zA-Z0-9_-]*$", var.instance_name))
    error_message = "instance_name must start with a letter or digit and contain only letters, digits, hyphens, and underscores."
  }
}

variable "db_name" {
  type        = string
  description = "Letters, digits, underscores; must start with a letter; max 63 chars. No hyphens."

  validation {
    condition     = length(var.db_name) >= 1 && length(var.db_name) <= 63
    error_message = "db_name must be between 1 and 63 characters."
  }

  validation {
    condition     = can(regex("^[a-zA-Z][a-zA-Z0-9_]*$", var.db_name))
    error_message = "db_name must start with a letter and contain only letters, digits, and underscores. Hyphens are not allowed."
  }
}

variable "db_username" {
  type        = string
  default     = ""
  description = "Leave empty to use qoveryadmin. Letters, digits, underscores, starting with a letter, max 63; not rdb_admin, postgres or pg_*."

  validation {
    condition     = var.db_username == "" || (length(var.db_username) >= 1 && length(var.db_username) <= 63)
    error_message = "db_username must be between 1 and 63 characters."
  }

  validation {
    condition     = var.db_username == "" || (can(regex("^[a-zA-Z][a-zA-Z0-9_]*$", var.db_username)))
    error_message = "db_username must start with a letter and contain only letters, digits, and underscores."
  }

  validation {
    # Scaleway managed PostgreSQL reserved user names (rdb_admin is Scaleway's internal admin)
    condition     = var.db_username == "" || (!contains(["rdb_admin", "postgres"], lower(var.db_username)) && !startswith(lower(var.db_username), "pg_"))
    error_message = "db_username must not be a reserved word. Reserved names: rdb_admin, postgres, and any name starting with 'pg_'."
  }
}

variable "db_password" {
  type        = string
  sensitive   = true
  default     = ""
  description = "Database user password (8–128 chars; must not contain /, @, \", or spaces). Empty generates a 32-character password."

  validation {
    condition     = var.db_password == "" || (length(var.db_password) >= 8 && length(var.db_password) <= 128)
    error_message = "db_password must be between 8 and 128 characters."
  }

  validation {
    condition     = !can(regex("[/@\" ]", var.db_password))
    error_message = "db_password must not contain '/', '@', '\"', or spaces."
  }
}

variable "engine_version" {
  type        = string
  default     = "PostgreSQL-16"
  description = "Engine version (e.g. PostgreSQL-16, PostgreSQL-15)"

  validation {
    condition     = contains(["PostgreSQL-16", "PostgreSQL-15", "PostgreSQL-14"], var.engine_version)
    error_message = "engine_version must be one of: PostgreSQL-16, PostgreSQL-15, PostgreSQL-14."
  }
}

variable "node_type" {
  type        = string
  default     = "DB-DEV-S"
  description = "Scaleway node type. DB-POP2 (fr-par, nl-ams, pl-waw) and RDB-DEDICATED3 (fr-par, nl-ams) need sbs_5k or sbs_15k and volume_size_gb of 10+."
}

variable "volume_type" {
  type        = string
  default     = "lssd"
  description = "lssd = local SSD, only with DB-DEV and DB-GP node types; sbs_5k/sbs_15k = block SSD at 5k/15k IOPS"

  validation {
    condition     = contains(["lssd", "sbs_5k", "sbs_15k"], var.volume_type)
    error_message = "volume_type must be one of: lssd, sbs_5k, sbs_15k."
  }

  validation {
    condition     = var.volume_type != "lssd" || can(regex("(?i)^db-(dev|gp)-", var.node_type))
    error_message = "volume_type lssd (local storage) is only available with first-generation node types (DB-DEV-*, DB-GP-*): set volume_type to sbs_5k or sbs_15k and volume_size_gb to at least 10 for node_type ${var.node_type}."
  }
}

variable "volume_size_gb" {
  type        = number
  default     = 5
  description = "GB, 5–10000"

  validation {
    condition     = var.volume_size_gb >= 5 && var.volume_size_gb <= 10000
    error_message = "volume_size_gb must be between 5 and 10000."
  }
  validation {
    condition     = !can(regex("(?i)^(db-pop2|rdb-dedicated3)-", var.node_type)) ? true : var.volume_size_gb >= 10
    error_message = "DB-POP2 and RDB-DEDICATED3 node types need a block volume of at least 10 GB: set volume_size_gb to 10 or more for node_type ${var.node_type}."
  }
}

variable "encryption_at_rest" {
  type        = bool
  default     = false
  nullable    = false
  description = "Set at creation, block storage only, Scaleway-managed keys; cannot be turned off. An existing database is encrypted through the Scaleway API."

  validation {
    condition     = !var.encryption_at_rest || var.volume_type != "lssd"
    error_message = "encryption_at_rest needs block storage (volume_type sbs_5k or sbs_15k): backups on local storage are logical exports, which Scaleway doesn't encrypt."
  }
}

variable "is_ha_cluster" {
  type        = bool
  default     = false
  description = "Enable high availability cluster mode"
}

variable "activate_backups" {
  type        = bool
  default     = true
  description = "Enable automated backups"
}

variable "backup_schedule_frequency" {
  type        = number
  default     = null
  description = "Leave empty to keep the current schedule (Scaleway sets 24 on a new database). Hours between two backups, 1–24; needs activate_backups."

  validation {
    condition     = var.backup_schedule_frequency == null ? true : (floor(var.backup_schedule_frequency) == var.backup_schedule_frequency && var.backup_schedule_frequency >= 1 && var.backup_schedule_frequency <= 24)
    error_message = "backup_schedule_frequency must be a whole number of hours between 1 and 24."
  }

  validation {
    condition     = var.backup_schedule_frequency == null ? true : var.activate_backups
    error_message = "backup_schedule_frequency needs backups: set activate_backups to true to use a backup schedule."
  }
}

variable "backup_schedule_retention" {
  type        = number
  default     = null
  description = "Leave empty to keep the current schedule (Scaleway sets 7 on a new database). Days each backup is kept, 1–365; needs activate_backups."

  validation {
    condition     = var.backup_schedule_retention == null ? true : (floor(var.backup_schedule_retention) == var.backup_schedule_retention && var.backup_schedule_retention >= 1 && var.backup_schedule_retention <= 365)
    error_message = "backup_schedule_retention must be a whole number of days between 1 and 365."
  }

  validation {
    condition     = var.backup_schedule_retention == null ? true : var.activate_backups
    error_message = "backup_schedule_retention needs backups: set activate_backups to true to use a backup schedule."
  }
}

variable "publicly_accessible" {
  type        = bool
  default     = false
  description = "Expose a public endpoint open to acl_allowed_cidr. Turning it off later keeps the endpoint: delete it in the Scaleway console."
}

variable "acl_allowed_cidr" {
  type        = string
  default     = "0.0.0.0/0"
  description = "Single CIDR, only used when publicly_accessible is true, and then not 0.0.0.0/0. Use the Scaleway console for multi-CIDR allowlists."

  validation {
    # Reject out-of-range octets (>255) and prefixes (>32).
    condition     = can(regex("^((25[0-5]|2[0-4][0-9]|1?[0-9]?[0-9])\\.){3}(25[0-5]|2[0-4][0-9]|1?[0-9]?[0-9])/(3[0-2]|[12]?[0-9])$", var.acl_allowed_cidr))
    error_message = "acl_allowed_cidr must be a valid IPv4 CIDR with octets 0-255 and a prefix 0-32 (e.g. 10.0.0.0/8)."
  }

  validation {
    # Don't expose the database to the entire internet — force an explicit, narrower CIDR.
    condition     = !var.publicly_accessible || var.acl_allowed_cidr != "0.0.0.0/0"
    error_message = "acl_allowed_cidr must not be 0.0.0.0/0 when publicly_accessible is true; specify a narrower CIDR."
  }
}
