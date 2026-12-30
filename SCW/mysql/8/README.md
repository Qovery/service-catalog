# Scaleway Managed Database MySQL 8

Creates a Scaleway Managed Database for MySQL with a database and admin user. Supports configurable node type, storage, backups, slow query logging, HA cluster mode, and an optional network ACL.

The Scaleway instance name is composed as `{cluster_name}-{instance_name}`.

## Migration from 1.0.x

`1.1.0` drops the standalone `scaleway_rdb_user.this` resource — the admin user is now created via `user_name`/`password` on `scaleway_rdb_instance` (the canonical Scaleway provider pattern). For existing deployments at `1.0.x`, run once before upgrading:

```sh
terraform state rm scaleway_rdb_user.this
```

This removes the resource from state without touching the user in Scaleway; the instance then takes ownership on the next apply.

## Networking

The instance is always attached to the private network of the Qovery cluster, read from the
Kapsule cluster `qovery-<cluster short id>`. Applications in the cluster reach it there. With
`publicly_accessible`, a public endpoint filtered by `acl_allowed_cidr` is added. Public access
needs a narrower CIDR than the `0.0.0.0/0` default, which validation rejects in public mode.

## Upgrading to 1.7.0

Upgrading with the inputs left as they are changes nothing on the instance. 1.7.0 adds the
`RDB-DEDICATED3-*` node types for new databases. Moving an existing database to one of them
hasn't been tested.

## Upgrading to 1.6.0

Upgrading with the new inputs left as they are changes nothing on the instance. A backup
schedule changed in the Scaleway console is kept too.

**Moving from `lssd` to a POP2 node type.** Do it in two deploys:

1. Stay on the current node type and change the volume: set `volume_type` to `sbs_5k` or
   `sbs_15k`, and `volume_size_gb` to at least the database's current volume size (10 or more).
   Scaleway can't shrink a volume. It copies the data to block storage, and a deploy stops after
   one hour:
   - up to about 40 GB, the deploy can do it;
   - above that, migrate the volume in the Scaleway console first, then set `volume_type` and
     `volume_size_gb` to match. Otherwise the deploy shows failed while Scaleway is still
     copying, and you redeploy once the copy is done.
2. Once the volume is on block storage, change `node_type` to the POP2 type.

On block storage, backups are snapshots instead of logical exports, and are billed differently.

**Encryption at rest.** `encryption_at_rest` only acts when the database is created:

- To encrypt an existing database, call the upgrade endpoint of the Scaleway API with
  `enable_encryption`, then set the input to `true`. This is irreversible, takes about 1 hour per
  100 GB, and ends with a few seconds of downtime.
- Setting the input to `true` on a database that isn't encrypted fails the deploy.
- A database encrypted outside Qovery can keep the input at `false`: the blueprint never turns
  encryption off.
- Scaleway manages the keys; you can't bring your own.
- Backups are encrypted on block storage only, so `lssd` is refused.
- Encryption lowers performance by about 15 to 40 %, and HA databases are hit hardest: see
  [Scaleway's benchmark](https://www.scaleway.com/en/docs/managed-databases-for-postgresql-and-mysql/reference-content/encryption-at-rest-performance-benchmark/).
- Once a database is encrypted, rolling back to 1.5.2 fails on every deploy.

**Backup schedule.** The bounds of `backup_schedule_frequency` and `backup_schedule_retention`
follow the choices of the Scaleway console and were not checked against the API. Snapshots
outlive a deleted instance and stay billed until their retention ends.

## Upgrading to 1.5.0

Before 1.5.0, `publicly_accessible = false` did not make the instance private: Scaleway created
a public endpoint anyway, with its default ACL open to `0.0.0.0/0`. Upgrading an existing
instance attaches it to the private network and points `endpoint_ip` / `endpoint_port` at the
private endpoint, but the old public endpoint stays, because the provider never removes it once
the `load_balancer` block is gone. Delete that endpoint in the Scaleway console once the
applications use the private one.

## Variables

### Required

| Name            | Type   | Sensitive | Description                                                                                                              |
| --------------- | ------ | --------- | ------------------------------------------------------------------------------------------------------------------------ |
| `instance_name` | string |           | Instance name suffix. Letters, digits, hyphens, underscores; must start with a letter or digit; max 100 chars.           |
| `db_name`       | string |           | MySQL database name. Letters, digits, underscores only; must start with a letter; max 64 chars. Hyphens are not allowed. |
| `node_type`      | string |          | Scaleway node type (e.g. `DB-DEV-S`, `DB-GP-XS`, `DB-POP2-8C-32G`, `RDB-DEDICATED3-4C-16G`). Default suggestion: `DB-DEV-S`. The `DB-POP2-*` types are sold in `fr-par`, `nl-ams` and `pl-waw`, and need block storage: set `volume_type` to `sbs_5k` or `sbs_15k` and `volume_size_gb` to 10 or more. The `RDB-DEDICATED3-*` types are sold in `fr-par` and `nl-ams`, not in `pl-waw`, and need block storage too (`sbs_5k` or `sbs_15k`) with `volume_size_gb` 10 or more. |
| `volume_size_gb` | number |          | Volume size in GB (min 5, max 10000). Default suggestion: `5`.                     |

### Credentials

Both are optional — omit them and Qovery supplies the values, the way native managed
databases did. In the console, leaving the field blank omits it. Through the API or
Terraform, omit the variable rather than sending an empty string: the platform rejects an
empty variable value.

| Name | Type | Sensitive | Default | Description |
| ---- | ---- | --------- | ------- | ----------- |
| `db_username` | string |  | `qoveryadmin` | Leave empty to use qoveryadmin, the login used by native managed databases. To set your own: letters, digits, underscores; must start with a letter; max 32 chars (MySQL limit). Reserved names not allowed: rdb_admin, mysql. |
| `db_password` | string | yes | _generated_ | Omit and Qovery generates a 32-character password. To set your own: 8–128 chars, must not contain /, @, ", or spaces. |

### Engine & sizing

| Name             | Type   | Default    | Description                                               |
| ---------------- | ------ | ---------- | --------------------------------------------------------- |
| `engine_version` | string | `MySQL-8`  | Engine version.                                           |
| `volume_type`    | string | `lssd` | Volume backend: `lssd` (local SSD), `sbs_5k` or `sbs_15k` (block SSD at 5k or 15k IOPS). `lssd` is only available with the `DB-DEV-*` and `DB-GP-*` node types. |
| `encryption_at_rest` | bool | `false` | Encrypt the database and its backups, with keys managed by Scaleway. Set at creation only, needs block storage (`sbs_5k` or `sbs_15k`), and can't be turned off. An existing database is encrypted through the Scaleway API (see [Upgrading to 1.6.0](#upgrading-to-160)). |
| `is_ha_cluster`  | bool   | `false`    | Enable HA cluster mode (multi-node, automatic failover).  |

### Backups, logging & ACL

| Name                  | Type   | Default     | Description                                                                                    |
| --------------------- | ------ | ----------- | ---------------------------------------------------------------------------------------------- |
| `activate_backups`    | bool   | `true`      | Enable automated backups.                                                                      |
| `backup_schedule_frequency` | number | _unset_ | Hours between two automated backups, a whole number from 1 to 24. Leave empty to keep the current schedule: Terraform sends nothing, and Scaleway sets 24 hours on a new database. Clearing it later keeps the last value. Needs `activate_backups`. |
| `backup_schedule_retention` | number | _unset_ | Days each automated backup is kept, a whole number from 1 to 365. Leave empty to keep the current schedule: Terraform sends nothing, and Scaleway sets 7 days on a new database. Clearing it later keeps the last value. Needs `activate_backups`. |
| `slow_query_log`      | bool   | `true`      | Enable MySQL slow query log via the instance settings.                                         |
| `publicly_accessible` | bool   | `false`     | Open the database to traffic from `acl_allowed_cidr` through a public endpoint. When false, a new database has no public endpoint and is reachable only from the cluster's private network. Turning it off on an existing database keeps its public endpoint: delete it in the Scaleway console (see [Upgrading to 1.5.0](#upgrading-to-150)). |
| `acl_allowed_cidr`    | string | `0.0.0.0/0` | Single CIDR allowed to reach the instance. Only used when `publicly_accessible` is true; must not be 0.0.0.0/0 when public. Use the console for multi-CIDR allowlists. |

## Outputs

| Name            | Sensitive | Description                                                       |
| --------------- | --------- | ----------------------------------------------------------------- |
| `endpoint_ip`   |           | Database endpoint IP: the public endpoint when `publicly_accessible`, else the private network endpoint |
| `endpoint_port` |           | Database endpoint port: the public endpoint when `publicly_accessible`, else the private network endpoint |
| `private_endpoint_ip`   |  | Database IP on the cluster's private network |
| `private_endpoint_port` |  | Database port on the cluster's private network |
| `db_name`       |           | Database name                                                     |
| `db_username`   |           | Database username                                                 |
| `db_password`   | yes       | Database user password (generated when the input was left empty)                        |
| `instance_id`   |           | Scaleway RDB instance ID                                          |
| `certificate`   | yes       | TLS CA certificate served by the database (PEM, verify-full SSL)  |

## Required Scaleway IAM permissions

Scaleway IAM permissions are granted via **permission sets** on a policy attached to the application/user whose API key is used.

Attach a policy with the following permission sets, scoped to the target Project:

| Permission set                  | Why                                                                |
| ------------------------------- | ------------------------------------------------------------------ |
| `RelationalDatabasesFullAccess` | Create / read / update / delete RDB instance, database, user, ACL. |
| `PrivateNetworksFullAccess`     | Attach the instance to the cluster's private network.             |
| `KubernetesReadOnly`            | Read the cluster's private network id.                             |
| `ProjectReadOnly`               | Resolve the project context for the API call.                      |

The minimum scope is the Project where Qovery deploys this blueprint.
