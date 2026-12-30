mock_provider "scaleway" {
  # The instance's private network takes a UUID, which a mocked string isn't.
  mock_data "scaleway_k8s_cluster" {
    defaults = {
      private_network_id = "11111111-1111-1111-1111-111111111111"
    }
  }
}

mock_provider "random" {}

variables {
  region                 = "fr-par"
  qovery_cluster_name    = "test-cluster"
  qovery_cluster_id      = "z12345678"
  qovery_cluster_long_id = "12345678-1234-1234-1234-123456789012"
  instance_name          = "my-db"
  db_name                = "mydb"
}

run "defaults_keep_encryption_off_on_lssd" {
  command = plan

  assert {
    condition     = scaleway_rdb_instance.this.encryption_at_rest == false
    error_message = "With the defaults, encryption at rest must stay off."
  }

  assert {
    condition     = scaleway_rdb_instance.this.volume_type == "lssd"
    error_message = "The default volume_type must stay lssd."
  }

  # The instance's schedule attributes are Optional + Computed, so unknown in a plan: check the inputs.
  assert {
    condition     = var.backup_schedule_frequency == null && var.backup_schedule_retention == null
    error_message = "With the defaults, no backup schedule may be sent: Scaleway keeps its own."
  }
}

run "ha_pop2_encrypted" {
  command = plan

  variables {
    engine_version            = "PostgreSQL-16"
    node_type                 = "DB-POP2-8C-32G"
    volume_type               = "sbs_5k"
    volume_size_gb            = 300
    is_ha_cluster             = true
    encryption_at_rest        = true
    backup_schedule_frequency = 24
    backup_schedule_retention = 30
  }

  assert {
    condition     = scaleway_rdb_instance.this.encryption_at_rest == true
    error_message = "encryption_at_rest must reach the instance."
  }

  assert {
    condition     = scaleway_rdb_instance.this.volume_size_in_gb == 300
    error_message = "volume_size_gb must reach the instance on block storage."
  }

  assert {
    condition     = scaleway_rdb_instance.this.backup_schedule_frequency == 24 && scaleway_rdb_instance.this.backup_schedule_retention == 30
    error_message = "The backup schedule must reach the instance."
  }
}

run "schedule_edge_values" {
  command = plan

  variables {
    backup_schedule_frequency = 1
    backup_schedule_retention = 365
  }
}

run "lssd_with_gp" {
  command = plan

  variables {
    node_type = "DB-GP-XS"
  }
}

run "pop2_with_lssd" {
  command = plan

  variables {
    node_type      = "DB-POP2-2C-8G"
    volume_size_gb = 10
  }

  expect_failures = [var.volume_type]
}

run "pop2_block_volume_below_10_gb" {
  command = plan

  variables {
    node_type      = "DB-POP2-2C-8G"
    volume_type    = "sbs_5k"
    volume_size_gb = 9
  }

  expect_failures = [var.volume_size_gb]
}

run "dedicated3_encrypted_ha" {
  command = plan

  variables {
    node_type          = "RDB-DEDICATED3-8C-32G"
    volume_type        = "sbs_5k"
    volume_size_gb     = 300
    is_ha_cluster      = true
    encryption_at_rest = true
  }

  assert {
    condition     = scaleway_rdb_instance.this.node_type == "RDB-DEDICATED3-8C-32G"
    error_message = "node_type must reach the instance."
  }

  assert {
    condition     = scaleway_rdb_instance.this.volume_size_in_gb == 300
    error_message = "volume_size_gb must reach the instance on block storage."
  }

  assert {
    condition     = scaleway_rdb_instance.this.encryption_at_rest == true
    error_message = "encryption_at_rest must reach the instance."
  }

  assert {
    condition     = scaleway_rdb_instance.this.is_ha_cluster == true
    error_message = "is_ha_cluster must reach the instance."
  }
}

run "dedicated3_with_lssd" {
  command = plan

  variables {
    node_type      = "RDB-DEDICATED3-2C-8G"
    volume_size_gb = 10
  }

  expect_failures = [var.volume_type]
}

run "dedicated3_block_volume_below_10_gb" {
  command = plan

  variables {
    node_type      = "RDB-DEDICATED3-2C-8G"
    volume_type    = "sbs_5k"
    volume_size_gb = 9
  }

  expect_failures = [var.volume_size_gb]
}

run "dedicated3_block_volume_10_gb" {
  command = plan

  variables {
    node_type      = "RDB-DEDICATED3-2C-8G"
    volume_type    = "sbs_5k"
    volume_size_gb = 10
  }
}

run "encryption_with_lssd" {
  command = plan

  variables {
    encryption_at_rest = true
  }

  expect_failures = [var.encryption_at_rest]
}

run "frequency_zero" {
  command = plan

  variables {
    backup_schedule_frequency = 0
  }

  expect_failures = [var.backup_schedule_frequency]
}

run "frequency_not_whole" {
  command = plan

  variables {
    backup_schedule_frequency = 1.5
  }

  expect_failures = [var.backup_schedule_frequency]
}

run "frequency_above_a_day" {
  command = plan

  variables {
    backup_schedule_frequency = 25
  }

  expect_failures = [var.backup_schedule_frequency]
}

run "retention_zero" {
  command = plan

  variables {
    backup_schedule_retention = 0
  }

  expect_failures = [var.backup_schedule_retention]
}

run "retention_above_a_year" {
  command = plan

  variables {
    backup_schedule_retention = 366
  }

  expect_failures = [var.backup_schedule_retention]
}

run "frequency_without_backups" {
  command = plan

  variables {
    activate_backups          = false
    backup_schedule_frequency = 12
  }

  expect_failures = [var.backup_schedule_frequency]
}

run "retention_without_backups" {
  command = plan

  variables {
    activate_backups          = false
    backup_schedule_retention = 30
  }

  expect_failures = [var.backup_schedule_retention]
}
