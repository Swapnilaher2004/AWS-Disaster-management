
# ShopEase Disaster Recovery Failover Report

## 1. Overview

This document records the results of a controlled disaster recovery exercise for ShopEase.

Primary Region: ap-south-1 (Mumbai)  
DR Region: ap-south-2 (Hyderabad)

The application represents a simulated e-commerce workload.

## 2. Failover Scenario

Scenario: Primary-region application service interruption.

Expected recovery approach:

1. Confirm the primary application is unavailable.
2. Confirm the DR database replica is available.
3. Promote the DR database replica.
4. Activate DR application capacity.
5. Configure the DR application to use the promoted database.
6. Confirm DR EFS is writable and application data is accessible.
7. Test the DR application through its AWS-generated ALB DNS name.

## 3. Execution Record

| Step | Description | Status | Timestamp |
|---|---|---|---|
| 1 | Primary outage simulated | TBD | TBD |
| 2 | DR database checked | TBD | TBD |
| 3 | DR database promoted | TBD | TBD |
| 4 | DR application capacity activated | TBD | TBD |
| 5 | DR application configuration updated | TBD | TBD |
| 6 | DR application health confirmed | TBD | TBD |

## 4. Recovery Endpoints

Primary ALB DNS: TBD  
DR ALB DNS: TBD

## 5. Recovery Metrics

Actual RTO: TBD  
Actual RPO: TBD

## 6. Evidence

Add screenshots of:

- Primary and DR AWS infrastructure
- RDS primary and replica status
- RDS promotion
- DR Auto Scaling Group
- DR ALB target health
- Successful DR application response
- S3 and EFS replication status

## 7. Issues and Observations

Record any failures, configuration changes, replication delays, or manual intervention required during the exercise.

## 8. Conclusion

The exercise results should describe what was actually tested, what recovered successfully, and what still requires manual intervention.

Do not claim a successful production failover unless the complete application and data recovery process has been demonstrated.
