# Deploying ClickHouse on Oracle Kubernetes Engine with OCI Block Volume, Object Storage, and Automated Storage Tiering

By Payal Sharma

ClickHouse is an open-source, column-oriented database designed for high-performance analytical workloads. Its MergeTree storage engine supports configurable storage policies, allowing administrators to control where data resides based on workload requirements.

For an observability workload, today’s telemetry might serve a live dashboard while months of history support incident investigations. On OCI, you can select a destination for an entire table or let ClickHouse move older parts while analysts keep using the same SQL.

| Scenario | Storage strategy | Example |
|---|---|---|
| 1 | OCI Block Volume-backed table | Keep event data on a dedicated persistent volume. |
| 2 | OCI Object Storage-backed table | Write event data directly to a private Standard-tier bucket. |
| 3 | Automatic hot-to-cold storage tiering | Ingest telemetry on Block Volume and move older parts to Object Storage while retaining SQL access. |

## 1. Solution Architecture

Scenarios 1 and 2 share one Oracle Kubernetes Engine (OKE) deployment. In that deployment, selecting a table selects a storage destination. Scenario 3 uses a separate OKE environment. There, each shard has one telemetry table, and a time-to-live (TTL) rule selects when its data parts become eligible for a move.

![ClickHouse on Oracle Kubernetes Engine: Three Storage Strategies](diagrams/architecture.png)

*Figure 1. Two OKE deployments share the three-shard topology. One uses independent table policies. The other uses a movement TTL within each shard’s telemetry table.*

Both implementations use Altinity ClickHouse Operator 0.26.3 and ClickHouse Server 25.8.33.6. The operator reconciles a ClickHouseInstallation with the following layout. Required pod anti-affinity places the three shards on separate workers.

```yaml
clusters:
  - name: demo
    layout:
      shardsCount: 3
      replicasCount: 1
```

Each shard mounts a dedicated 50 GiB OCI Block Volume at `/var/lib/clickhouse/hot` and accesses its installation’s private Standard-tier bucket through the OCI S3-compatible API. The block volume holds hot parts and persistent local metadata for the object disk. Recovery of object-backed data requires the corresponding objects **and** the local metadata. The workloads query each independent shard and sum results on the client. There is one replica per shard and no Distributed table.

## 2. Prerequisites and Tested Environments

Use OCI Cloud Shell with Bash 4+, OCI CLI, kubectl, Git, jq, curl, awk, sha256sum and standard Linux utilities. The tiering client also requires Python 3.8+. Use the target cluster’s **Access cluster** instructions to generate its kubeconfig. Cloud Shell needs network access to the Kubernetes API, including private endpoint access where applicable. Workers need DNS and routes to the container registries and regional Object Storage endpoint. The installer needs GitHub access for the pinned operator bundle.

- **Compute and storage.** Provide three schedulable AMD64 workers, the OCI Block Volume CSI driver on each worker, and quota and attachment capacity for three billable 50 GiB volumes per installation.
- **OCI IAM.** Allow cluster access, volume provisioning and attachment, and bucket creation if needed. The tiering CLI identity must also be able to read the cluster and bucket and list objects.
- **Kubernetes RBAC.** The installer needs namespace, Secret, ConfigMap, StorageClass and ClickHouseInstallation permissions, plus operator CRD and RBAC installation privileges. Allow reads on nodes, CSINodes, pods, deployments, PVCs and PVs. The database access path differs by implementation.

| Setting | Scenarios 1 and 2 | Scenario 3 |
|---|---|---|
| OKE target | Kubernetes v1.36.4 tested. Install mode requires an unused namespace and StorageClass, with no existing Altinity operator or CRDs. | The scripts require the active Enhanced cluster `clickhouse-tiering-oke` at v1.36.4. The Ashburn deployment used three private VM.Standard.E5.Flex managed workers, each with 1 OCPU and 16 GiB. Use a clean cluster. |
| Namespace / StorageClass | `clickhouse-clean` / `oci-bv-clickhouse-clean` | `clickhouse-tiering` / `oci-bv-clickhouse-tiering` |
| Bucket scope / prefix | Dedicated unused `clickhouse-clean/` prefix | Private Standard bucket in the cluster compartment, unused `clickhouse-tiering/` prefix |
| SQL access | `pods/exec` and the in-container client | `pods/portforward` and loopback HTTP on each pod |

These target and naming checks belong to the respective implementations. Some existing Cloud Shell captures show the populated `clickhouse-demo` namespace. Use `clickhouse-clean` for the independent-policy installation below.

## 3. Obtain the Deployment Repository

Clone the public repository once in OCI Cloud Shell.

```bash
git clone https://github.com/Payalsharma2512/clickhouse-oke-object-storage.git
cd clickhouse-oke-object-storage
```

From the clone root, choose one directory for this session.

| To deploy | Run |
|---|---|
| Scenarios 1 and 2 | `cd independent-storage` |
| Scenario 3 | `cd automated-tiering` |

Keep that directory as the working directory for its setup, deployment and validation commands.

Verify the active context, API connectivity and worker CSI drivers before creating resources.

```bash
kubectl config current-context
kubectl --request-timeout=45s get --raw=/version
kubectl get nodes
kubectl get csinodes -o 'custom-columns=NODE:.metadata.name,DRIVERS:.spec.drivers[*].name'
```

## 4. Configure OCI Object Storage

In **Storage → Buckets**, select the installation’s region and compartment. Create a private bucket with Standard as the default storage tier. Exclude active ClickHouse objects from archival and expiration rules. ClickHouse manages files belonging to data parts, so an object count is not a row count.

Under **My Profile → Customer secret keys**, generate a key or use an approved existing pair. Save the secret when generated and obtain the matching access key. Grant the identity permission to list, read, create, overwrite and delete objects in the dedicated location. Merges and table drops can require deletes.

Create the private input file in the chosen implementation directory. For Scenarios 1 and 2 use:

```bash
umask 077
OBJECT_STORAGE_ENV_FILE=$(mktemp "${TMPDIR:-/tmp}/clickhouse-clean.XXXXXXXX.env")
export OBJECT_STORAGE_ENV_FILE
cp oci/object-storage.env.example "$OBJECT_STORAGE_ENV_FILE"
vi "$OBJECT_STORAGE_ENV_FILE"
```

For Scenario 3 use:

```bash
umask 077
export OBJECT_STORAGE_ENV_FILE="$(mktemp)"
cp oci/object-storage.env.example "$OBJECT_STORAGE_ENV_FILE"
vi "$OBJECT_STORAGE_ENV_FILE"
```

Enter these four values in the file, substituting the namespace, region, bucket and exact prefix from the environment table. Use exactly one trailing slash. The endpoint ends in `/<bucket>/clickhouse-clean/` or `/<bucket>/clickhouse-tiering/`.

```text
OBJECT_STORAGE_ENDPOINT=https://<object-namespace>.compat.objectstorage.<region>.oraclecloud.com/<bucket>/<installation-prefix>/
OBJECT_STORAGE_REGION=<region>
OBJECT_STORAGE_ACCESS_KEY=<customer-secret-key-access-key>
OBJECT_STORAGE_SECRET_KEY=<customer-secret-key-secret-key>
```

Both installers create the Kubernetes Secret `clickhouse-oci-object-storage`. The pod imports its values with `envFrom.secretRef`, and ClickHouse reads them through XML `from_env` attributes. Keep the input file private, out of source control and screenshots. Restrict access to the Secret and remove the private file when finished.

**Database access is separate from object authentication.** Both demos use an empty password for the ClickHouse `default` user. The independent-policy deployment allows `0.0.0.0/0` and `::/0`. Any client that can reach its internal ClusterIP service can connect. Use an isolated environment. The tiering deployment restricts that user to loopback. Grant pod port-forward permission only to trusted identities. Production deployments need authenticated users, restricted network access, appropriate TLS and credential rotation.

## 5. Deploy ClickHouse on OKE

The operator creates one pod and one persistent claim per shard. Choose the commands for your implementation and target context.

**Scenarios 1 and 2.** Plan renders local manifests. Check the namespace, StorageClass and pinned operator images before applying.

```bash
export DEMO_TARGET_FILE=/dev/null
export NAMESPACE=clickhouse-clean
export OPERATOR_MODE=install
bash scripts/deploy.sh plan
ls "build/$NAMESPACE"
grep -F docker.io/altinity/ "build/$NAMESPACE/clickhouse-operator.yaml"
export ALLOW_NEW_RESOURCES=yes

bash scripts/deploy.sh apply
```

**Scenario 3.** From the tiering directory with the dedicated cluster kubeconfig and input file:

```bash
bash scripts/deploy.sh
kubectl get pods -n clickhouse-tiering
kubectl get pvc -n clickhouse-tiering
```

For either environment, confirm that the operator is ready, each shard runs on a different worker and three 50 GiB claims are bound. The following captures show the independent-policy deployment.

![The operator deployment is ready and both operator pod containers are running.](figures/image2.png)

*Figure 2. The operator deployment is ready and both operator pod containers are running.*

![Each ClickHouse pod runs on a distinct Ready worker.](figures/worker-placement.png)

*Figure 3. Each ClickHouse pod runs on a distinct Ready worker.*

![Three bound claims provide 50 GiB per shard.](figures/image3.png)

*Figure 4. Three bound claims provide 50 GiB per shard.*

![The OCI Console lists the three backing block volumes.](figures/figure-5-volumes.png)

*Figure 5. The OCI Console lists the three backing block volumes.*

## 6. Configure ClickHouse Storage

The independent-policy manifest defines the two disks once. Its storage configuration maps the hot path to the mounted volume and persists object metadata beside it. Each policy below has a single destination.

```xml
<clickhouse>
  <storage_configuration>
    <disks>
      <hot>
        <path>/var/lib/clickhouse/hot/data/</path>
        <keep_free_space_bytes>1073741824</keep_free_space_bytes>
      </hot>
      <oci_object_storage>
        <type>object_storage</type>
        <object_storage_type>s3</object_storage_type>
        <endpoint from_env="OBJECT_STORAGE_ENDPOINT"/>
        <access_key_id from_env="OBJECT_STORAGE_ACCESS_KEY"/>
        <secret_access_key from_env="OBJECT_STORAGE_SECRET_KEY"/>
        <region from_env="OBJECT_STORAGE_REGION"/>
        <metadata_type>local</metadata_type>
        <metadata_path>/var/lib/clickhouse/hot/oci-object-storage-metadata/</metadata_path>
        <skip_access_check>false</skip_access_check>
      </oci_object_storage>
    </disks>
    <policies>
      <hot_policy>
        <volumes>
          <hot>
            <disk>hot</disk>
          </hot>
        </volumes>
      </hot_policy>
      <oci_object_storage_policy>
        <volumes>
          <main>
            <disk>oci_object_storage</disk>
          </main>
        </volumes>
      </oci_object_storage_policy>
    </policies>
  </storage_configuration>
</clickhouse>
```

| Policy | Purpose | Implementation |
|---|---|---|
| `hot_policy` | Write parts to `hot` on OCI Block Volume. | Independent storage |
| `oci_object_storage_policy` | Write parts to `oci_object_storage` using the OCI S3-compatible API. | Independent storage |
| `hot_cold_policy` | Combine both disks and move TTL-eligible parts to cold storage. | Automated tiering |

![Each independent policy selects one disk.](figures/image6.png)

*Figure 6. Each independent policy selects one disk.*

## 7. Scenario 1: ClickHouse Tables Backed by OCI Block Volume

**Load the two tables.** On a new disposable installation, the automated path below recreates the demo tables. The smoke step runs on one pod. The hot and object loaders populate all three. The SQL in Scenarios 1 and 2 shows the manual alternative. Choose one loading method to avoid replacing or duplicating data.

```bash
bash scripts/validate.sh smoke

BATCHES=2 ROWS_PER_BATCH=100000 \
  bash scripts/validate.sh hot

bash scripts/validate.sh object-storage
```

For manual loading, use the following client on each of the three pods in turn. Start with absent demo tables and execute both scenarios’ SQL independently on each pod.

```bash
POD=$(kubectl get pods -n "$NAMESPACE" \
  -l clickhouse.altinity.com/chi=oke-hot-object-demo \
  -o jsonpath='{.items[0].metadata.name}')
kubectl exec -it -n "$NAMESPACE" "$POD" -c clickhouse -- \
  clickhouse-client --max_threads 1 --max_insert_threads 1 \
  --max_block_size 8192 --max_insert_block_size 8192 --multiquery
```

Set `POD` to the next shard’s pod name before repeating. The two inserts use distinct event IDs and write 100,000 rows each.

```sql
CREATE DATABASE IF NOT EXISTS demo;

CREATE TABLE demo.events
(
    event_time DateTime,
    event_id UInt64,
    batch UInt32,
    payload String
)
ENGINE = MergeTree
PARTITION BY toYYYYMM(event_time)
ORDER BY (event_time, event_id)
SETTINGS storage_policy = 'hot_policy';

INSERT INTO demo.events
SELECT
    toDateTime('2026-01-01 00:00:00')
        + toIntervalSecond(number % 86400),
    number + (1 * 1000000000000),
    1,
    repeat(concat('batch-', toString(1), '-'), 16)
FROM numbers(100000);

INSERT INTO demo.events
SELECT
    toDateTime('2026-01-01 00:00:00')
        + toIntervalSecond(number % 86400),
    number + (2 * 1000000000000),
    2,
    repeat(concat('batch-', toString(2), '-'), 16)
FROM numbers(100000);
```

Compare the SQL row count with the sum of active-part rows on each shard. This read-only command also returns the disk name.

```bash
kubectl get pods -n "$NAMESPACE" -l clickhouse.altinity.com/chi=oke-hot-object-demo -o name |
  xargs -r -I POD kubectl exec -n "$NAMESPACE" POD -c clickhouse -- \
    clickhouse-client --readonly 2 --max_threads 1 --query "
SELECT hostName() AS pod,
       (SELECT count() FROM demo.events) AS queried_rows,
       disk_name,
       sum(rows) AS active_part_rows
FROM system.parts
WHERE database = 'demo' AND table = 'events' AND active
GROUP BY disk_name
ORDER BY disk_name
FORMAT PrettyCompact"
```

![Each shard returned 200,000 rows from demo.events and reported 200,000 active-part rows on hot.](figures/image7.png)

*Figure 7. Each shard returned 200,000 rows from demo.events and reported 200,000 active-part rows on hot.*

## 8. Scenario 2: ClickHouse Tables Backed by OCI Object Storage

In the same installation, `demo.object_storage_events` selects `oci_object_storage_policy`. Its only disk is `oci_object_storage`, so new data parts go directly to the bucket. The hot table and the object-backed table are independent. Loading either table leaves the other table’s data in place.

```sql
CREATE TABLE demo.object_storage_events
(
    event_time DateTime,
    event_id UInt64,
    payload String
)
ENGINE = MergeTree
PARTITION BY toYYYYMM(event_time)
ORDER BY (event_time, event_id)
SETTINGS storage_policy = 'oci_object_storage_policy';

INSERT INTO demo.object_storage_events
SELECT
    now(),
    number,
    repeat('object-storage-', 64)
FROM numbers(10000);
```

Check physical placement, then read the payload column from both tables.

```bash
kubectl get pods -n "$NAMESPACE" -l clickhouse.altinity.com/chi=oke-hot-object-demo -o name |
  xargs -r -I POD kubectl exec -n "$NAMESPACE" POD -c clickhouse -- \
    clickhouse-client --readonly 2 --max_threads 1 --query "
SELECT hostName() AS pod,
       (SELECT count() FROM demo.object_storage_events) AS queried_rows,
       disk_name,
       sum(rows) AS active_part_rows
FROM system.parts
WHERE database = 'demo' AND table = 'object_storage_events' AND active
GROUP BY disk_name
ORDER BY disk_name
FORMAT PrettyCompact"
```

![Each shard returned 10,000 object-backed rows and placed them on oci_object_storage.](figures/image8.png)

*Figure 8. Each shard returned 10,000 object-backed rows and placed them on oci_object_storage.*

![The OCI Console shows ClickHouse-managed prefixes under the installation’s private bucket prefix.](figures/figure-9-objects.png)

*Figure 9. The OCI Console shows ClickHouse-managed prefixes under the installation’s private bucket prefix.*

```bash
kubectl get pods -n "$NAMESPACE" -l clickhouse.altinity.com/chi=oke-hot-object-demo -o name |
  xargs -r -I POD kubectl exec -n "$NAMESPACE" POD -c clickhouse -- \
    clickhouse-client --readonly 2 --max_threads 1 --query "
SELECT hostName() AS pod, 'hot' AS storage,
       count() AS total_rows,
       countIf(length(payload) > 0) AS rows_with_payload
FROM demo.events
UNION ALL
SELECT hostName(), 'object', count(), countIf(length(payload) > 0)
FROM demo.object_storage_events
FORMAT PrettyCompact"
```

![Every hot and object-backed row returned a nonempty payload on each shard.](figures/image10.png)

*Figure 10. Every hot and object-backed row returned a nonempty payload on each shard.*

Run the repository’s read-only walkthrough after loading.

```bash
export NAMESPACE=clickhouse-clean
export DEMO_TARGET_FILE=/dev/null
bash scripts/demo.sh
```

![OCI Cloud Shell reports all nine checks passed for the independent-policy deployment.](figures/image11.png)

*Figure 11. OCI Cloud Shell reports all nine checks passed for the independent-policy deployment.*

## 9. Scenario 3: Automated Hot-to-Cold Storage Tiering

Use the separate tiering installation for this scenario. Each shard writes new telemetry to its local block volume. When every row in a part reaches the movement TTL, ClickHouse can move the part to Object Storage in the background. The table name and query stay the same.

The combined policy in `automated-tiering/k8s/clickhouse.yaml` defines the movement path.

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

The first volume, `hot`, receives new parts. On the cold volume, `perform_ttl_move_on_insert=0` defers movement of TTL-eligible inserts to background processing. Setting `move_factor=0` disables moves triggered by low free space. Provision sufficient hot capacity for ingestion and background work.

```text
Shard 1  ClickHouse 25.8.33.6 [{"volume_name": "hot", "disks": ["hot"], "move_factor": 0, "perform_ttl_move_on_insert": 1}, {"volume_name": "cold", "disks": ["oci_object_storage"], "move_factor": 0, "perform_ttl_move_on_insert": 0}]
```

*Figure 12. The recorded shard configuration lists hot first and disables TTL moves on insert for cold.*

**Define the table.** The partition expression gives each run and cohort its own partition. That keeps the two batches from merging into a single part while their timestamps age. The five-minute interval makes movement observable during the demonstration. A production partition key and TTL should reflect ingestion volume and retention requirements.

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

**Run the lifecycle once.** From the tiering directory, this command writes two cohorts per shard under a fresh run ID and records the observations. The SQL below is executed by the script.

```bash
set -o pipefail
export LOG="$HOME/tiering-demo.log"
bash scripts/demo.sh | tee "$LOG"
```

The loader binds the run ID, shard number and cohort to this insert. It writes the first 10,000 records on each shard with `cohort=1`. These records acquire their historical status as they age.

```sql
INSERT INTO demo.telemetry
SELECT
    {run:UInt64}, {cohort:UInt8}, now(),
    {shard:UInt64} * 1000000 + {cohort:UInt64} * 100000 + number AS id,
    ['api-gateway','payment-service','checkout-service','inventory-service','frontend'][1 + number % 5],
    concat('host-', toString({shard:UInt64}), '-', toString(number % 16)),
    ['request_latency_ms','cpu_utilization_pct','memory_utilization_pct','request_count'][1 + number % 4],
    multiIf(number % 4 = 0, (number % 220) + 0.5, number % 4 = 3, (number % 300) + 1., (number % 100) + 0.),
    if(number % 23 = 0, 'warn', 'info'),
    concat('synthetic-event-', toString(id), '-', repeat('telemetry', 8))
FROM numbers(10000);
```

**Observe the move.** The loader first records the historical checksum and confirms hot placement. It polls active parts for the historical partition, then reads `MovePart` events. The historical partition ID is `2 * run_id + 1`. Reaching five minutes makes a part eligible. Background scheduling determines its actual move time.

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

![Recorded Cloud Shell output shows hot ingestion followed by a MovePart event for 10,000 rows on each shard.](automated-tiering/screenshots/01-automatic-movement.png)

*Figure 13. Recorded Cloud Shell output shows hot ingestion followed by a MovePart event for 10,000 rows on each shard.*

**Read both tiers.** Only after historical placement and integrity checks pass does the loader call the same insert with `cohort=0`. The second batch lands on Block Volume. Its partition ID is `2 * run_id`. To inspect both placements on each shard, use the two partition IDs for the same run.

```sql
SELECT partition_id, disk_name, sum(rows) AS rows
FROM system.parts
WHERE database = 'demo' AND table = 'telemetry' AND active
  AND partition_id IN ({historical:String}, {recent:String})
GROUP BY partition_id, disk_name
ORDER BY partition_id DESC;
```

The resulting mixed placement is temporary because this batch has the same five-minute TTL.

![Recorded Cloud Shell output shows recent and historical parts of demo.telemetry on different disks during the observation window.](automated-tiering/screenshots/02-mixed-placement.png)

*Figure 14. Recorded Cloud Shell output shows recent and historical parts of demo.telemetry on different disks during the observation window.*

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

For Cloud Shell run `1795738805058066`, shard 1 returned these records. The columns are shard, cohort, UTC event time, event ID, service, host, metric, value and severity.

```text
1  historical batch  2026-11-27 00:20:05  1100000  api-gateway  host-1-0  request_latency_ms  0.5  warn
1  historical batch  2026-11-27 00:20:05  1100001  payment-service  host-1-1  cpu_utilization_pct  1  info
1  recent batch  2026-11-27 00:25:47  1000000  api-gateway  host-1-0  request_latency_ms  0.5  warn
1  recent batch  2026-11-27 00:25:47  1000001  payment-service  host-1-1  cpu_utilization_pct  1  info
```

*Figure 15. Shard 1 returns individual historical and recent telemetry records through the same SQL table.*

To aggregate across both cohorts, the client runs these queries per shard and sums each group across the three responses. Each of five services returned 12,000 rows, and each of four metric types returned 15,000 rows.

```sql
SELECT service_name, count() AS n
FROM demo.telemetry
WHERE run_id = {run:UInt64}
GROUP BY service_name;

SELECT metric_name, count() AS n
FROM demo.telemetry
WHERE run_id = {run:UInt64}
GROUP BY metric_name;
```

**Verify integrity.** Before and after movement, the client ran the following query for the historical cohort on each shard. All three returned 10,000 rows, 10,000 distinct IDs and 10,000 nonempty payloads.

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

| Shard | Checksum on Block Volume | Checksum after movement to Object Storage |
|---|---:|---:|
| 1 | 8777004512808054402 | 8777004512808054402 |
| 2 | 7129495065173628694 | 7129495065173628694 |
| 3 | 3202747454594178514 | 3202747454594178514 |

![Recorded Cloud Shell output shows client-summed query results and the final validation of row counts, placement, payloads and historical checksums.](automated-tiering/screenshots/03-validation.png)

*Figure 16. Recorded Cloud Shell output shows client-summed query results and the final validation of row counts, placement, payloads and historical checksums.*

OCI Cloud Shell completed the write demonstration and a separate read-only inspection of the same run. Inspect an existing run with its printed ID. Later inspection reports current placement, which can show both cohorts on the cold tier.

```bash
read -rp 'Completed run ID: ' RUN_ID
bash scripts/demo.sh --read-only --run-id "$RUN_ID"
```

## 10. Results and Customer Value

| Scenario | Validated capability |
|---|---|
| Block Volume | 600,000 rows stored and queried across three shards. |
| Object Storage | 30,000 rows stored and queried across the same three shards. All nine end-to-end checks passed for the independent-policy deployment. |
| Automated tiering | On the separate deployment, 30,000 historical rows moved automatically, 30,000 recent rows were on Block Volume during observation, and all 60,000 rows were queried. Historical checksums matched on every shard. |

Use separate policies when a table’s destination is known at creation. Use a movement TTL when age should determine placement and analysts need recent and historical records through one table. A movement TTL keeps historical records online. Define deletion and recovery policies separately to meet retention requirements.

Tiering can help align provisioned Block Volume capacity with the recent working set. Allow room for local metadata, ingestion bursts and background operations. Evaluate query latency, Object Storage requests and total cost against your own access patterns. This demonstration measured placement and data integrity only.

## 11. Cleanup

Deleting PVCs can delete their backing OCI Block Volumes, including hot data and the metadata required to read object-backed parts. Before teardown, confirm the cluster context, namespace, StorageClass, volume handles, bucket and prefix. Verify a recoverable backup of local state and corresponding objects. Keep shared operators, CRDs, buckets, VCNs and subnets in use by other workloads.

- **Scenarios 1 and 2.** The manual disposable-installation procedure was tested. The namespace and StorageClass were removed, the three backing volumes were released, and the dedicated prefix was verified empty. The automated cleanup script is disabled. Follow the repository’s resource checks before deleting anything. [Disposable installation cleanup](independent-storage/README.md#destructive-cleanup--new-disposable-installations-only)
- **Scenario 3.** The tiering directory documents workload and claim removal, OCI volume verification, and review of the dedicated objects, bucket, node pool and control plane. Its teardown sequence has not been executed. [Tiering cleanup](automated-tiering/README.md#cleanup)

## References

- [ClickHouse on OKE implementation repository](https://github.com/Payalsharma2512/clickhouse-oke-object-storage)
- [OKE cluster access and kubeconfig](https://docs.oracle.com/en-us/iaas/Content/ContEng/Tasks/contengdownloadkubeconfigfile.htm)
- [OCI IAM and Kubernetes RBAC for OKE](https://docs.oracle.com/en-us/iaas/Content/ContEng/Concepts/contengaboutaccesscontrol.htm)
- [OCI Object Storage IAM permissions](https://docs.oracle.com/en-us/iaas/Content/Identity/policyreference/objectstoragepolicyreference.htm)
- [OCI Block Volume CSI provisioning](https://docs.oracle.com/en-us/iaas/Content/ContEng/Tasks/contengcreatingpersistentvolumeclaim_topic-Provisioning_PVCs_on_BV.htm)
- [Creating an Object Storage bucket](https://docs.oracle.com/en-us/iaas/Content/Object/Tasks/managingbuckets_topic-To_create_a_bucket.htm)
- [OCI S3 Compatibility API](https://docs.oracle.com/en-us/iaas/Content/Object/Tasks/s3compatibleapi.htm)
- [Managing Customer Secret Keys](https://docs.oracle.com/en-us/iaas/Content/Identity/access/working-with-customer-secret-keys.htm)
- [Altinity operator configuration 0.26.3](https://github.com/Altinity/clickhouse-operator/blob/0.26.3/docs/operator_configuration.md)
- [ClickHouse MergeTree](https://clickhouse.com/docs/engines/table-engines/mergetree-family/mergetree)
- [ClickHouse storage configuration](https://clickhouse.com/docs/operations/storing-data)
- [ClickHouse system.parts](https://clickhouse.com/docs/operations/system-tables/parts)
- [ClickHouse system.part_log](https://clickhouse.com/docs/reference/system-tables/part_log)
