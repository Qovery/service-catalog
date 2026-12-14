# AGENTS.md

Operating rules for agents (and humans) editing this repo. These mirror what CI enforces (`.github/workflows/`) — break them and the PR fails. Read this before touching any blueprint.

## What this repo is

A catalog of **blueprints** — pre-built definitions Qovery uses to provision cloud resources (Terraform/OpenTofu) and Kubernetes services (Helm). Each blueprint is a directory with a `qbm.yml` manifest plus its engine files. A generated `catalog.json` at the root is the machine-readable index the platform consumes.

## Directory layout — NON-NEGOTIABLE

```
{PROVIDER}/{service}/{software-major-version}/
```

- `PROVIDER` — `AWS`, `SCW`, `GCP`, `AZURE`, `HELM` (Helm has no cloud provider), `EXTERNAL` (third-party services not tied to the cluster's cloud provider — Cloudflare, MongoDB Atlas, Kafka SaaS…; the console shows them for every cloud).
- `EXTERNAL` blueprints **must** use `credentials.default: env` and must not list `cluster` in `credentials.allowedValues` — there are no cluster cloud credentials to reuse. CI enforces this.
- `software-major-version` — the **major version of the software being deployed**, NOT the blueprint's semver. Examples: `AWS/postgres/17` (PostgreSQL 17), `HELM/redis/8` (Redis 8), `HELM/rabbitmq/4` (RabbitMQ 4), `AWS/s3/default` (no meaningful version → `default`).
- **A new software major = a new directory.** Bumping Redis 7 → 8 means creating `HELM/redis/8/`, not editing `HELM/redis/7/`. Do not repurpose an existing version dir for a different major.

Files per blueprint:

| File                                                       | Terraform / OpenTofu | Helm                            |
| ---------------------------------------------------------- | -------------------- | ------------------------------- |
| `qbm.yml`                                                  | required             | required                        |
| `main.tf` / `variables.tf` / `outputs.tf` / `providers.tf` | required             | —                               |
| `values.yaml`                                              | —                    | required (Helm values template) |
| `README.md`                                                | required             | required                        |

## `metadata.version` — MUST bump on every change (CI: `check-version-bump`)

- It is an **independent semver for the blueprint**, unrelated to the directory's software-major number. `HELM/rabbitmq/4` can be at `metadata.version: 2.0.0`.
- Any change to a blueprint's files **must** bump `metadata.version` vs `origin/main`, or CI fails.
  - **major** (`x.0.0`) — breaking: chart/provider swap, removed/renamed variable, incompatible default that forces recreation.
  - **minor** (`x.y.0`) — backward-compatible feature: new optional variable, new output.
  - **patch** (`x.y.z`) — fix / docs / non-behavioral.
- A brand-new blueprint directory starts at `1.0.0`.
- On merge to `main`, CI (`auto-tag`) creates a tag/release `{PROVIDER}/{service}/{major}/{metadata.version}` (e.g. `HELM/redis/8/1.0.0`).

### Testing a blueprint change before merge (CI: `pr-prerelease`)

Every PR whose branch lives on this repo gets prerelease tags for the blueprints it changed.
Pushing a branch here needs write access, which only Qovery org teams grant, so in practice that
means org members. Fork PRs are excluded — and GitHub makes their `GITHUB_TOKEN` read-only, so
they could not push a tag anyway:
`{PROVIDER}/{service}/{major}/{metadata.version}-pr{PR}.{short_sha}-rc` (e.g.
`AWS/postgres/17/3.1.0-pr45.a1b2c3d-rc`). CI comments them on the PR once validation passes, with
a ready-to-run command per blueprint.

A PR holds **one generation at a time**: each push tags its own head, then deletes the previous
push's tags and replaces the comment, so the only rc tags that exist are the ones the current
comment names. Anything pinned to an older tag stops being deployable at that point.

Two properties of that name matter:

- **The SHA** makes a tag identify its content — unique per commit, idempotent across workflow
  re-runs, never force-updated (which the tag ruleset forbids).
- **The `-rc` ending** is what makes cleanup possible. The ruleset excludes `refs/tags/**/*-rc`
  from its deletion rule, and fnmatch `*` does not cross `/`, so only a tag whose last segment
  ends in `-rc` can be deleted. `catalog-gen prerelease` rejects a suffix that does not.

To test one, run it against a **test organization** (needs `QOVERY_API_TOKEN`, `mise`, `jq`):

```sh
mise run deploy-service-rc $ENVIRONMENT_ID AWS/postgres/17/3.1.0-pr45.a1b2c3d-rc '<json>'
mise run update-service-rc $BLUEPRINT_ID   AWS/postgres/17/3.1.0-pr45.a1b2c3d-rc '<json>'
```

The tag is a separate argument and gets injected into the payload, so the JSON stays about the
service config and cannot drift from the tag under test. `deploy-service-rc` creates and deploys a
new service; `update-service-rc` repoints an existing one and redeploys it. The PR comment
pre-fills each payload with the blueprint's icon and every variable **this branch's** `qbm.yml`
gives a `default:`. A variable with no default is left out of the payload rather than sent empty —
an empty value is the one shape that fails silently (see the `default: ""` rule below) — so the
required ones are listed above each command for the tester to add.

This works because `tag` is a per-request field and q-core validates only its shape (4 segments,
`^[A-Za-z0-9_.-]+$`) before reading `qbm.yml` at that git ref — `catalog.json` is never consulted.

Two limits worth knowing:

- **This is API-only.** The Console's blueprint picker lists `catalog.json` from `main`, which has
  no rc tags, so the blueprint will not show up there. There is no `qovery` CLI path either — the
  CLI's `blueprint` commands are RDE-portal, a different feature.
- **`update-service-rc` is for throwaway services only.** It pins the service to an rc tag that is
  deleted by the next push to the PR (and on close), and a service on a deleted tag cannot be
  deployed — so re-run it with the tag from the refreshed PR comment after each push. Every push
  re-tags while the blueprint still differs from `main`, so a docs-only push still produces a new
  tag; only reverting the blueprint back to `main` leaves no rc tag at all. To test the update path
  without risking
  anything, create a throwaway on the currently published tag first, then upgrade that — the PR
  comment renders both steps.
- **Pass variables from this branch's `qbm.yml`**, not main's. The Console's variable form is built
  from the catalog on `main` and will be wrong if the PR changed variables.

The tags are never released (`auto-tag` only releases tags pointing at `main`'s HEAD). Deletion
happens twice: `pr-prerelease` sweeps the superseded generations on every push, and
`pr-prerelease-cleanup` sweeps the rest when the PR closes. Both call
`.github/scripts/delete-pr-rc-tags.sh` — the only difference is that the per-push call passes the
current generation as a keep-suffix. If the ruleset ever stops excluding `refs/tags/**/*-rc`,
either sweep fails loudly rather than leaving tags behind silently.

Two runs of `pr-prerelease` can overlap when pushes land in quick succession, so the job first
re-reads the PR head and does nothing at all if it has moved on — otherwise the older run would
delete the newer run's tags and comment.

To inspect locally without touching the repo:

```sh
catalog-gen prerelease --base-ref origin/main --suffix pr0.local-rc --dry-run
```

`--dry-run` writes no refs. `--no-push` is different: it **does** create the tags locally and only
skips the push, so the refs stay behind and a later run on the same commit reports
`already exists, skipping`. It prints the `git tag -d` lines to undo itself. On macOS, git's loose
refs are case-insensitive, so a local run can also collide with this repo's legacy lowercase tags
(`aws/...`); CI on Linux is unaffected.

### Retiring a blueprint major

`auto-tag` only ever _creates_ tags. To fully retire a major (e.g. Redis 7 → 8), use `mise run retire-blueprint <path>` (e.g. `HELM/redis/7`) — it removes the directory, regenerates `catalog.json` (staged for a PR), and deletes the tags + GitHub releases (applied immediately). It is DESTRUCTIVE and dry-run unless `CONFIRM=yes`. **Deleting a tag makes any service still pinned to it undeployable** (services reference the blueprint by immutable git tag and the engine re-fetches it on every deploy) — first check dependents (`SELECT * FROM blueprint WHERE tag LIKE '<path>/%'` in q-core) and migrate them.

## `catalog.json` — MUST be regenerated and committed (CI: `check-catalog`)

After any blueprint add/edit/remove:

```sh
mise run generate-catalog   # -> writes catalog.json
git add catalog.json
```

CI regenerates it and diffs (ignoring `generatedAt`); a stale `catalog.json` fails the build. Never hand-edit `catalog.json`.

## Manifest validation (CI: `validate-qbm`)

`catalog-gen validate` checks every `qbm.yml` against the schema and (for Terraform) that `qbm.yml` variables align with `variables.tf`. Key rules:

- **Sensitive variables:** any variable whose name matches `password|secret|token|api_key|access_key|private_key|credential` **must** be `sensitive: true` (or rename it). For Terraform blueprints, `qbm.yml` `sensitive` must equal `variables.tf` `sensitive = true`.
- Each Terraform `qbm.yml` variable must exist in `variables.tf`.
- **Context variables:** every `contextVariables` entry must carry a `source` q-core knows (checked for every engine type), and for Terraform the variables that source fills must exist in `variables.tf` **without a `default`**. Missing any of these fails the build — see [Context variables](#context-variables--declare-what-you-consume-ci-validate-qbm).
- `spec.engine.type` ∈ `terraform | opentofu | helm`; `terraform`/`opentofu` require a `version`; `helm` requires a `chart` `{repository, name, version}`.
- **StackBlueprint:** `spec.credentials: cluster`, no `spec.engine` or `contextVariables`, and 1 to 10 `spec.stages`. A `Blueprint` stage pins an exact release tag (`X.Y.Z`, no `-rc`) of a ServiceBlueprint of the same provider that allows `cluster`. Each wire names a real member variable, a stack variable of the same type and sensitivity, an earlier stage's declared output, or a constant the member's rules accept. A `Build` stage only publishes, to a bucket and region wired from earlier stages. The check reads each member's `qbm.yml` at its tag, so run `git fetch --tags` before validating locally (CI's checkout fetches them). See the `qbm-authoring` skill.

Terraform blueprints are additionally `terraform init -backend=false && terraform validate`d (CI: `validate-terraform`).

## `qbm.yml` variable defaults — never `default: ""` (terraform/opentofu)

**The Qovery terraform provider rejects an empty variable value.** `Variable.Validate()` returns
`variable value is required` for `Value == ""`, before any API call. q-core materialises a
manifest default into a real variable, so a `qbm.yml` variable defaulting to `""` sends an
empty-valued one, the provider refuses it while the engine applies the meta-module, and no
Terraform service is ever created.

This applies to `terraform` and `opentofu` blueprints, on **every** provider — `AWS`, `GCP`, `SCW`
and `EXTERNAL` alike. It is not about `credentials.default: env`; the rejection is on the variable,
with no branch on provider or credentials mode. Helm blueprints interpolate `values.yaml` instead
and never reach that check.

Two questions, in order:

1. **Must the caller always supply a value?** → `required: true`, no `default`. If a value has to be
   passed, the variable is not optional — say so rather than faking it with an empty default.
2. **Otherwise it is optional and has a default.** Declare it (`default: "startup-2"`) — *unless
   that default is the empty string*, in which case omit the `default:` line entirely. Say what
   unset means in the description — see [Variable descriptions](#variable-descriptions--lead-with-what-unset-does).

**This is a `qbm.yml` rule only. Leave `variables.tf` alone.** `default = ""` there is correct and
must stay: the provider never reads that file — it is consulted by the deployed terraform job, a
different execution from the one that rejects. Omitting the variable then falls back to that
default, and the usual `count = var.record_name != "" ? 1 : 0` guard does the right thing. Deleting
it would make the variable required, and `default = null` with `!= null` is no better — `!= ""`
also covers a value explicitly set to empty, where `!= null` would fall through.

## Variable descriptions — lead with what unset does

An optional variable's description is read in a form field, where the reader is deciding whether
they have to fill it in. Put that answer first.

**When Qovery derives the value, open with "Leave empty".** The field is an escape hatch, not an
input:

```yaml
description: "Leave empty — derived from the cluster's workers security group. Set it (comma-separated ids) only on a user-provided VPC."
```

Not `"Optional comma-separated security group ids override. Empty = the Qovery cluster workers
security group."` — same facts, but it opens by implying the value is wanted and buries the default
at the end, so the field reads as required. That wording had people supplying security group ids by
hand on clusters where the lookup already worked.

**When the *provider* picks the default, keep the plain form** — `"… Empty = AWS default."`,
`"Unset = create no record"`. "Leave empty" would overclaim: nothing on the Qovery side is deriving
anything, and empty may not be the right choice for that blueprint.

The distinction is who fills the gap, not whether the variable is optional. Both kinds are optional.

**Two sentences, 160 characters, no line breaks.** The Console labels the field with the variable
name, so do not restate it — start with what unset does or what makes a value valid. A `\n` renders
as a space in the Console hint and breaks the release-notes table. Whatever does not fit goes in the
`README.md` row, which carries the full detail; `qbm.yml` and `variables.tf` state the same facts
within the same limit. See the `qbm-authoring` skill for the full rules.

## Keep `README.md` in sync with `qbm.yml`

Not CI-enforced, but expected on every PR: if a variable's `required` flag, default, type, or description changes in `qbm.yml`, update the matching row in `README.md`'s `## Variables` tables — including moving the row between the `### Required` table and its sizing/optional table when `required` flips. The `### Required` tables have no `Default` column; when a variable that still ships a `default:` in `qbm.yml` becomes required, fold that default into the description as "Default suggestion: `<value>`" rather than dropping it.

## PR title (CI: `pr-title`)

Must match: `feat|fix|patch|chore(<scope>): <message>` — e.g. `fix(redis): move off Bitnami chart`.

## Terraform blueprint conventions

### Context variables — declare what you consume (CI: `validate-qbm`)

`spec.contextVariables` decides which cluster context q-core resolves and sends. A blueprint receives
exactly the sources it declares — nothing more:

```yaml
  contextVariables:
    - name: "region"
      source: "cluster.region"
      overridable: true
    - name: "qovery_cluster_name"
      source: "cluster.name"
    - name: "qovery_cluster_id"
      source: "cluster.id"
```

| `source` | fills |
|---|---|
| `cluster.region` | the declared name, with the cluster's region (Scaleway zones are reduced to a region) |
| `cluster.name` | the declared name, with the cluster's name verbatim |
| `cluster.id` | the declared name with the cluster **short id** (`z` + first 8 of the uuid), **and** `qovery_cluster_long_id` with the uuid |

One entry per context input, not one per terraform variable: `cluster.id` covers both id forms,
because a module needing the cluster identity needs both.

Everything a source fills MUST also be declared in `variables.tf`, and **without a `default`**:

```hcl
variable "qovery_cluster_id" {
  type        = string
  description = "Qovery cluster short id (engine kubernetes_cluster_id)"
}

variable "qovery_cluster_long_id" {
  type        = string
  description = "Qovery cluster long id."
}
```

No default is the point. `qovery_cluster_id` shipped with `default = ""`, and when nothing injected
it the empty string flowed into the cluster VPC and security-group lookups, which failed with
`no matching EC2 VPC found` — three repos from the cause, a whole minor release after the module
started depending on it. With no default, a missing injection fails at variable resolution and names
the variable.

An unknown `source` is a build error, not a silently unset variable. Adding a source means adding it
in three places: q-core's `BlueprintContextResolver`, `source_targets` in `tools/catalog-gen`,
and the table above.

Resources do not have to reference a declared context variable; declaring it is what satisfies the
contract, and leaving it unused is fine.

**A user-facing `region` is allowed only if the blueprint does not declare `cluster.region`.**
`EXTERNAL/confluent-kafka` and `EXTERNAL/planetscale` do exactly that: their `region` is a provider
slug of their own (`us-east` for PlanetScale is not an AWS region), so they omit `cluster.region` and
keep full control of the value. Declaring both puts two writers on one variable and the blueprint
does not control which wins. If a blueprint needs both, give the user-facing one a
provider-specific name — `confluent_region`, `planetscale_region` — or mark the context entry
`overridable: true`.

**Keep the network override variables.** `db_subnet_group_name`, `security_group_ids` and
`subnet_ids` look like ids a blueprint could derive, and the tag lookups do derive them on a
Qovery-managed network. They are the only escape hatch on a **user-provided** network: the engine
creates no worker security group there and tags no VPC with `ClusterId`, so both lookups resolve to
nothing. The native managed-database path covers that case with explicit subnet ids from cluster
config (`rds-user-network.j2.tf`), which a blueprint cannot reach. Removing them makes those
clusters undeployable with no remedy.

## Helm blueprint conventions

- **Do NOT use Bitnami charts** (`charts.bitnami.com/bitnami`). Bitnami moved its free Docker Hub images to `bitnamilegacy/` and deletes pinned tags → image pull fails → pods stick at "StatefulSet is not ready". Prefer a community chart that wraps the **official upstream image** (e.g. `groundhog2k/*`).
- Pin `chart.version` to the **latest published** chart version (check the repo's `index.yaml`). Note the chart's `appVersion` — it sets the software major and therefore the directory.
- Always set resource **requests and limits**; don't rely on chart defaults (they are often too low → OOM before readiness).
- Keep the `qbm.yml` variable contract stable across a software major when possible (rename = major bump).
- `values.yaml` is a template — user inputs are interpolated as `{{ variable_name }}`.

### `values.yaml` templating — what the engine actually does

Rendered with **Tera** (`tera::Tera::default()`), so filters and control flow are available:
`{{ var | slugify }}`, `{% if var %}…{% else %}…{% endif %}`. Three things are not obvious:

- **Cluster context must be declared, exactly like a Terraform blueprint.** A `{{ qovery_cluster_name }}`
  in `values.yaml` resolves only if `qbm.yml` declares `contextVariables: [{name: qovery_cluster_name,
  source: cluster.name}]` — see [Context variables](#context-variables--declare-what-you-consume-ci-validate-qbm).
  Tera aborts the render on the first unresolved placeholder, so an undeclared one breaks the deploy
  rather than rendering empty. Injection used to be unconditional and keyed on the variable name, so
  older charts relied on it arriving without being asked; that is no longer true.
- **Cluster names are unconstrained** — q-core accepts any string, so `qovery_cluster_name` can
  carry uppercase, underscores or spaces and may not satisfy the chart's expectations. Pipe it
  through `slugify` when the chart needs RFC1123, and quote the result: a name that slugifies to
  `true` or `123` is otherwise parsed as a YAML bool or number.
- **An omitted optional variable is NOT filled in from `default:`.** The platform sends only the
  variables the client supplied, so `{{ var }}` for an omitted optional is *undefined* and the whole
  deployment fails while generating terraform files, before Helm runs. The error is
  `Failed to render 'values.yaml'` with no indication of which variable. Guard anything optional with
  `{% if var %}` or `| default(value=…)`. Note `default` covers undefined only — a client sending an
  empty string still yields an empty value, which is why `{% if %}` is the safer form. Tracked as
  QOV-2196.

## Commit / PR messages

Keep them synthetic, for developers and SRE readers with no business context. Explain the _why_, not just the _what_.

The PR title is CI-enforced and accepts **only** `feat`, `fix`, `patch`, `chore` (see [PR title](#pr-title-ci-pr-title)). The conventional-commit types you may reach for out of habit — `docs`, `refactor`, `test`, `ci`, `build`, `perf` — are all rejected. A docs-only or tooling-only change lands as `chore`.
