
# ShopEase Disaster Recovery — RTO and RPO Results

## 1. Project Information

Project: ShopEase  
Architecture: Multi-Region Pilot-Light Disaster Recovery  
Primary Region: Mumbai (ap-south-1)  
DR Region: Hyderabad (ap-south-2)  
Environment: Simulated e-commerce workload

## 2. RTO — Recovery Time Objective

RTO is the maximum acceptable time required to restore application service after a failure.

Record the following during a controlled DR exercise:

| Activity | Start Time | End Time | Duration |
|---|---|---|---|
| DR activation started | TBD | TBD | TBD |
| DR database promotion | TBD | TBD | TBD |
| DR application capacity activated | TBD | TBD | TBD |
| Application health confirmed | TBD | TBD | TBD |

Actual RTO: TBD

Calculation:

RTO = Time when DR application becomes operational
      - Time when the DR exercise begins

## 3. RPO — Recovery Point Objective

RPO is the maximum acceptable amount of data loss measured in time.

Record the latest successful data update in the primary region and the latest corresponding update available in the DR region.

| Replication Component | Primary Update Time | DR Available Time | Replication Delay |
|---|---|---|---|
| S3 | TBD | TBD | TBD |
| EFS | TBD | TBD | TBD |
| RDS | TBD | TBD | TBD |

Actual observed RPO: TBD

Calculation:

RPO = Time of last successful primary write
      - Time of latest corresponding write available in DR

## 4. Test Environment

- Primary application endpoint: TBD
- DR application endpoint: TBD
- Primary database identifier: TBD
- DR database identifier: TBD
- Test date and time: TBD

## 5. Test Results

| Test | Result | Evidence |
|---|---|---|
| Primary application health | TBD | Screenshot |
| DR application health | TBD | Screenshot |
| RDS replica status | TBD | Screenshot |
| RDS promotion | TBD | Screenshot |
| S3 replication | TBD | Screenshot |
| EFS replication | TBD | Screenshot |
| DR application connectivity | TBD | Screenshot |

## 6. Conclusion

The ShopEase DR architecture is designed to maintain a recoverable copy of application infrastructure and data in a second AWS region.

Actual recovery time and data recovery point must be measured through controlled tests. They must not be presented as guaranteed values based only on architecture configuration.
