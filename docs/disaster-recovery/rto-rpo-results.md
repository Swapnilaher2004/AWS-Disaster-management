# ShopEase disaster recovery: RTO and RPO results

## 1. Project information

| | |
| --- | --- |
| Project | ShopEase |
| Architecture | Multi-region pilot light |
| Primary region | Mumbai `ap-south-1` |
| DR region | Hyderabad `ap-south-2` |
| Environment | Simulated e-commerce workload, case study. No real users or traffic. |
| Date of exercise | `___` |
| Run by | `___` |

**Targets this design is held to**

| Objective | Target | Set in |
| --- | --- | --- |
| RTO | 30 minutes | `rto_target_minutes` in `terraform.tfvars` |
| RPO | 300 seconds | `rpo_target_seconds` in `terraform.tfvars` |

The RPO target is not just documentation: it is the threshold on the
`shopease-replica-lag-high` alarm, so lowering it makes the alarm
stricter.

---

## 2. Filling this in

Every `___` below is produced by a script. Nothing here needs to be
estimated or calculated by hand.

```bash
# Before the drill: baseline, and prove replication works
bash scripts/disaster-recovery/health-check.sh
bash scripts/testing/replication-test.sh --write-probe

# Create some data, so there is something to lose
bash tests/application/orders-test.sh

# The drill itself. Measures and reports everything.
bash scripts/disaster-recovery/failover.sh

# After: confirm Hyderabad is serving and writable
bash scripts/disaster-recovery/health-check.sh
bash tests/application/orders-test.sh --dr
```

`failover.sh` writes
`docs/disaster-recovery/failover-run-<timestamp>.md` containing the RTO,
the replica lag at promotion, the orders lost, a per-phase breakdown and
the environment. Copy those numbers into this document and into the
[README](../../README.md) results table.

---

## 3. RTO: recovery time objective

RTO is the time from the start of the recovery exercise to the DR region
accepting writes.

**Serving is not the same as recovered.** An instance answering
`/health` with a 200 proves the process is alive. The region has
recovered when it can accept a *write*, which is what promoting the
replica was for. `failover.sh` polls `/api/info` for
`"acceptsWrites":true` and stops the clock there, not at the first 200.

| Phase | Duration | Reported by |
| --- | --- | --- |
| 1. Promote the read replica | `___` | Phase 1 of 5 |
| 2. Make shared storage writable (delete EFS replication) | `___` | Phase 2 of 5 |
| 3. Point the DR fleet at the promoted database | `___` | Phase 3 of 5 |
| 4. Scale the DR fleet out | `___` | Phase 4 of 5 |
| 5. Wait for the DR region to accept writes | `___` | Phase 5 of 5 |
| **Total (measured RTO)** | **`___`** | `RTO_SECONDS` |

| | |
| --- | --- |
| Failover started (T0) | `___` |
| DR serving writes | `___` |
| **Measured RTO** | `___` |
| Target | 30 minutes |
| Met? | `___` |

**What to expect.** Phase 1 dominates. RDS replica promotion takes
several minutes and nothing in the script can speed it up; that is the
honest reason the target is 30 minutes rather than 5. If the total is far
below 30 minutes, check that phase 5 actually waited for
`acceptsWrites` rather than exiting early on a timeout.

Detection time is **not** included above. Add it for an end-to-end
figure: the `shopease-primary-region-unhealthy` alarm needs 3 periods of
60 seconds, so roughly 3 minutes from the region becoming unreachable to
an operator being told.

---

## 4. RPO: recovery point objective

RPO is how much recent data the failover lost. It is measured two ways,
and both are recorded because they answer different questions.

### 4a. In seconds: replica lag at the moment of promotion

This is the number that matters for the objective. `failover.sh` reads
the `ReplicaLag` metric **before** promoting anything, because once the
replica is promoted the number is gone and cannot be recovered
afterwards.

| | |
| --- | --- |
| Replica lag at promotion | `___` seconds |
| Target | 300 seconds |
| Met? | `___` |

### 4b. In rows: orders that existed in Mumbai and not in Hyderabad

More legible than seconds, and a direct check on whether the lag figure
was telling the truth.

| | |
| --- | --- |
| Highest order ID in Mumbai at T0 | `___` |
| Highest order ID in Hyderabad after promotion | `___` |
| **Orders lost** | `___` |

A difference of 0 means every write had replicated before the failover.
That is the expected result on an idle system and does **not** prove the
RPO is zero: it proves there was nothing in flight at that moment. To
test the interesting case, run `scripts/testing/load-test.sh` in another
terminal so writes are in flight when the failover starts.

### 4c. Per-component replication delay

Measured by `scripts/testing/replication-test.sh --write-probe`, which
writes a real object and a real row and waits for each to appear in
Hyderabad.

| Component | Measured delay | How |
| --- | --- | --- |
| RDS | `___` | Order written to Mumbai, polled in Hyderabad until readable |
| S3 | `___` | Object written to the assets bucket, polled in the replica bucket |
| EFS | `___` | `LastReplicatedTimestamp` from `describe-replication-configurations` |
| Secrets Manager | `___` | Replication status, which is `InSync` or not rather than timed |

S3 and EFS replication delays do not affect the stated RPO, which is
bound by the database. They are recorded because a bucket that has
silently stopped replicating is a failure that nothing alarms on.

---

## 5. Rebuild from code

How long it takes to build the primary region from nothing. Measured by
`scripts/deployment/deploy-primary.sh`, which times its own apply.

| | |
| --- | --- |
| Date | `___` |
| `terraform apply` duration | `___` |
| Of which: golden AMI bake | `___` (`build_wait_duration`, 8m by default) |
| Of which: RDS creation | `___` (typically 10 to 15 minutes) |
| Time until `/health` returned 200 | `___` |

This is a different number from the RTO and should not be confused with
it. Rebuilding from code is what you do when there is no DR region to
fail over to; the pilot light exists precisely so that this number never
appears on the critical path during an incident.

---

## 6. Auto Scaling under load

Measured by `scripts/testing/load-test.sh`, which writes
`docs/implementation/load-test-<timestamp>.md`.

| | |
| --- | --- |
| Starting capacity | `___` instances |
| **Peak capacity** | `___` instances |
| Configured maximum | 4 |
| Peak fleet-average CPU | `___` % |
| Time from load start to first scale-out | `___` |
| Time from load stop to first scale-in | `___` |
| Returned to starting capacity | `___` |

Scale-out needs the fleet average above 60% for two consecutive 60
second periods, then instance boot and health check registration. Three
to five minutes from load to new serving capacity is the expected shape,
not a fault.

---

## 7. Test environment

| | Command to read it |
| --- | --- |
| Primary endpoint | `terraform -chdir=terraform/environments/primary output -raw alb_dns_name` |
| DR endpoint | `terraform -chdir=terraform/environments/dr output -raw dr_alb_dns_name` |
| Primary database | `terraform -chdir=terraform/environments/primary output -raw database_identifier` |
| DR database | `terraform -chdir=terraform/environments/dr output -raw dr_database_identifier` |
| Golden AMI | `terraform -chdir=terraform/environments/primary output -raw golden_ami_id` |
| Active region | `aws ssm get-parameter --name /shopease/active-region --region ap-south-1 --query Parameter.Value --output text` |

Record the resolved values here:

| | |
| --- | --- |
| Primary endpoint | `___` |
| DR endpoint | `___` |
| Primary database | `___` |
| DR database | `___` |
| Instance type / count at T0 | `___` |
| Database class / Multi-AZ | `___` |

---

## 8. Test results

| Test | Result | Evidence |
| --- | --- | --- |
| Primary region healthy before the drill | `___` | `health-check.sh` output |
| Every replication path working | `___` | `replication-test.sh --write-probe` |
| Replica lag within target before the drill | `___` | `health-check.sh` |
| Replica promoted successfully | `___` | `failover.sh` phase 1 |
| Shared storage became writable | `___` | `orders-test.sh --dr`, uploads section |
| DR fleet scaled to production capacity | `___` | `health-check.sh --dr-only` |
| DR region accepting writes | `___` | `orders-test.sh --dr` |
| Data loss within target | `___` | Orders lost, section 4b |
| Alarms fired as expected | `___` | `aws cloudwatch describe-alarms --state-value ALARM` |
| SNS email received | `___` | Inbox |

Screenshots belong in [`docs/screenshots/`](../screenshots/).

---

## 9. Conclusion

Write this after the drill, from what was measured.

State plainly:

- Whether the RTO target was met, and where the time went
- Whether the RPO target was met, in both seconds and rows
- What needed manual intervention that the design assumed would not
- What did not work, and whether it would have been caught by monitoring

**Do not present architecture as a result.** A design that is capable of
a 30 minute RTO is not the same as a design that achieved one. The
numbers in sections 3 and 4 are the result; everything else is the
method.

If a drill was not run, say so and leave the tables empty rather than
filling them with the targets.
