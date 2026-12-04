# Implementation notes

What broke while building ShopEase, and what the fix was. ShopEase is a
case-study scenario with a simulated e-commerce workload, so nothing here
affected real users — but every problem below is one that would have, had
the workload been real.

These are kept because the fixes are not obvious from reading the final
code. Several of them look like arbitrary choices until you know what
happens without them.

---

## Contents

- [Errors that stopped `terraform apply`](#errors-that-stopped-terraform-apply)
- [Errors that would have appeared only at runtime](#errors-that-would-have-appeared-only-at-runtime)
- [Design problems found by trying to deploy](#design-problems-found-by-trying-to-deploy)
- [Application fixes](#application-fixes)
- [What was missing and had to be written](#what-was-missing-and-had-to-be-written)
- [How this was verified](#how-this-was-verified)
- [Things still worth knowing](#things-still-worth-knowing)

---

## Errors that stopped `terraform apply`

### Missing provider alias

```
Error: missing provider provider["registry.terraform.io/hashicorp/aws"].dr
```

`main.tf` passed `aws.dr` to the `kms`, `s3` and `backup` modules, but
`providers.tf` declared only the default provider. Nothing in the file
suggested a second one was expected.

Three providers are now declared: the default for Mumbai, `dr` for
Hyderabad, and `us_east_1` for the two Route 53 alarms that can only
live there.

**Why it was missed:** a module's `configuration_aliases` names the
alias the module uses *internally*. The root still has to supply a real
provider for it, and the error names the provider rather than the module
block that needed it.

### `coalesce()` cannot produce an empty string

```
Error: Call to function "coalesce" failed: no non-null, non-empty-string
arguments
```

The code read:

```hcl
dr_alb_dns_name = coalesce(var.dr_alb_dns_name, "")
```

`coalesce` skips empty strings as well as nulls, so with
`dr_alb_dns_name = null` every argument was skipped and the call failed.
This would have hit the **first** apply, before the DR stack existed —
which is exactly the state the design starts in.

```hcl
dr_alb_dns_name = var.dr_alb_dns_name == null ? "" : var.dr_alb_dns_name
```

**How it was found:** running `terraform plan` with placeholder
credentials. `terraform validate` passes this, because the failure is in
evaluating a value rather than in the syntax.

### `local.az_names` was never declared

`modules/networking/outputs.tf` referenced `local.az_names`. The local
was called `availability_zones`.

### Splat expressions do not work on `for_each` resources

```hcl
value = aws_subnet.public[*].id    # invalid: this is a map, not a list
```

A resource created with `for_each` is a map, and `[*]` is for lists.
Worse, iterating a map gives no ordering guarantee, and subnet order
matters: the DB subnet group and the load balancer both need subnets in a
predictable AZ order.

```hcl
app_subnet_ids_ordered = [
  for key in sort(keys(aws_subnet.app)) : aws_subnet.app[key].id
]
```

`sort(keys(...))` fixes both problems at once.

### `for_each` over values that do not exist at plan time

```hcl
resource "aws_efs_mount_target" "primary" {
  for_each = toset(var.app_subnet_ids)   # unknown until apply
```

`for_each` keys must be known at plan time. Subnet IDs are not — they
are created in the same apply.

```hcl
resource "aws_efs_mount_target" "primary" {
  count = length(var.app_subnet_ids)
```

`count` only needs the *length*, which is known. This is the one case
where `count` is right and `for_each` is wrong.

### Duplicate `tag_specifications` in the launch template

Two blocks with `resource_type = "volume"`. EC2 rejects the launch
template outright, and the error does not say which block is the
duplicate.

One block now, keeping `Backup = "Daily"` on the survivor so the Data
Lifecycle Manager policy still targets the root volumes.

### `aws_region` declared twice in `terraform.tfvars.example`

Harmless as an example file, a hard error the moment it is copied to
`terraform.tfvars`. `tests/terraform/validation.sh` now checks the
example tfvars for duplicate assignments.

### An unescaped shell variable in a Terraform template

```bash
: "${SHOPEASE_DB_SECRET:?secret name not set}"
```

Terraform interpolates `${...}` in a `.tftpl` even inside a quoted
heredoc, so it tried to resolve `SHOPEASE_DB_SECRET` as a template
variable and failed.

```bash
: "$${SHOPEASE_DB_SECRET:?secret name not set}"
```

Every template was then scanned to confirm only intended Terraform
variables remained. `tests/terraform/validation.sh` now does that check
automatically, comparing each template's interpolations against what the
module actually passes.

---

## Errors that would have appeared only at runtime

These passed `terraform validate` and `terraform plan`. They would have
failed during the apply, or worse, after it.

### The golden AMI race

`aws_ami_from_instance` waits for the instance to be *running*, not for
`user_data` to finish. Capturing too early produces an AMI of a
half-built machine, and the symptom appears much later: instances that
launch, never pass a health check, and get replaced in a loop while
`terraform apply` waits for capacity that will never arrive.

Two defences, because the first one is a guess:

1. A `time_sleep` resource gates the capture, 8 minutes by default.
2. The build script writes a `.build-complete` marker. The launch
   template's boot script checks for it and installs anything missing.

An under-baked AMI now degrades into a slower first boot rather than a
failed deployment.

### nginx shipped its own `default_server`

Amazon Linux's packaged `nginx.conf` already contains
`listen 80 default_server`. Adding another in a drop-in file gives:

```
nginx: [emerg] a duplicate default server for 0.0.0.0:80
```

The first attempt patched the stock config with `sed`, which is fragile
against any package update. The boot script now writes a **complete**
`nginx.conf`, so the result does not depend on what the package shipped.

### A health check that would have terminated the whole fleet

The original `/health` returned 503 until the database connected.

Follow that through: a brief database problem makes every instance fail
its health check simultaneously. The load balancer drops them all, the
Auto Scaling group starts replacing a fleet that is working fine, and the
replacements fail the same check. Meanwhile `terraform apply` is waiting
for healthy capacity and eventually times out — so the first apply fails
for a reason that has nothing to do with Terraform.

Split in two:

| Endpoint | Returns | Meaning |
| --- | --- | --- |
| `/health` | Always 200 while the process runs | Is this process alive? |
| `/health/ready` | 503 when the database is unreachable | Should this instance receive traffic? |

The load balancer uses liveness. Readiness removes an instance from
service without condemning it. `controllers/healthController.js` carries
this reasoning as a comment, because the obvious-looking change is to
"fix" liveness to check the database.

### RDS cannot replicate cross-region from the default key

The database had no `kms_key_id`, so it would have used `aws/rds`.
**RDS refuses to create a cross-region read replica from a database
encrypted with the default key.** The entire DR design would have been
impossible, and the error arrives when the replica is created — long
after the decision that caused it.

A `kms` module was written: `aws_kms_key` with `multi_region = true`,
plus `aws_kms_replica_key` in Hyderabad, with a key policy that grants
the service principals (`rds`, `elasticfilesystem`, `s3`,
`secretsmanager`, `backup`, `dlm`, `logs`) what each needs.

`tests/terraform/validation.sh` asserts the key is multi-region, because
nothing else in the code says out loud that it has to be.

### `manage_master_user_password` and read replicas

The database originally used RDS-managed master credentials. That
conflicts with a cross-region replica, which needs the credentials to
resolve in both regions under a name the application can look up.

Replaced with `random_password` plus an explicit
`aws_secretsmanager_secret` carrying a `replica {}` block, so the same
secret *name* exists in Hyderabad.

### A deliberate exception on root volume encryption

The Auto Scaling group's root volumes stay on the AWS-managed EBS key.
A customer-managed key there needs a grant for the Auto Scaling
service-linked role, and a missing grant appears as an instance launch
failure with no useful message.

The root volumes hold nothing that is not also in the AMI, so the
exception costs nothing and removes a sharp edge. Noting it here so it
reads as a decision rather than an oversight.

---

## Design problems found by trying to deploy

### Two modules that needed each other's outputs

DR monitoring needed the DR Auto Scaling group name; the DR Auto Scaling
group's alarms needed the monitoring module's SNS topic. The first
attempt hardcoded the group name to break the loop, which is the kind of
fix that breaks silently when something is renamed.

Rather than guess, this was tested in isolation: a scratch configuration
with two modules referencing each other's outputs, with and without
`count`. Terraform permits it — module blocks are not single graph nodes,
so mutual references between *different* resources inside them are fine.
Only a genuine resource-level cycle is an error.

The hardcoded name was removed.

### Prefix-scoped ARNs in IAM, and why

The EC2 instance role needs permissions on the secret, the buckets and
the file system. Referencing those resources directly from the IAM module
creates a dependency cycle: the resources need the instance profile, and
the policy needs the resources.

The ARNs are scoped by **name prefix** instead. Slightly broader than an
exact ARN, and it avoids restructuring the module graph to express
something no tighter in practice. The alternative — a second apply pass
to attach policies — is worse.

### Route 53 health checks are the answer to "no domain"

The requirement is no registered domain. The first reading of that is
"so Route 53 does nothing", which would leave the design with no external
detection at all.

But health checks need no domain: they probe a load balancer hostname
from multiple AWS locations outside the region. That is precisely the
signal DR needs — an outside-in view that does not rely on the failing
region reporting its own failure.

So health checks are created unconditionally, and the hosted zone and
failover records sit behind `count` on `domain_name`. The drill still has
a real detection signal. `tests/terraform/validation.sh` asserts that
every zone and record is conditional, so a domain cannot become a hidden
requirement later.

### Remote state without a DynamoDB lock table

Terraform 1.10 added `use_lockfile`, which puts the lock in S3 beside the
state. The DynamoDB table is no longer needed.

Both backends are written but **commented out**, with local state as the
default. A new user can apply without creating a bucket first, which
matters given the requirement that apply works with no manual steps.
`scripts/setup/terraform-init.sh --remote` enables and migrates it.

---

## Application fixes

### `LIMIT ?` is not portable in mysql2

```js
query('SELECT ... LIMIT ?', [limit])
// Error: Incorrect arguments to mysqld_stmt_execute
```

mysql2 sends prepared-statement parameters in a form MySQL rejects for
`LIMIT` on some versions. The value is interpolated instead:

```js
`SELECT ${ORDER_COLUMNS} FROM orders ORDER BY id DESC LIMIT ${limit}`
```

This is safe **only** because `limit` has already been through
`parseInt` and clamped to 1..200. The code says so at the call site,
because an interpolated value in SQL otherwise reads as a bug.

### The self-importing syntax checker

`scripts/syntax-check.mjs` enumerated every `.js` file and imported it to
check it parsed — including itself, which hung with:

```
Detected unsettled top-level await
```

Added to its own `importSkip` list.

### `DB_HOST` as the failover mechanism

`config/database.js` resolves credentials from Secrets Manager but lets
an environment variable override the host:

```js
const hostOverride = (process.env.DB_HOST || '').trim();
const host = hostOverride || secret.host;
```

Those three lines are what failover uses. After promoting the replica,
the fleet is pointed at the new endpoint by setting `DB_HOST` and
refreshing the instances, with no change to the secret and nothing to
undo later.

### `highestOrderId`, added for measurement

`/api/orders/stats` exposes the highest order ID. The failover script
reads it from both regions before promoting, and the difference is the
measured RPO in rows rather than in seconds.

It exists for the drill, not for the application. Replica lag in seconds
is the right metric for an alarm; "we lost 4 orders" is the right one for
a report.

### Route order: `/stats` before `/:id`

```js
router.get('/stats', getOrderStats);   // must come first
router.get('/:id', getOrderById);
```

Declared the other way round, Express matches `/stats` against `/:id`,
parses `"stats"` as an order id and returns 400. `tests/application/orders-test.sh`
asserts this, because the bug reappears whenever routes are reordered.

---

## What was missing and had to be written

Empty files, and what went into them:

| File | Was | Now |
| --- | --- | --- |
| `terraform/modules/kms/*` | Did not exist | The multi-region key the whole DR design needs |
| `terraform/modules/backup/*` | Empty | AWS Backup plan, vaults, cross-region copy |
| `terraform/modules/dns/*` | Empty | Health checks, region alarms, optional failover records |
| `terraform/modules/disaster-recovery/*` | Empty | Parameter Store topology and the stored runbook |
| `terraform/environments/*/backend.tf` | Empty | Documented, commented-out S3 backend with `use_lockfile` |
| `scripts/setup/*` | Empty | Preflight checks and init |
| `scripts/deployment/*` | Empty | Two-pass deployment, timed |
| `scripts/cleanup/cleanup.sh` | Empty | Ordered teardown and orphan sweep |
| `tests/terraform/validation.sh` | Empty | 41 checks, no credentials needed |
| `monitoring/*.json` | Empty | Every alarm and the dashboard, in CLI-ready shape |
| `README.md` | Empty | — |
| `docs/architecture/architecture.md` | Empty | — |

Application files written: `lib/logger.js`, `lib/instance.js`,
`lib/sessions.js`, `controllers/healthController.js`,
`controllers/infoController.js`, `controllers/uploadsController.js`,
`routes/health.js`, `routes/info.js`, `routes/uploads.js`,
`public/index.html`, and `application/compose.yaml`.

---

## How this was verified

What could be checked without an AWS account, and what could not.

**Checked, and passing:**

- `terraform validate` on all three roots: `primary`, `dr`, `bootstrap`
- `terraform plan` on `primary` with placeholder credentials — zero
  errors other than the expected authentication failure. This is the
  check that caught the `coalesce` bug.
- `terraform fmt -check -recursive` clean
- `tests/terraform/validation.sh`: 41 checks, 0 failures
- `bash -n` on every shell script
- The application started and served `/health`, `/api/info`, `/`, the
  404 handler and the full uploads lifecycle including four path
  traversal attempts
- `tests/application/orders-test.sh` against that instance: 18 passed,
  0 failed, 4 skipped for want of a database
- Both monitoring JSON files parse, and the dashboard layout fits 24
  columns with no overlapping widgets
- The Run Command CPU burner was run locally to confirm it
  self-terminates on its deadline, so an interrupted load test cannot
  leave the fleet pinned at maximum capacity

**Not checked, and why:**

- A real `terraform apply`. No AWS credentials in this environment.
- A real MySQL round trip. No database available, so the SQL paths rest
  on review rather than execution.
- The measured RTO, RPO and scaling numbers. Those require a real drill,
  which is the point of the scripts that produce them.

Correctness in those three areas rests on validate, plan and review
rather than on execution. Worth knowing before trusting the numbers.

---

## Things still worth knowing

**The first apply takes 25 to 40 minutes.** Most of it is RDS creation
and the AMI bake. It is not stuck.

**The DR deployment applies the primary stack twice.** DR needs values
from primary; primary needs the DR load balancer back for the dashboard
and the optional failover record. That cycle crosses two state files, so
`deploy-dr.sh` applies DR, feeds the outputs back, and applies primary
again. The second pass changes almost nothing, which is the point.

**`enable_aws_backup` creates resources that bill immediately** but
produce nothing until the first scheduled window. An empty vault right
after apply is expected; the test scripts report it as a warning rather
than a failure.

**DLM snapshots have the same shape.** A stack applied in the last day
has no snapshots yet.

**Confirm the SNS subscription.** Until someone clicks the link in the
email, `aws sns list-subscriptions-by-topic` shows
`PendingConfirmation` and no alert is ever delivered. This is the most
common reason monitoring appears to be silently broken.

**Replica promotion is irreversible.** Run `failover.sh` against a stack
you are willing to rebuild. Failback works, but it needs a snapshot
restore and a maintenance window; it is not an undo.

**`application/app/node_modules` is gitignored** but will exist locally
after any `npm install`. It is not needed to deploy: the S3 module
uploads an explicit file list that excludes it, and instances run
`npm ci --omit=dev` at boot.
