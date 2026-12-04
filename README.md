# ShopEase: a multi-region disaster recovery build on AWS

ShopEase is a **case-study scenario**, not a live business. The workload
is a simulated e-commerce application, built to give a disaster recovery
design something real to fail over. There are no real customers and no
real traffic; every number in this repository comes from a drill run
against infrastructure built by this code.

The question the project answers is narrow and practical:

> If the AWS region hosting an e-commerce site becomes unavailable, how
> long does it take to be serving again, and how much data is lost?

Everything here exists to make those two numbers measurable rather than
asserted.

- **Primary region:** `ap-south-1` (Mumbai)
- **DR region:** `ap-south-2` (Hyderabad), running as a pilot light
- **Built with:** Terraform for the infrastructure, the AWS CLI for the
  operational procedures
- **No domain required.** See [Why there is no domain](#why-there-is-no-domain).

---

## Contents

- [Results from the drill](#results-from-the-drill)
- [What this builds](#what-this-builds)
- [Architecture](#architecture)
- [Before you start](#before-you-start)
- [Cost](#cost)
- [Deploying](#deploying)
- [Running the failover drill](#running-the-failover-drill)
- [Why there is no domain](#why-there-is-no-domain)
- [Testing](#testing)
- [Repository layout](#repository-layout)
- [Design decisions worth knowing about](#design-decisions-worth-knowing-about)
- [Troubleshooting](#troubleshooting)
- [Tearing it down](#tearing-it-down)

---

## Results from the drill

Fill these in from your own run. The scripts measure each one and write
a report, so none of them has to be estimated.

| Measure | Target | Measured | Where the number comes from |
| --- | --- | --- | --- |
| **Failover time (RTO)** | 30 minutes | `___` | `scripts/disaster-recovery/failover.sh` times the whole sequence and prints `RTO_SECONDS` |
| **Data loss window (RPO)** | 300 seconds | `___` | Replica lag at the moment of promotion, captured by the same script |
| **Rebuild from code** | — | `___` | `scripts/deployment/deploy-primary.sh` times the apply |
| **Auto Scaling under load** | 2 → up to 4 | `2 → ___` | `scripts/testing/load-test.sh` writes a timeline and a peak |

Each script writes a dated markdown report:

```
docs/disaster-recovery/failover-run-<timestamp>.md
docs/implementation/load-test-<timestamp>.md
```

Copy the measured numbers into the table above and into
[`docs/disaster-recovery/rto-rpo-results.md`](docs/disaster-recovery/rto-rpo-results.md).

**On the RTO target.** Thirty minutes is deliberately unambitious for a
pilot light. Promoting a read replica is the slow step and it is not
something a script can speed up: RDS takes several minutes regardless.
A design that promised five minutes would need a warm standby with a
writable database already running, which costs roughly the same as a
second production region.

---

## What this builds

Sixteen AWS services: the fifteen the brief asks for, plus Systems
Manager, which turned out to be the one that makes the DR procedures
workable rather than theoretical.

| Service | What it does here | Where |
| --- | --- | --- |
| **VPC** | Three subnet tiers across two AZs: public, private app, private DB. Route tables, NACLs, internet gateway, NAT gateways, flow logs. | `terraform/modules/networking` |
| **EC2** | A bastion, a golden AMI baked from a first-boot script, and a launch template the fleet is built from. | `terraform/modules/compute` |
| **Auto Scaling** | 1 to 4 instances. Out above 60% average CPU, in below 30%. | `terraform/modules/autoscaling` |
| **ELB (ALB)** | Public entry point. Liveness-based health checks on port 80. | `terraform/modules/load-balancer` |
| **RDS MySQL** | Multi-AZ in Mumbai, automated backups, and a cross-region read replica in Hyderabad that failover promotes. | `terraform/modules/database` |
| **EFS** | Shared uploads directory mounted by every instance, replicated to Hyderabad. | `terraform/modules/efs` |
| **EBS** | A separate data volume plus a daily snapshot lifecycle policy with cross-region copy. | `terraform/modules/ebs` |
| **S3** | Static assets, access logs with a 30-day move to Standard-IA and deletion at 90 days, and database backups. All three replicate cross-region. | `terraform/modules/s3` |
| **IAM** | Groups, users, an EC2 instance role, an MFA requirement, and an explicit Deny that stops developers deleting production databases. | `terraform/modules/iam` |
| **KMS** | A multi-region customer-managed key with a replica in Hyderabad. Not optional: see [the KMS note](#the-multi-region-key-is-load-bearing). | `terraform/modules/kms` |
| **Secrets Manager** | Database credentials, replicated to Hyderabad **by name** so one AMI works in either region. | `terraform/modules/database` |
| **CloudWatch** | Alarms, a dashboard, log groups, the CloudWatch agent for disk and memory, and custom business metrics derived from the application log. | `terraform/modules/monitoring` |
| **SNS** | Email alerts. Confirm the subscription or nothing arrives. | `terraform/modules/monitoring` |
| **AWS Backup** | Scheduled and on-demand EFS backups with cross-region copy. The one thing RDS backups and EBS snapshots do not cover. | `terraform/modules/backup` |
| **Route 53** | Health checks that probe both regions from outside AWS, plus optional failover records if you have a domain. | `terraform/modules/dns` |
| **Systems Manager** | Session Manager for keyless shell access, Parameter Store as the DR control plane, Run Command for the load test. | `terraform/modules/disaster-recovery` |

---

## Architecture

```
                         Route 53 health checks
                     (probe both regions from outside AWS)
                                   |
         +-------------------------+-------------------------+
         |                                                   |
  ap-south-1  MUMBAI (active)                   ap-south-2  HYDERABAD (pilot light)
  +-------------------------------------+       +-------------------------------------+
  |  VPC 10.10.0.0/16                   |       |  VPC 10.20.0.0/16                   |
  |                                     |       |                                     |
  |  public      ALB  +  NAT  +  bastion|       |  public      ALB  +  NAT            |
  |     |                               |       |     |                               |
  |  app tier    Auto Scaling 2..4      |       |  app tier    Auto Scaling 1         |
  |     |        EC2 + nginx + Node     |       |     |        same golden AMI        |
  |     |                               |       |     |                               |
  |  db tier     RDS MySQL (Multi-AZ)   |       |  db tier     RDS read replica       |
  +-------------------------------------+       +-------------------------------------+
         |                                                   ^
         |  asynchronous replication                         |
         +---- RDS cross-region read replica ----------------+
         +---- EFS replication -----------------------------+
         +---- S3 cross-region replication -----------------+
         +---- Secrets Manager replica ---------------------+
         +---- KMS multi-region key ------------------------+
         +---- AWS Backup copy -----------------------------+
```

The DR region runs continuously but small: one instance, a read replica,
no write traffic. Failover promotes the replica, makes the shared storage
writable, and scales the fleet out. Nothing has to be created from
scratch during an incident, which is the whole point of a pilot light.

Full detail in [`docs/architecture/architecture.md`](docs/architecture/architecture.md).

---

## Before you start

You need:

- **An AWS account** with permission to create IAM roles, VPCs, RDS
  instances and KMS keys.
- **`ap-south-2` enabled.** Hyderabad is an opt-in region. It is off by
  default, and every DR step fails without it. Enable it under Account
  Settings, then wait a few minutes.
- **Terraform 1.10 or later.** The remote state backend uses
  `use_lockfile`, which replaced the DynamoDB lock table.
- **AWS CLI v2**, configured.

Check all of it at once:

```bash
bash scripts/setup/aws-cli-check.sh
```

That script verifies the tools, the credentials, the `ap-south-2` opt-in
status and the Elastic IP and VPC quotas, and prints the cost estimate
before anything is created.

---

## Cost

**Roughly 200 to 300 USD per month** if both regions are left running.
This is not a free-tier project. The two biggest line items are the four
NAT gateways (two per region, about 0.05 USD an hour each before data
charges) and the Multi-AZ RDS instance.

Three levers, in order of how much they save:

```hcl
# terraform.tfvars

single_nat_gateway = true   # one NAT per region instead of two.
                            # Saves the most. Costs you AZ
                            # independence for outbound traffic.

db_multi_az = false         # halves the database cost. Also removes
                            # the thing that handles an AZ failure
                            # without a DR failover, so the drill
                            # becomes less interesting.

desired_capacity = 1        # one application instance instead of two
```

To stop paying entirely, tear it down:

```bash
bash scripts/cleanup/cleanup.sh --plan   # see what would go
bash scripts/cleanup/cleanup.sh          # actually remove it
```

`terraform destroy` on its own is **not** sufficient. EFS cross-region
replication creates its destination file system itself, so Terraform has
no record of it and leaves it behind, billing, in a region you are not
looking at. The cleanup script handles that and several other orphans.

---

## Deploying

### The short version

```bash
# 1. Preflight
bash scripts/setup/aws-cli-check.sh

# 2. Initialise (local state; pass --remote for the S3 backend)
bash scripts/setup/terraform-init.sh

# 3. Primary region. Takes 25 to 40 minutes, mostly RDS and the AMI bake.
bash scripts/deployment/deploy-primary.sh

# 4. DR region. Reads the primary outputs and wires itself up.
bash scripts/deployment/deploy-dr.sh

# 5. Confirm both regions
bash scripts/disaster-recovery/health-check.sh
```

When it finishes:

```bash
terraform -chdir=terraform/environments/primary output application_url
terraform -chdir=terraform/environments/primary output next_steps
```

### Doing it by hand

```bash
cd terraform/environments/primary
cp terraform.tfvars.example terraform.tfvars
# edit terraform.tfvars: notification_email is the one worth setting

terraform init
terraform validate
terraform plan
terraform apply
```

Every variable has a default, so an apply with the example tfvars copied
across will not stop to ask you anything.

### Two things in the apply are slow for a reason

**The golden AMI bake.** `terraform apply` launches a builder instance,
waits for its first-boot script to finish installing nginx, Node.js and
the CloudWatch agent, then captures an AMI. The wait is a `time_sleep`
of 8 minutes by default, because `aws_ami_from_instance` will otherwise
happily capture a half-built machine.

If the bake is cut short, the fleet still works: the launch template's
boot script checks for a `.build-complete` marker and installs whatever
is missing. A short bake makes the first boot slower; it does not make
the deployment fail. Raise `build_wait_duration` if your instances take
longer.

**Waiting for capacity.** The apply does not return until the Auto
Scaling group reports healthy targets behind the load balancer. That is
what makes an apply that succeeds mean something.

### Deploying DR, and why there are two passes

The DR stack needs values from the primary stack (the AMI, the database
ARN, the KMS key), and the primary stack needs values back from DR (the
DR load balancer, for the failover DNS record and the dashboard). That
is a genuine cycle across two state files.

`deploy-dr.sh` resolves it the only way it can be resolved: apply DR
with the primary values, then feed the DR outputs back into the primary
tfvars and apply the primary stack again. The second primary apply
changes almost nothing, which is the point.

---

## Running the failover drill

This is the part the project exists for.

```bash
# 1. Baseline. Place some orders so there is data to lose.
bash tests/application/orders-test.sh

# 2. Confirm replication is actually working, end to end
bash scripts/testing/replication-test.sh --write-probe

# 3. Fail over. Prompts before anything irreversible.
bash scripts/disaster-recovery/failover.sh

# 4. Verify Hyderabad is serving and writable
bash scripts/disaster-recovery/health-check.sh
bash tests/application/orders-test.sh --dr
```

The failover script:

1. Captures the highest order ID in both regions and the current replica
   lag **before** promoting anything. Replica lag at the moment of
   failover is the RPO; anything the replica had not received is the
   data this failover loses.
2. Promotes the read replica. **This is one-way.** A promoted replica
   cannot be turned back into a replica of the old primary.
3. Deletes the EFS replication configuration, which is what makes the
   destination file system writable.
4. Points the DR fleet at the promoted database and refreshes it.
5. Scales the DR fleet out to production size.
6. Polls until the DR region is not just answering but accepting
   **writes** — serving and recovered are not the same thing.
7. Flips `/shopease/active-region` in Parameter Store.
8. Writes `docs/disaster-recovery/failover-run-<timestamp>.md` with the
   RTO, the RPO, the orders lost, and a per-phase timeline.

### Failing back

```bash
bash scripts/disaster-recovery/failback.sh --check   # is Mumbai ready?
bash scripts/disaster-recovery/failback.sh
```

Failback is harder than failover, and the script is honest about it.
Failover promotes a replica that already holds the data. Failback has to
move data that exists **only** in Hyderabad back to a Mumbai database
that does not have it, which means a snapshot, a cross-region copy and a
restore, with writes stopped for the duration. The script automates the
safe parts and stops before the step that replaces the Mumbai database,
because that is not a decision a script should make.

### Demonstrating Auto Scaling

```bash
bash scripts/testing/load-test.sh
```

HTTP load alone will not do it. Each response is a small piece of JSON,
so the instances stay well under 60% while the bottleneck sits in the
round trip from wherever you are running the script. The script also
places real CPU load on the instances through Systems Manager Run
Command, which is what crosses the threshold inside one alarm period.

Scale-in comes free: new instances launch without a CPU burner, so the
fleet average falls on its own, and the group drains back to its minimum
once the load stops.

---

## Why there is no domain

A registered domain is not needed and nothing here assumes one.

**What works without a domain:**

- Both regions are reachable at their load balancer DNS names, which AWS
  provides.
- **Route 53 health checks** work against a raw IP or a load balancer
  hostname. They are created unconditionally, so the drill still has an
  external, outside-AWS signal that a region has gone down — which is
  the part of Route 53 that actually matters to a DR design.
- The CloudWatch alarms built on those health checks work, including the
  one that tells you to start a failover.

**What a domain would add:** automatic DNS failover. With
`domain_name` set, Terraform creates a hosted zone and a pair of
failover records, so clients move to Hyderabad without anyone running
anything.

Without a domain, that final redirection is manual: you use the DR load
balancer's DNS name. Everything upstream of it — detection, promotion,
scaling, verification — is identical, and that is where the RTO is
actually spent.

If you do have a domain:

```hcl
domain_name = "example.com"   # plus the nameserver delegation
```

The validation suite asserts that every hosted zone and DNS record is
conditional, so a domain can never become a hidden requirement.

---

## Testing

```bash
# Terraform: syntax, formatting, wiring, and this project's own
# constraints. Needs no AWS credentials.
bash tests/terraform/validation.sh

# The application, against a deployed stack or a local container
bash tests/application/orders-test.sh
BASE_URL=http://localhost:3000 bash tests/application/orders-test.sh

# The database, through the path the application uses
bash scripts/testing/database-test.sh

# Every replication path, by configuration and optionally end to end
bash scripts/testing/replication-test.sh --write-probe

# Both regions, every layer
bash scripts/disaster-recovery/health-check.sh
bash scripts/disaster-recovery/health-check.sh --watch   # during a drill
```

On Windows, `scripts/testing/final-validation.ps1` runs the same
Terraform checks through PowerShell, and additionally verifies the AWS
identity and the `ap-south-2` opt-in status, so it needs credentials
where the shell suite does not.

`tests/terraform/validation.sh` is the one to run before every apply. It
checks things `terraform validate` cannot: that no required variable is
missing from the example tfvars, that no provider alias is referenced
without being declared, that every template variable is actually passed,
that no ingress rule opens a sensitive port to the internet, that the
KMS key is multi-region, and that the no-domain constraint still holds.

Running the application locally:

```bash
cd application
docker compose up --build      # MySQL and the app, no configuration needed
# then open http://localhost:3000
```

`compose.yaml` sets the database variables itself, so there is nothing to
fill in. It is self-contained on purpose: a local stack that needs
credentials is a local stack nobody runs.

To run it without Docker, copy the root `.env.example` into
`application/app/.env` and point `DB_HOST` at a MySQL you already have:

```bash
cp .env.example application/app/.env
cd application/app && npm ci && npm start
```

With no database reachable the application still starts and serves
`/health`, `/api/info` and the status page. `/health/ready` returns 503,
which is the correct answer rather than a failure to start — the same
split the load balancer relies on.

---

## Repository layout

```
terraform/
  bootstrap/              S3 bucket for remote state (apply once)
  environments/primary/   Mumbai: 15 modules wired together
  environments/dr/        Hyderabad: pilot light
  modules/                15 modules, one per concern

application/
  app/                    Node.js 22 + Express 5
    server.js
    config/database.js    Secrets Manager + the DB_HOST override DR needs
    controllers/          health, info, orders, uploads
    lib/                  logger, instance identity, session tracking
    public/index.html     status dashboard
  Dockerfile
  compose.yaml

scripts/
  setup/                  aws-cli-check.sh, terraform-init.sh
  deployment/             deploy-primary.sh, deploy-dr.sh
  disaster-recovery/      failover.sh, failback.sh, health-check.sh
  testing/                load-test.sh, database-test.sh, replication-test.sh
  cleanup/                cleanup.sh

tests/
  terraform/validation.sh
  application/orders-test.sh

monitoring/
  cloudwatch-alarms.json      every alarm, in put-metric-alarm shape
  cloudwatch-dashboard.json   the dashboard, in put-dashboard shape

docs/
  architecture/           the design and why it is shaped this way
  implementation/         notes, and the reports the scripts write
  disaster-recovery/      the drill: runbook, results, reports
  screenshots/            for your own evidence
```

---

## Design decisions worth knowing about

### The multi-region key is load-bearing

RDS will not create a cross-region read replica from a database
encrypted with the default `aws/rds` key. The key has to exist in both
regions, which means a customer-managed multi-region key with a replica.

This is the single constraint the whole DR design rests on, and it is
easy to miss until the replica creation fails with a message about key
availability. The `kms` module exists for this reason, and
`tests/terraform/validation.sh` asserts it.

### Liveness and readiness are different checks

`/health` always returns 200 while the process is running. `/health/ready`
returns 503 when the database is unreachable.

The split matters more than it looks. If liveness depended on the
database, one database hiccup would fail every instance's health check at
once, the Auto Scaling group would start replacing a fleet that was
working fine, and `terraform apply` would time out waiting for capacity
that could never arrive. Readiness pulls an instance out of the load
balancer without condemning it.

### Credentials are resolved by name, not by ARN

The Secrets Manager secret is replicated to Hyderabad under the **same
name**. The application looks it up by name, so one golden AMI boots
correctly in either region with no rebuild and no region-specific
configuration. A replica's ARN differs by region; its name does not.

### The DR topology lives in Parameter Store

The failover and failback scripts read the topology from SSM Parameter
Store rather than from hardcoded identifiers or Terraform outputs. A
runbook that depends on reading state from the region that just went down
is a runbook that does not work on the day you need it. The scripts fall
back to Terraform outputs when Parameter Store is unreachable, which is
the less realistic case.

### Custom metrics come from the logs

`OrdersCreated`, `ActiveSessions` and `DatabaseErrors` are extracted from
the application's JSON log lines by CloudWatch Logs metric filters, not
pushed with `PutMetricData`. That keeps the application free of AWS SDK
calls and of the IAM permissions it would otherwise need, and the metric
still exists for a line written while the instance could not reach
CloudWatch.

### The Route 53 alarms live in us-east-1

Route 53 is a global service and publishes `HealthCheckStatus` only in
`us-east-1`, whatever region the resources it watches are in. That is why
`providers.tf` declares a third provider alias that is used for exactly
two alarms.

---

## Troubleshooting

**`terraform apply` hangs waiting for capacity.**
The instances are launching but failing the load balancer health check.
Check in this order: the target group health
(`aws elbv2 describe-target-health`), then the boot log on an instance
(`aws ssm start-session --target <id>` then
`sudo journalctl -u shopease -n 100`), then whether nginx is listening on
80.

**The read replica will not create.**
Almost always the KMS key. The source database must be encrypted with a
multi-region customer-managed key, and the replica key must exist in
`ap-south-2`. Check `terraform output kms_replica_key_arn`.

**Nothing arrives from SNS.**
The email subscription needs confirming from the inbox. Until someone
clicks the link, `aws sns list-subscriptions-by-topic` shows the
subscription as `PendingConfirmation` and no alert is delivered.

**`/health/ready` returns 503.**
The application cannot reach MySQL. In order: the database security group
must allow 3306 from the app security group; the credentials secret must
exist in this region under the expected name; the instance role must
allow `secretsmanager:GetSecretValue`. `scripts/testing/database-test.sh`
prints exactly this list when it fails.

**Uploads return 503 in the DR region.**
Correct, before a failover. The replicated EFS file system is read-only
until the replication configuration is deleted, which is what failover
does. The application reports this rather than erroring.

**Writes return 503 in the DR region.**
Also correct. The DR database is a read replica until it is promoted.

**Anything in `ap-south-2` fails with a region error.**
Hyderabad is opt-in and off by default. Enable it in Account Settings
and give it a few minutes.

**The apply fails on an S3 bucket name.**
Bucket names are global. Change `project_name`, or add a suffix.

**A redeploy fails on the Secrets Manager secret name.**
Deleted secrets are retained for a recovery window, and the name stays
taken. Force it:

```bash
aws secretsmanager delete-secret --secret-id shopease/database/credentials \
  --force-delete-without-recovery --region ap-south-1
```

---

## Tearing it down

```bash
bash scripts/cleanup/cleanup.sh --plan    # inventory, changes nothing
bash scripts/cleanup/cleanup.sh           # ordered teardown
bash scripts/cleanup/cleanup.sh --sweep   # orphans only, run again later
```

The order matters. The DR read replica has to go before its source
database, and Terraform cannot see that dependency because the two live
in separate state files. The script enforces it, then sweeps up what
destroy cannot reach: the EFS destination file system AWS owns, snapshots
and AMIs created on a schedule after apply ran, recovery points copied
into the DR vault, log groups, SSM parameters and Route 53 health checks.

It finishes by counting what is still billable in both regions, so
"complete" means something.

Two things survive on purpose. KMS keys sit in `PendingDeletion` for at
least 7 days and cost nothing while they wait. Deleted secrets are
retained for their recovery window.

Check the bill two days later rather than two minutes later. Some charges
land late.
