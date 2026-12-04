# ShopEase architecture

ShopEase is a case-study scenario. The workload is a simulated
e-commerce application; there are no real customers and no real traffic.
It exists to give a multi-region disaster recovery design something real
to fail over, so that the recovery numbers can be measured instead of
asserted.

This document explains the shape of the design and the reasoning behind
the choices that are not obvious. For the deployment steps see the
[README](../../README.md); for what went wrong while building it see
[implementation notes](../implementation/implementation-notes.md).

---

## Contents

- [The requirement](#the-requirement)
- [Recovery strategy: why pilot light](#recovery-strategy-why-pilot-light)
- [Region choice](#region-choice)
- [Network design](#network-design)
- [Compute and scaling](#compute-and-scaling)
- [Data layer](#data-layer)
- [Encryption, and the one constraint everything rests on](#encryption-and-the-one-constraint-everything-rests-on)
- [Identity and access](#identity-and-access)
- [Observability](#observability)
- [The DR control plane](#the-dr-control-plane)
- [Failure modes, and which layer handles each](#failure-modes-and-which-layer-handles-each)
- [Failover sequence](#failover-sequence)
- [What this design does not do](#what-this-design-does-not-do)

---

## The requirement

Two numbers, and everything else follows from them:

| Objective | Target | Meaning |
| --- | --- | --- |
| **RTO** | 30 minutes | Time from detecting a regional failure to serving traffic again |
| **RPO** | 300 seconds | How much recent data a failover is allowed to lose |

Three further constraints shaped the build:

1. **No registered domain.** The design cannot depend on DNS it does not
   own. See [no domain](#no-domain-and-what-that-costs).
2. **`terraform apply` must succeed from a clean account** with no manual
   steps between resources.
3. **Reproducible from code.** Rebuilding the primary region from an
   empty account is itself one of the measured numbers.

---

## Recovery strategy: why pilot light

Four strategies were available. The choice is a straight trade between
money and minutes.

| Strategy | RTO | Monthly cost | Why not this one |
| --- | --- | --- | --- |
| Backup and restore | Hours | Lowest | Restoring an RDS snapshot cross-region alone exceeds 30 minutes |
| **Pilot light** | **Tens of minutes** | **Moderate** | **Chosen** |
| Warm standby | Minutes | High | Needs a writable second database running continuously |
| Active-active | Near zero | Highest | Needs multi-region write conflict resolution, which this application has no reason to have |

Pilot light is the only one that meets a 30 minute RTO without paying for
a second production region.

What runs continuously in the DR region:

- The full network: VPC, subnets, route tables, gateways
- An Auto Scaling group with **one** instance, from the same golden AMI
- A load balancer, already registered and health-checking
- An **RDS read replica**, receiving writes asynchronously from Mumbai
- Replicated EFS, S3 buckets, secrets and KMS keys

What does **not** run until failover:

- Production fleet capacity
- A **writable** database

That second line is the whole design. The data is already in Hyderabad
continuously, which is what bounds the RPO. What failover does is make it
*writable* and add capacity — both fast operations compared to creating
anything.

### Where the 30 minutes goes

```
  0:00   Detection. Route 53 health checks fail from 3 of 3 checkers,
         CloudWatch alarm fires after 3 periods.          ~3 min

  3:00   Promote the read replica. RDS takes its own time
         here and nothing can hurry it.                   ~5-10 min

 12:00   Delete the EFS replication configuration, which is
         what makes the destination writable.             ~1 min

 13:00   Point the fleet at the promoted database and
         refresh the instances.                           ~3 min

 16:00   Scale out to production capacity and wait for
         health checks to pass.                           ~5 min

 21:00   Verify writes are being accepted.                ~2 min

 23:00   Serving.
```

Replica promotion is the single largest block and it is not
scriptable-away. That is the honest reason the target is 30 minutes
rather than 5.

---

## Region choice

**Mumbai `ap-south-1`** as primary and **Hyderabad `ap-south-2`** as DR.

Both are in India, which keeps replication latency low (single-digit
milliseconds between them) and keeps data in one jurisdiction. They are
far enough apart to be independent of a single physical event.

Hyderabad being an **opt-in region** matters practically: it is disabled
by default, and every DR resource fails to create until it is enabled.
`scripts/setup/aws-cli-check.sh` checks this first, because the error
AWS returns otherwise does not make the cause obvious.

Both regions have three availability zones. The stack uses two in each,
set by `availability_zone_count`, because two is the minimum for
Multi-AZ RDS and for a load balancer, and a third adds a NAT gateway's
hourly cost for no additional resilience that this design exercises.

---

## Network design

Identical shape in both regions, different address space so the two can
be peered later without renumbering.

```
Mumbai      10.10.0.0/16
Hyderabad   10.20.0.0/16
```

Three tiers per region, each spread across two availability zones:

| Tier | Mumbai CIDRs | Contains | Route to internet |
| --- | --- | --- | --- |
| Public | 10.10.1.0/24, 10.10.2.0/24 | ALB, NAT gateways, bastion | Internet gateway |
| Private app | 10.10.11.0/24, 10.10.12.0/24 | EC2 fleet, EFS mount targets | NAT gateway, outbound only |
| Private database | 10.10.21.0/24, 10.10.22.0/24 | RDS | **None** |

The database tier has no route to an internet gateway and no route to a
NAT gateway. It can be reached from the application tier and nowhere
else. That is enforced in two independent places — security groups and
network ACLs — which is the point of having both.

### Security groups: a chain, not a list

Each rule names the security group it accepts from, rather than a CIDR
block:

```
internet  ->  alb-sg       (80, 443 from 0.0.0.0/0)
alb-sg    ->  app-sg       (3000)
app-sg    ->  database-sg  (3306)
app-sg    ->  efs-sg       (2049)
bastion   ->  app-sg       (22)
```

Nothing in this chain can be reached by widening a CIDR somewhere else,
and the rules stay correct as instances come and go. The only
`0.0.0.0/0` ingress in the whole design is ports 80 and 443 on the load
balancer; `tests/terraform/validation.sh` asserts that, walking every
ingress block and checking its port.

### NACLs: a second, cruder layer

Security groups are stateful and attached to instances. NACLs are
stateless and attached to subnets, which makes them awkward — every
reply needs an explicit ephemeral-port rule — but it also makes them a
genuinely independent control. A security group misconfigured by a later
change does not open a path the subnet still refuses.

The database NACL is the one that earns its keep: it permits 3306 from
the app subnets and ephemeral ports back, and nothing else, in either
direction.

### Bastion, and why it is nearly unnecessary

There is a bastion host, and by default there is **no SSH rule on it at
all**. `admin_cidr` defaults to `null`, and the ingress rule is created
by a `dynamic` block that produces nothing when it is unset.

Shell access goes through **Systems Manager Session Manager** instead:
no open port, no key pair, no bastion hop, and every session is logged.
The bastion remains for the case where Session Manager is unavailable,
and for demonstrating that the subnet tiers are actually separated.

### Flow logs

VPC flow logs go to CloudWatch Logs. They are the only way to answer
"did that packet arrive and get rejected, or never arrive at all",
which is the question every connectivity problem eventually reduces to.

---

## Compute and scaling

### The golden AMI pattern

`terraform apply` launches a builder instance, waits for its first-boot
script to install nginx, Node.js 22, the CloudWatch agent and the
application, then captures an AMI with `aws_ami_from_instance`. The
Auto Scaling group launches from that AMI.

The alternative — a stock AMI plus a long `user_data` script — makes
every scale-out event wait several minutes for package installation,
which defeats the purpose of scaling on a CPU alarm.

**The race, and how it is handled.** `aws_ami_from_instance` does not
wait for `user_data` to finish; it waits for the instance to be
*running*. Capture it too early and you get an AMI of a half-built
machine, and the failure appears much later as instances that never pass
a health check.

Two defences:

1. A `time_sleep` resource gates the capture (8 minutes by default,
   `build_wait_duration`).
2. The build script writes a `.build-complete` marker, and the launch
   template's boot script checks for it. If the marker is missing, it
   installs what is missing itself.

So an under-baked AMI degrades into a slower first boot rather than a
failed deployment. That is deliberate: the first defence is a timer, and
timers are guesses.

### Two processes per instance

```
  :80    nginx          reverse proxy, static files, access logs
  :3000  Node.js        the application, bound to localhost
```

The load balancer health-checks nginx on 80. The application is not
directly reachable from outside the instance.

This is more moving parts than running Node on 80 directly, and it buys
three things: nginx serves static files without waking the application,
nginx access logs feed CloudWatch in a standard format, and a crashed
application still produces a 502 from nginx rather than a connection
reset, which is a far more legible signal.

### Scaling policy

| | |
| --- | --- |
| Minimum | 1 |
| Desired | 2 |
| Maximum | 4 |
| Scale out | fleet-average CPU above 60%, 2 consecutive 60s periods |
| Scale in | fleet-average CPU below 30%, 2 consecutive 60s periods |

Two periods, not one: a single spike is not a trend, and an Auto Scaling
group that reacts to noise oscillates.

**CPU appears twice in the alarms, at 60% and at 80%, doing different
jobs.** The 60% alarm is a *control* — wired to a scaling policy, and
nobody is notified, because crossing 60% is normal and the correct
response is to add an instance. The 80% alarm is a *notification*: the
fleet is still hot after scaling had its chance, which usually means
`max_size` has been reached. That is worth an email.

### What makes an instance replaceable

Nothing an instance holds is unique to it:

- **Session state** is in memory and short-lived; the load balancer does
  not use sticky sessions.
- **Uploads** go to EFS, mounted at `/mnt/efs/uploads` by every instance.
  A file written through one instance is immediately visible through
  every other, and survives the whole fleet being replaced.
- **Credentials** come from Secrets Manager at boot, looked up by name.
- **Logs** ship to CloudWatch, so a terminated instance's logs outlive it.

This is what lets the DR region run one instance and scale to four during
a failover without any instance needing to be special.

---

## Data layer

### RDS MySQL

| | |
| --- | --- |
| Engine | MySQL 8.0 |
| Class | `db.t3.micro` |
| Multi-AZ | Yes, in Mumbai |
| Storage | 20 GB, autoscaling to 100 GB, encrypted with the CMK |
| Backups | 7 days of automated backups |
| Cross-region | Read replica in Hyderabad |

**Multi-AZ and the cross-region replica solve different problems, and
the distinction matters.**

Multi-AZ is a synchronous standby in a second availability zone within
Mumbai. If an AZ fails, RDS fails over to it automatically, in a minute
or two, with **no data loss** and nothing for an operator to do. This
handles the common case.

The cross-region replica is asynchronous and in another region. It exists
only for the case where all of Mumbai is unavailable. Promoting it is
manual, one-way, and loses whatever had not replicated — which is why
replica lag is monitored and alarmed, because that lag *is* the RPO.

Most "disaster recovery" incidents are actually single-AZ incidents, and
Multi-AZ absorbs them without anyone running a script.

### Credentials, and why by name

The master password is generated by Terraform (`random_password`) and
stored in Secrets Manager. The secret is **replicated to Hyderabad under
the same name**.

The application resolves it by name, not by ARN. A replica's ARN differs
by region; its name does not. So one golden AMI boots correctly in either
region with no rebuild and no region-specific configuration baked in.

`config/database.js` also honours a `DB_HOST` environment variable that
overrides the host in the secret. That one override is the mechanism
failover uses: after promoting the replica, the fleet is pointed at the
new endpoint without rewriting the secret.

### EFS

A single file system per region, mounted by every instance at
`/mnt/efs/uploads` through an access point that fixes the ownership and
permissions, with a mount target in each app subnet.

Cross-region replication to Hyderabad is configured on the Mumbai file
system. Two things about it are worth knowing before an incident:

1. **AWS creates and owns the destination file system.** Terraform never
   learns its id. That means `terraform destroy` removes the replication
   configuration and leaves the file system behind, billing, in a region
   nobody is watching. `scripts/cleanup/cleanup.sh` records the id before
   destroying and then deletes it.
2. **The destination is read-only** until the replication configuration
   is deleted. That is why failover deletes it, and why uploads to the DR
   region return 503 before a failover. The application reports that
   state rather than erroring on it.

### EBS

The root volume of each instance, plus a separate encrypted data volume
attached to the bastion. Snapshots are taken daily by a **Data Lifecycle
Manager** policy that keeps 7 and copies each one cross-region.

DLM rather than a scheduled Lambda: there is no code to maintain, and the
retention and copy rules are declarative. The trade is that DLM runs on
its own schedule, so a stack applied in the last day has no snapshots
yet — which is why the test scripts report that as a warning rather than
a failure.

### S3

Three buckets per region, each replicated to its counterpart:

| Bucket | Holds | Lifecycle |
| --- | --- | --- |
| `assets` | Static files, the application artefact | Versioned |
| `uploads` | Database backup exports | Versioned |
| `logs` | ALB access logs | Standard-IA at 30 days, deleted at 90 |

Replication with SSE-KMS needs more than a destination. The rule needs
`source_selection_criteria` to include encrypted objects at all, an
`encryption_configuration` naming the destination key, and the
replication role needs `kms:Decrypt` on the source key and
`kms:GenerateDataKey` on the destination key, scoped with
`kms:ViaService`. Miss any one of them and replication silently does
nothing — the rule shows `Enabled` in the console and no objects arrive.
That is why `scripts/testing/replication-test.sh` compares object counts
rather than reading the configuration.

### AWS Backup

RDS has automated backups. EBS has DLM snapshots. **EFS has neither**,
and that gap is what AWS Backup covers here: a scheduled plan with
cross-region copy into a Hyderabad vault, plus an on-demand command for
taking a backup before a drill.

---

## Encryption, and the one constraint everything rests on

Everything at rest is encrypted with a **customer-managed multi-region
KMS key**: RDS storage, EBS volumes, the EFS file system, S3 objects and
the Secrets Manager secret.

This is not a box-ticking choice. **RDS will not create a cross-region
read replica from a database encrypted with the default `aws/rds` key.**
The key has to exist in both regions, which means
`aws_kms_key` with `multi_region = true` plus an `aws_kms_replica_key`
in Hyderabad.

Without that, the entire DR design is impossible — and the failure
appears late, as an error about key availability when the replica is
created, long after the decision that caused it. `tests/terraform/validation.sh`
asserts the key is multi-region for exactly this reason.

**One deliberate exception.** The Auto Scaling group's root volumes stay
on the AWS-managed EBS key. A customer-managed key there requires a
grant for the Auto Scaling service-linked role, and a missing grant
surfaces as an opaque instance launch failure with no useful message.
The root volumes hold no data that is not also in the AMI, so the
exception costs nothing and removes a sharp edge.

---

## Identity and access

### Humans

Three groups, and users assigned to them:

| Group | Permission |
| --- | --- |
| `administrators` | Broad access |
| `developers` | Read everything, write to non-production resources |
| `read-only` | Read everything |

MFA is required. A password policy enforces length and rotation.

**The guardrail the brief asks for** is an explicit `Deny` attached to
the developers group covering `rds:DeleteDBInstance`,
`rds:DeleteDBCluster` and related actions on production database ARNs.

An explicit Deny cannot be overridden by any Allow, including an
administrator attaching a broader policy later. That is the difference
between a guardrail and a preference.

The policy also uses `&{aws:username}` so each user can manage their own
credentials and MFA device without being able to touch anyone else's.

### Machines

The EC2 instance role grants, and only grants:

- `secretsmanager:GetSecretValue` on the database secret
- `kms:Decrypt` through Secrets Manager and EFS
- `cloudwatch:PutMetricData` and the CloudWatch Logs write actions
- `s3:GetObject` on the assets bucket and `s3:PutObject` on uploads
- `ssm:*` as needed by Session Manager and the agent
- `elasticfilesystem:ClientMount` and `ClientWrite` on the file system

The resource ARNs are scoped by **name prefix** rather than by
referencing the resources directly. That is a concession to a real
problem: the IAM module and the resource modules would otherwise have to
reference each other, and Terraform would see a dependency cycle. A
prefix-scoped ARN is a little broader than an exact one and avoids
restructuring the whole module graph to express something no tighter in
practice.

---

## Observability

### The three layers

**Metrics.** AWS publishes CPU, request counts, latency, replica lag and
so on. The CloudWatch **agent** adds what EC2 does not report at all:
disk usage and memory. Those two have to come from inside the instance,
which is the entire reason the agent is installed.

**Logs.** Four streams per instance go to CloudWatch Logs: the
application's JSON log, nginx access, nginx error, and the boot log. The
boot log is the one that earns its place — when an instance fails its
health check, the answer is nearly always in the boot log of an instance
that no longer exists.

**Business metrics.** `OrdersCreated`, `ActiveSessions` and
`DatabaseErrors` are extracted from the application's JSON log lines by
**CloudWatch Logs metric filters**.

Deriving them from logs rather than calling `PutMetricData` keeps the
application free of AWS SDK calls and of the IAM permissions it would
otherwise need. It also means the metric exists for a log line written
while the instance could not reach CloudWatch — the agent ships it when
connectivity returns, and the filter extracts it then.

### Alarms

Fifteen alarms, in `monitoring/cloudwatch-alarms.json` with their exact
thresholds. The ones that matter most:

| Alarm | Fires when | Why it matters |
| --- | --- | --- |
| `no-healthy-targets` | Healthy hosts below 1 | The site is down, whatever every other metric says |
| `replica-lag-high` | Lag above the RPO target | A failover now would lose more than promised |
| `primary-region-unhealthy` | Route 53 checkers fail | The signal to start a failover |
| `application-database-errors` | More than 5 in 5 minutes | Derived from logs; catches what AWS metrics cannot see |

**`treat_missing_data` is set per alarm, not globally.** Most use
`notBreaching`, so a metric gap does not cry wolf.
`no-healthy-targets` and `replica-lag-high` use `breaching`, because for
those two an absence of data and the bad state mean the same thing:
nothing is serving, or the replica's state is unknown.

### The Route 53 alarms live in us-east-1

Route 53 is global and publishes `HealthCheckStatus` only in
`us-east-1`, whatever region the resources it watches are in. That is why
`providers.tf` declares a third provider alias used for exactly two
alarms. It looks like a mistake in the code and is not.

### No domain, and what that costs

Route 53 **health checks** need no domain. They probe a load balancer
hostname from multiple AWS locations outside the region, which is exactly
the signal a DR design needs: an outside-in view that does not depend on
the failing region reporting its own failure.

So detection works fully without a domain. What a domain would add is
**automatic DNS failover** — with `domain_name` set, Terraform creates a
hosted zone and failover records and clients move on their own.

Without one, the final redirection is manual: use the DR load balancer's
DNS name. Everything upstream — detection, promotion, scaling,
verification — is identical, and that is where the RTO is actually
spent. Every hosted zone and DNS record is created behind a `count`, and
the validation suite asserts it, so a domain can never become a hidden
requirement.

---

## The DR control plane

The failover and failback scripts need to know the topology: which
database, which Auto Scaling group, which file system, which region is
currently live.

Three places that could live, and two of them are wrong:

- **Hardcoded in the scripts.** Breaks the first time anything is
  renamed, and silently.
- **Read from Terraform outputs.** Requires the state file, and the
  state file commonly lives in the region that just went down.
- **SSM Parameter Store, written in both regions.** Reachable during a
  regional outage, which is the only time it is needed.

The `disaster-recovery` module publishes the whole topology to Parameter
Store under `/shopease/`, including `/shopease/active-region`, which the
failover script flips. The parameter has `ignore_changes = [value]` so a
later `terraform apply` does not drag the active region back to Mumbai
while Hyderabad is still serving traffic.

The failover runbook itself is stored there too, as JSON. A runbook in a
wiki is a runbook nobody can reach when the wiki is in the region that
went down.

The scripts fall back to Terraform outputs when Parameter Store is
unreachable — the less realistic case, but free to support.

---

## Failure modes, and which layer handles each

| What fails | What handles it | Operator action | Data loss |
| --- | --- | --- | --- |
| One EC2 instance | ALB health check, then Auto Scaling replaces it | None | None |
| An availability zone | Multi-AZ RDS fails over; ASG launches in the surviving AZ | None | None |
| The application process | nginx returns 502, readiness fails, instance leaves the pool | None | None |
| The database becomes unreachable | Readiness fails, liveness does not, so instances are not replaced | Investigate | None |
| A file deleted from EFS | AWS Backup recovery point | Restore | Since last backup |
| An S3 object overwritten | Bucket versioning | Restore the prior version | None |
| A table dropped | RDS point-in-time restore, up to 7 days | Restore | To the restore point |
| **The whole region** | **Cross-region replication plus failover** | **Run failover.sh** | **Up to the replica lag** |

Only the last row needs a human, and that is the design working as
intended. The rows above it are absorbed by the architecture.

---

## Failover sequence

What `scripts/disaster-recovery/failover.sh` does, and why in that order.

**Before anything.** Record the highest order ID in both regions and the
current replica lag. The lag *is* the RPO, and once the replica is
promoted the number is gone. Measuring it afterwards is not possible.

**1. Promote the read replica.** The slow step, and one-way. A promoted
replica cannot be turned back into a replica of the old primary — which
is why failback needs a snapshot restore rather than just flipping
direction.

**2. Delete the EFS replication configuration.** The destination file
system is read-only until this happens. Deleting the configuration is
what makes uploads possible in Hyderabad.

**3. Point the fleet at the promoted database.** Set `DB_HOST` and start
an instance refresh. The secret itself is untouched, so there is nothing
to undo later.

**4. Scale out.** Raise minimum and desired capacity to production size
and wait for health checks.

**5. Wait for writes, not for a 200.** The script polls `/api/info` for
`"acceptsWrites":true`. An instance answering liveness is not a region
that has recovered; the application must be able to write, which is what
promotion was for.

**6. Flip `/shopease/active-region`.** So every subsequent script, and
the application's own reporting, agrees about which region is live.

**7. Write the report.** RTO, RPO, orders lost, per-phase timings, to
`docs/disaster-recovery/failover-run-<timestamp>.md`.

### Failback is not failover in reverse

Failover promotes a replica that already holds the data. Failback has to
move data that exists **only** in Hyderabad back to a Mumbai database
that does not have it, and the promoted database cannot be demoted.

That means: stop writes, snapshot Hyderabad, copy the snapshot
cross-region, restore it in Mumbai, re-point the fleet, rebuild the
Hyderabad replica from the new Mumbai primary, then move traffic back.

A cross-region snapshot copy takes 10 to 20 minutes even for a small
database, and anything written to Hyderabad after the snapshot is taken
will not be in the restored Mumbai database. There is no way around that
with asynchronous replication. The only question is whether the gap is
planned or discovered, which is why `failback.sh` stops for a
maintenance window instead of pretending there is not one.

---

## What this design does not do

Stating the limits is part of the design.

- **No automatic failover.** Promoting a replica is irreversible and a
  false positive is expensive. A human decides; the script does the
  work. Automating this would need a consensus mechanism that is itself
  more complex than the thing it protects.
- **No multi-region writes.** Hyderabad is read-only until promoted.
  Active-active would need conflict resolution that an order table has
  no reason to carry.
- **No automatic client redirection without a domain.** By design; see
  above.
- **RPO is bounded by replica lag, not by zero.** Asynchronous
  replication cannot promise zero loss. A synchronous cross-region
  design would add write latency on every request to protect against an
  event that may never happen.
- **The RTO target is 30 minutes, not 5.** Replica promotion sets the
  floor. A warm standby with a writable database would be faster and
  would cost roughly double.
- **Backups are retained for 7 days, not years.** A case study, not a
  compliance regime. The retention is a variable.

---

## Reading the code

| To understand | Read |
| --- | --- |
| How the regions are wired | `terraform/environments/primary/main.tf` |
| What DR actually runs | `terraform/environments/dr/main.tf` |
| Why the KMS key is shaped that way | `terraform/modules/kms/main.tf` |
| How an instance builds itself | `terraform/modules/compute/templates/golden_ami_build.sh.tftpl` |
| How an instance recovers from a bad AMI | `terraform/modules/autoscaling/templates/app_runtime.sh.tftpl` |
| What the application reports and why | `application/app/controllers/healthController.js` |
| What failover does, step by step | `scripts/disaster-recovery/failover.sh` |
| What went wrong while building this | `docs/implementation/implementation-notes.md` |
