# Automating Hot-to-Cold Storage Tiering with ClickHouse on Oracle Kubernetes Engine

What if your analytical database could automatically move historical data to Object Storage while keeping recent data on Block Volume, without changing how applications query it?

As telemetry and analytical datasets grow, managing data placement becomes increasingly important for storage capacity, retention, and operational efficiency.

In our previous article, *Deploying ClickHouse on Oracle Kubernetes Engine with OCI Block Volume and Object Storage*, we demonstrated how ClickHouse integrates with both Oracle Cloud Infrastructure (OCI) storage services using independent storage policies.

In this tutorial, we extend that architecture using a combined storage policy and native Time to Live (TTL) rules. ClickHouse initially writes telemetry to OCI Block Volume and automatically moves eligible data parts to OCI Object Storage.

Using 60,000 synthetic telemetry records, we demonstrate automatic data movement, SQL queries across both storage tiers, and data integrity verification.

## 1. Solution Architecture

The architecture consists of three independent ClickHouse shards, each with one replica, running across three worker nodes in an Enhanced Oracle Kubernetes Engine (OKE) cluster.

The Altinity ClickHouse Operator manages the deployment. Each ClickHouse pod uses a dedicated 50 GiB OCI Block Volume and accesses a shared private OCI Object Storage bucket.

**[Insert part2-storage-architecture.webp]**

*Figure 1. ClickHouse on Enhanced OKE with dedicated Block Volumes and shared OCI Object Storage, using a combined hot-to-cold storage policy.*

A single MergeTree table, `demo.telemetry`, uses the combined storage policy on each shard.

| Storage tier | ClickHouse disk | Storage service |
|---|---|---|
| Hot | `hot` | OCI Block Volume |
| Cold | `oci_object_storage` | OCI Object Storage |

Local metadata for object-backed data remains on each pod's persistent Block Volume. The cold tier uses OCI Object Storage Standard tier, keeping historical data online and queryable.

## 2. Prerequisites

- An existing OKE cluster with three schedulable AMD64 workers and OCI Block Volume CSI driver support.
- Sufficient quota and attachment capacity for three 50 GiB Block Volumes.
- A private Standard-tier OCI Object Storage bucket and Customer Secret Keys with the required object access permissions.
- OCI Cloud Shell with OCI CLI, kubectl, Git, and the dependencies documented in the repository README.
- Appropriate OCI IAM and Kubernetes RBAC permissions for deployment, storage provisioning, resource inspection, and pod port-forwarding.
- Network connectivity to container image registries, the Kubernetes API, GitHub, and the regional Object Storage endpoint.

### Tested environment

| Component | Configuration |
|---|---|
| OKE cluster | Enhanced OKE |
| Kubernetes | v1.36.4 |
| Workers | 3 × VM.Standard.E5.Flex |
| Worker resources | 1 OCPU and 16 GiB RAM each |
| ClickHouse Server | 25.8.33.6 |
| Altinity ClickHouse Operator | 0.26.3 |
| Namespace | `clickhouse-tiering` |
| Persistent storage | 3 × 50 GiB OCI Block Volumes |

## 3. Obtain the Deployment Repository

The accompanying `clickhouse-oke-hot-cold-tiering` repository contains the Kubernetes manifests, storage configuration, telemetry SQL, deployment scripts, and lifecycle validation scripts.

Clone the complete repository:

```bash
git clone https://github.com/Payalsharma2512/clickhouse-oke-hot-cold-tiering.git

cd clickhouse-oke-hot-cold-tiering
```

Run subsequent Bash commands from the repository root in OCI Cloud Shell, with `kubectl` configured to access the target OKE cluster.

## 4. Configure OCI Object Storage

Create a private OCI Object Storage bucket using the Standard storage tier.

Generate OCI Customer Secret Keys for an identity with permission to list, read, create, overwrite, and delete objects.

Create a private configuration file:

```bash
umask 077

export OBJECT_STORAGE_ENV_FILE="$(mktemp)"

cp oci/object-storage.env.example "$OBJECT_STORAGE_ENV_FILE"

vi "$OBJECT_STORAGE_ENV_FILE"
```

Configure the following values:

```text
OBJECT_STORAGE_ENDPOINT=https://<object-namespace>.compat.objectstorage.<region>.oraclecloud.com/<private-bucket>/clickhouse-tiering/
OBJECT_STORAGE_REGION=<region>
OBJECT_STORAGE_ACCESS_KEY=<access-key>
OBJECT_STORAGE_SECRET_KEY=<secret-key>
```

Use an unused, dedicated Object Storage prefix and exclude active ClickHouse-managed objects from expiration and archival rules.

The deployment passes the Object Storage credentials to ClickHouse through a Kubernetes Secret. Restrict access to Secrets and pod port-forwarding, and keep credential files out of source control.

## 5. Deploy ClickHouse on OKE

Run the deployment script:

```bash
bash scripts/deploy.sh
```

The deployment configures ClickHouse using the Altinity ClickHouse Operator and provisions three dedicated 50 GiB OCI Block Volumes.

Verify the deployment:

```bash
kubectl get pods -n clickhouse-tiering

kubectl get pvc -n clickhouse-tiering
```

Confirm that all three ClickHouse instances are Ready and their persistent volume claims are Bound.

**[Insert deployment health screenshot]**

*Figure 2. Three ClickHouse shards running on separate OKE workers with dedicated persistent storage.*

## 6. Configure the Hot-to-Cold Storage Policy

The `hot_cold_policy` configuration in `k8s/clickhouse.yaml` combines the Block Volume-backed `hot` disk and the Object Storage-backed `oci_object_storage` disk.

```xml
<hot_cold_policy>
  <volumes>
    <hot>
      <disk>hot</disk>
    </hot>
    <cold>
      <disk>oci_object_storage</disk>
      <perform_ttl_move_on_insert>0</perform_ttl_move_on_insert>
    </cold>
  </volumes>
  <move_factor>0</move_factor>
</hot_cold_policy>
```

The hot volume is listed first, allowing new data parts to be written to OCI Block Volume.

Two settings control movement behavior in this demonstration:

- `move_factor=0`: Disables movement triggered by low free space.
- `perform_ttl_move_on_insert=0`: Defers TTL-based movement to background processing rather than writing eligible data directly to the cold volume during insertion.

These settings allow us to observe the initial hot-storage placement and subsequent automatic movement to Object Storage.

**[Insert combined storage policy screenshot]**

*Figure 3. The combined ClickHouse storage policy defines the hot and cold storage volumes.*

## 7. Create the Telemetry Table

The workload creates the following MergeTree table on each ClickHouse shard:

```sql
CREATE DATABASE IF NOT EXISTS demo;

CREATE TABLE IF NOT EXISTS demo.telemetry
(
    run_id UInt64,
    cohort UInt8,
    event_time DateTime('UTC'),
    event_id UInt64,
    service_name LowCardinality(String),
    host_id String,
    metric_name LowCardinality(String),
    metric_value Float64,
    severity LowCardinality(String),
    payload String
)
ENGINE = MergeTree
PARTITION BY run_id * 2 + cohort
ORDER BY (service_name, event_time, event_id)
TTL event_time + INTERVAL 5 MINUTE TO VOLUME 'cold'
SETTINGS storage_policy = 'hot_cold_policy';
```

The TTL expression makes data parts eligible for movement once all rows in a part reach five minutes of age. ClickHouse performs the movement asynchronously in the background.

The partition key separates each demonstration run and telemetry batch, allowing older and newer data parts to age independently.

The five-minute TTL makes automatic movement observable within a single session. Production TTL intervals and partitioning strategies should reflect workload requirements.

**[Insert part2-data-lifecycle.webp]**

*Figure 4. Automatic TTL-based movement from OCI Block Volume to OCI Object Storage while maintaining SQL access through the same ClickHouse table.*

## 8. Ingest Telemetry and Observe Automatic Movement

Run the lifecycle demonstration from OCI Cloud Shell:

```bash
set -o pipefail

export LOG="$HOME/tiering-demo.log"

bash scripts/demo.sh | tee "$LOG"
```

The script creates the telemetry table if required, assigns a unique run ID, inserts synthetic telemetry, and observes automatic storage movement.

The following SQL statements explain the operations executed by the script. They do not need to be executed separately.

### Insert synthetic telemetry

The workload uses the following parameterized SQL statement from `sql/insert.sql`:

```sql
INSERT INTO demo.telemetry
SELECT
    {run:UInt64},
    {cohort:UInt8},
    now(),
    {shard:UInt64} * 1000000
        + {cohort:UInt64} * 100000
        + number AS id,
    ['api-gateway',
     'payment-service',
     'checkout-service',
     'inventory-service',
     'frontend'][1 + number % 5],
    concat(
        'host-',
        toString({shard:UInt64}),
        '-',
        toString(number % 16)
    ),
    ['request_latency_ms',
     'cpu_utilization_pct',
     'memory_utilization_pct',
     'request_count'][1 + number % 4],
    multiIf(
        number % 4 = 0, (number % 220) + 0.5,
        number % 4 = 3, (number % 300) + 1.,
        (number % 100) + 0.
    ),
    if(number % 23 = 0, 'warn', 'info'),
    concat(
        'synthetic-event-',
        toString(id),
        '-',
        repeat('telemetry', 8)
    )
FROM numbers(10000);
```

The first batch inserts 10,000 records per shard, producing 30,000 rows across the three ClickHouse instances.

The script binds the run ID, shard number, and cohort parameters for each insertion. The historical batch uses `cohort=1`, and the recent batch uses `cohort=0`.

### Verify storage placement

ClickHouse exposes the physical location of active MergeTree data parts through `system.parts`.

```sql
SELECT
    disk_name,
    sum(rows) AS rows
FROM system.parts
WHERE database = 'demo'
  AND table = 'telemetry'
  AND active
  AND partition_id = {partition:String}
GROUP BY disk_name;
```

The script derives the partition identifier from `run_id * 2 + cohort`.

At ingestion, all 30,000 rows reside on the `hot` disk. The script polls storage placement until ClickHouse automatically moves the historical parts to `oci_object_storage`.

Movement events are verified through `system.part_log`:

```sql
SELECT
    event_time,
    part_name,
    disk_name,
    rows
FROM system.part_log
WHERE database = 'demo'
  AND table = 'telemetry'
  AND partition_id = {partition:String}
  AND event_type = 'MovePart'
ORDER BY event_time DESC
LIMIT 3;
```

**[Insert automatic movement screenshot]**

*Figure 5. Recorded ClickHouse movement events confirm automatic migration of historical telemetry from OCI Block Volume to OCI Object Storage.*

## 9. Verify Both Storage Tiers

After the historical batch moves to Object Storage, the script inserts another 10,000 recent records on each shard into the same `demo.telemetry` table.

The observed storage placement is:

| Shard | Recent rows on Block Volume | Historical rows on Object Storage |
|---|---:|---:|
| Shard 1 | 10,000 | 10,000 |
| Shard 2 | 10,000 | 10,000 |
| Shard 3 | 10,000 | 10,000 |
| **Total** | **30,000** | **30,000** |

**[Insert mixed-tier placement screenshot]**

*Figure 6. Recent and historical parts of the same ClickHouse table reside on different storage tiers.*

The recent batch is subject to the same five-minute TTL and becomes eligible for movement later. The mixed-tier result captures the observed state after the second insertion.

You can view the objects created by ClickHouse in the OCI Console under the configured Object Storage bucket prefix.

**[Insert OCI Object Storage screenshot]**

*Figure 7. ClickHouse-managed objects in OCI Object Storage.*

## 10. Query Recent and Historical Telemetry

Applications continue querying `demo.telemetry` without specifying the underlying storage destination.

The workload executes the following query for each cohort on each shard:

```sql
SELECT
    event_time,
    event_id,
    service_name,
    host_id,
    metric_name,
    metric_value,
    severity
FROM demo.telemetry
WHERE run_id = {run:UInt64}
  AND cohort = {cohort:UInt8}
ORDER BY event_id
LIMIT 2;
```

The following records were returned from shard 1:

| Field | Historical telemetry | Recent telemetry |
|---|---|---|
| Event time (UTC) | 2026-11-27 00:20:05 | 2026-11-27 00:25:47 |
| Event ID | 1100000 | 1000000 |
| Service | api-gateway | api-gateway |
| Host | host-1-0 | host-1-0 |
| Metric | request_latency_ms | request_latency_ms |
| Value | 0.5 | 0.5 |
| Severity | warn | warn |

**[Insert telemetry records screenshot]**

*Figure 8. SQL queries return individual telemetry records from both storage tiers.*

### Aggregate telemetry

The workload also executes service-level and metric-level aggregations:

```sql
SELECT
    service_name,
    count() AS n
FROM demo.telemetry
WHERE run_id = {run:UInt64}
GROUP BY service_name;
```

```sql
SELECT
    metric_name,
    count() AS n
FROM demo.telemetry
WHERE run_id = {run:UInt64}
GROUP BY metric_name;
```

The client aggregates results across the three independent shards. Each of the five services returned 12,000 rows, and each of the four metric types returned 15,000 rows, accounting for the same 60,000 telemetry records.

## 11. Verify Data Integrity

The workload executes the following query against the historical batch before and after automatic movement:

```sql
SELECT
    count() AS rows,
    uniqExact(event_id) AS ids,
    countIf(length(payload) > 0) AS payloads,
    sum(cityHash64(tuple(*))) AS checksum
FROM demo.telemetry
WHERE run_id = {run:UInt64}
  AND cohort = {cohort:UInt8};
```

The validation compares row counts, distinct event identifiers, nonempty payload counts, and checksums.

| Shard | Historical rows | Checksum on Block Volume | Checksum on Object Storage |
|---|---:|---:|---:|
| Shard 1 | 10,000 | 8777004512808054402 | 8777004512808054402 |
| Shard 2 | 10,000 | 7129495065173628694 | 7129495065173628694 |
| Shard 3 | 10,000 | 3202747454594178514 | 3202747454594178514 |

All three historical checksums matched. Each shard also retained 10,000 distinct historical event IDs and 10,000 nonempty historical payloads.

**[Insert final validation screenshot]**

*Figure 9. End-to-end validation confirms successful data movement, query results, and historical data integrity.*

### Read-only validation

To inspect a completed run without inserting additional data, provide the run ID printed during execution:

```bash
read -rp 'Completed run ID: ' RUN_ID

bash scripts/demo.sh --read-only --run-id "$RUN_ID"
```

The read-only inspection reports the current storage placement and validates the existing telemetry records.

## 12. Results and Conclusion

| Validation | Observed result |
|---|---|
| Initial ingestion onto Block Volume | 30,000 rows |
| Automatic TTL-based movement to Object Storage | 30,000 rows |
| Recent rows on Block Volume during observation | 30,000 |
| Total telemetry rows queried | 60,000 |
| Historical data integrity | All three shard checksums matched |
| End-to-end Cloud Shell validation | Passed |
| Read-only inspection | Passed |

ClickHouse on OKE can automatically manage data placement between OCI Block Volume and OCI Object Storage using native storage policies and TTL rules.

For analytical and observability workloads, this architecture provides a foundation for automated historical data management, flexible retention strategies, and potential optimization of Block Volume capacity while maintaining a consistent SQL interface.

Production storage sizing should account for ingestion rates, query patterns, background processing, local metadata, and Object Storage operations.

## 13. Cleanup

Cleanup is destructive. Before removing the deployment, back up persistent ClickHouse data, local Object Storage metadata, and associated objects as required.

Deleting PersistentVolumeClaims can delete their backing OCI Block Volumes. Removing local metadata can make the corresponding object-backed data unusable.

Follow the cleanup instructions in the accompanying repository README to remove the dedicated resources while preserving shared infrastructure.

The teardown procedure has not been exercised on this environment.

## References

### Oracle Cloud Infrastructure

Oracle Kubernetes Engine (OKE)

https://docs.oracle.com/en-us/iaas/Content/ContEng/Concepts/contengoverview.htm

OCI Persistent Storage for OKE

https://docs.oracle.com/en-us/iaas/Content/ContEng/Tasks/contengcreatingpersistentvolumeclaim.htm

OCI Block Volume CSI Provisioning

https://docs.oracle.com/en-us/iaas/Content/ContEng/Tasks/contengcreatingpersistentvolumeclaim_topic-Provisioning_PVCs_on_BV.htm

OCI Object Storage Amazon S3 Compatibility API

https://docs.oracle.com/en-us/iaas/Content/Object/Tasks/s3compatibleapi.htm

Managing Customer Secret Keys

https://docs.oracle.com/en-us/iaas/Content/Identity/access/working-with-customer-secret-keys.htm

### ClickHouse and Altinity

Altinity ClickHouse Operator

https://github.com/Altinity/clickhouse-operator

ClickHouse MergeTree Storage Policies and TTL

https://clickhouse.com/docs/reference/engines/table-engines/mergetree-family/mergetree

ClickHouse Storage Configuration

https://clickhouse.com/docs/operations/storing-data

ClickHouse system.parts

https://clickhouse.com/docs/reference/system-tables/parts

ClickHouse system.part_log

https://clickhouse.com/docs/reference/system-tables/part_log

### Related Implementation

ClickHouse on OKE with OCI Block Volume and Object Storage

https://github.com/Payalsharma2512/clickhouse-oke-object-storage