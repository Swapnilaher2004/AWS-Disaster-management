# ShopEase disaster recovery failover report

## 1. Overview

A record of a controlled disaster recovery exercise for ShopEase.

| | |
| --- | --- |
| Primary region | `ap-south-1` (Mumbai) |
| DR region | `ap-south-2` (Hyderabad) |
| Strategy | Pilot light |
| Workload | Simulated e-commerce application from a cloud engineering case study. No real users or traffic. |
| Date | `___` |
| Run by | `___` |

This is the narrative record. The measured numbers go in
[`rto-rpo-results.md`](rto-rpo-results.md), and `failover.sh` writes its
own timestamped report alongside this file.

---

## 2. Scenario

**Scenario:** the primary region becomes unavailable. Mumbai stops
serving and cannot be recovered in place.

### How it is simulated

A real regional outage cannot be arranged, so pick one and record which:

| Method | Simulates | How |
| --- | --- | --- |
| Scale the primary fleet to zero | Total application failure in Mumbai | `aws autoscaling update-auto-scaling-group --auto-scaling-group-name <asg> --min-size 0 --desired-capacity 0 --region ap-south-1` |
| Block the ALB security group | Network-level unreachability | Remove the 0.0.0.0/0 ingress rules on ports 80 and 443 |
| Stop the primary database | Data tier failure | `aws rds stop-db-instance` — note this does not work on a Multi-AZ instance |
| Do nothing | A planned exercise with the primary still up | `failover.sh` records `Primary reachable at T0 = true` |

The first is closest to a regional failure from the application's point
of view, and is the one `failover.sh` is written to expect.

**Method used in this exercise:** `___`

### Expected recovery sequence

1. Confirm the primary region is genuinely unreachable, not merely slow.
2. Record T0. This is where the RTO measurement starts.
3. Capture replica lag and the highest order ID in both regions, **before
   promoting anything**. After promotion these numbers cannot be
   recovered.
4. Promote the DR read replica. One-way.
5. Delete the EFS replication configuration, which makes the destination
   file system writable.
6. Point the DR fleet at the promoted database and refresh it.
7. Scale the DR fleet to production capacity.
8. Wait for the DR region to accept **writes**, not merely to answer.
9. Flip `/shopease/active-region` in Parameter Store.
10. Verify through the DR load balancer's AWS-generated DNS name.

Steps 3 to 9 are what `scripts/disaster-recovery/failover.sh` performs.
Steps 1, 2 and 10 are the operator's.

---

## 3. Execution record

| Step | Description | Status | Timestamp (UTC) |
| --- | --- | --- | --- |
| 0 | Pre-drill health check passed | `___` | `___` |
| 0 | Replication verified end to end | `___` | `___` |
| 1 | Primary outage confirmed or simulated | `___` | `___` |
| 2 | T0 recorded, failover started | `___` | `___` |
| 3 | Pre-failover state captured (lag, order IDs) | `___` | `___` |
| 4 | DR read replica promoted | `___` | `___` |
| 5 | EFS replication configuration deleted | `___` | `___` |
| 6 | DR fleet pointed at the promoted database | `___` | `___` |
| 7 | DR fleet scaled out | `___` | `___` |
| 8 | DR region accepting writes | `___` | `___` |
| 9 | `/shopease/active-region` set to `ap-south-2` | `___` | `___` |
| 10 | Verified through the DR endpoint | `___` | `___` |

`failover.sh` prints a timestamped line for each of its phases and
repeats them in its report, so this table can be filled in from the
script's output rather than from a stopwatch.

---

## 4. Recovery endpoints

| | |
| --- | --- |
| Primary ALB DNS | `___` |
| DR ALB DNS | `___` |
| Promoted database endpoint | `___` |

There is **no custom domain** in this design, so traffic is verified
through the load balancer's AWS-generated DNS name. Detection is still
external: Route 53 health checks probe both regions from outside AWS and
need no domain. What a domain would add is automatic client redirection;
everything upstream of that — detection, promotion, scaling,
verification — is identical, and that is where the RTO is spent. See
[the architecture notes](../architecture/architecture.md#no-domain-and-what-that-costs).

---

## 5. Recovery metrics

| Measure | Target | Measured |
| --- | --- | --- |
| RTO | 30 minutes | `___` |
| RPO, in seconds | 300 seconds | `___` |
| RPO, in rows | — | `___` orders lost |

Full breakdown in [`rto-rpo-results.md`](rto-rpo-results.md).

---

## 6. Evidence

Screenshots go in [`docs/screenshots/`](../screenshots/). Worth
capturing, in roughly this order:

- The CloudWatch dashboard before the drill, both regions healthy
- `shopease-primary-region-unhealthy` in ALARM, and the SNS email
- RDS console showing the replica and its lag, **before** promotion
- The same instance after promotion, now standalone
- The DR Auto Scaling group growing from 1 to production capacity
- DR target group health, all targets healthy
- The application responding on the DR endpoint, with `/api/info`
  showing `"region": "ap-south-2"` and `"acceptsWrites": true`
- An order placed successfully against the DR region
- An upload written successfully to the now-writable EFS
- S3 replication metrics or object counts in both regions
- `failover.sh` output showing the measured RTO and RPO

The `/api/info` screenshot is the one worth having. It shows the
application itself reporting which region it is in and that it can
write — the application's own account of the failover, not an inference
from the console.

---

## 7. Issues and observations

Record what actually happened, including the parts that went badly.
Specifically worth noting:

- Any step that needed manual intervention the design assumed would not
- Replication delays larger than expected
- Alarms that did not fire, or fired late
- Alarms that fired and should not have
- Anything about the scripts that was wrong or unclear in the moment
- How long detection actually took, as distinct from recovery

`___`

---

## 8. Post-drill state

After a successful failover the system is **not** back to normal. It is
running on a promoted standalone database in Hyderabad with no replica
and therefore **no disaster recovery coverage at all**.

| | |
| --- | --- |
| Active region | `___` |
| DR coverage | None until failback completes |
| Promoted database has a replica | No |
| Mumbai database state | `___` |

Decide and record which:

- [ ] Fail back to Mumbai (`scripts/disaster-recovery/failback.sh`)
- [ ] Stay in Hyderabad and build a new replica in Mumbai
- [ ] Tear the whole thing down (`scripts/cleanup/cleanup.sh`)

**Failback is not failover in reverse.** Failover promoted a replica that
already held the data. Failback has to move data that exists only in
Hyderabad back to a Mumbai database that does not have it, which means a
snapshot, a cross-region copy, a restore and a maintenance window with
writes stopped. `failback.sh --check` reports whether Mumbai is ready
and how many rows exist only in Hyderabad.

---

## 9. Conclusion

Describe what was actually tested, what recovered, and what still needs
a human.

**Do not claim a successful production failover unless the complete
application and data recovery path was demonstrated**, including writes
accepted in the DR region and the data loss measured rather than assumed.
A failover that served read traffic is a partial result and should be
reported as one.

`___`
