# -----------------------------------------------------------------------------
# Scaleway Managed Database MySQL
# -----------------------------------------------------------------------------

# Scaleway tags are bare strings (no KV) — flatten cluster context into "key:value" entries.
locals {
  rdb_tags = [
    "managed-by:qovery-blueprint",
    "blueprint:scaleway-mysql",
    "cluster:${var.qovery_cluster_name}",
    "region:${var.region}",
    "instance:${var.instance_name}",

    # Native-parity Qovery context tags, filled from the qbm.yml context variables.
    # Mirrors the engine's native Scaleway tag set (lib/scaleway/services/mysql).
    "cluster_id:${var.qovery_cluster_id}",
  ]
}

resource "random_password" "master" {
  length      = 32
  min_lower   = 1
  min_upper   = 1
  min_numeric = 1

  # The Scaleway RDB API requires "at least one digit, one uppercase, one lowercase and one
  # special character". The set is narrowed to characters db_password's own pattern accepts
  # (no /, @, " or space) and that need no escaping inside a connection URI.
  special          = true
  min_special      = 1
  override_special = "-_.!*"
}

locals {
  db_username = var.db_username != "" ? var.db_username : "qoveryadmin"
  db_password = var.db_password != "" ? var.db_password : random_password.master.result
}

# Read the private network from the Kapsule cluster rather than by name: clusters Scaleway
# migrated to a private network in 2024 carry one that Qovery did not create or name.
data "scaleway_k8s_cluster" "qovery" {
  name   = "qovery-${var.qovery_cluster_id}"
  region = var.region
}

resource "scaleway_rdb_instance" "this" {
  name           = "${var.qovery_cluster_name}-${var.instance_name}"
  node_type      = var.node_type
  engine         = var.engine_version
  is_ha_cluster  = var.is_ha_cluster
  disable_backup = !var.activate_backups

  backup_schedule_frequency = var.backup_schedule_frequency
  backup_schedule_retention = var.backup_schedule_retention

  volume_type = var.volume_type
  # Scaleway rejects volume_size_in_gb for lssd — size is fixed by node_type there.
  volume_size_in_gb = var.volume_type == "lssd" ? null : var.volume_size_gb

  encryption_at_rest = var.encryption_at_rest

  # Initial admin user — required by the Scaleway provider on instance create.
  user_name = local.db_username
  password  = local.db_password

  region = var.region

  settings = {
    slow_query_log = var.slow_query_log ? "true" : "false"
  }

  tags = local.rdb_tags

  private_network {
    pn_id       = data.scaleway_k8s_cluster.qovery.private_network_id
    enable_ipam = true
  }

  # With a private network set, Scaleway creates a public endpoint only when this block exists.
  # The provider ignores a removed block, so an existing public endpoint survives an update.
  dynamic "load_balancer" {
    for_each = var.publicly_accessible ? [1] : []
    content {}
  }

  # Create-only: encrypting in place copies the data at about 1 h per 100 GB, and the deploy job stops after 3600 s.
  lifecycle {
    ignore_changes = [encryption_at_rest]

    postcondition {
      condition     = !var.encryption_at_rest || coalesce(self.encryption_at_rest, false)
      error_message = "encryption_at_rest is true but this instance isn't encrypted: Qovery sets encryption at creation only. Encrypt an existing database through the Scaleway API (irreversible, about 1 hour per 100 GB, a few seconds of downtime at the end), or set encryption_at_rest back to false."
    }
  }
}

resource "scaleway_rdb_database" "this" {
  instance_id = scaleway_rdb_instance.this.id
  name        = var.db_name
}

# Scaleway grants a new database to its internal superadmin only: without this the admin user
# cannot connect to it.
resource "scaleway_rdb_privilege" "this" {
  instance_id   = scaleway_rdb_instance.this.id
  user_name     = local.db_username
  database_name = scaleway_rdb_database.this.name
  permission    = "all"
}

# The ACL filters the public endpoint only, so it is created only when that endpoint exists.
resource "scaleway_rdb_acl" "this" {
  count       = var.publicly_accessible ? 1 : 0
  instance_id = scaleway_rdb_instance.this.id

  acl_rules {
    ip          = var.acl_allowed_cidr
    description = "qovery-blueprint allowed CIDR"
  }
}
