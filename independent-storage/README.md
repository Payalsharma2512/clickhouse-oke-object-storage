# ClickHouse on OKE with OCI Block Volume and Object Storage

This demonstration runs ClickHouse on Oracle Kubernetes Engine (OKE)
and makes two storage paths visible: MergeTree data on OCI Block Volumes and
MergeTree data on an OCI Object Storage-backed disk. The same SQL engine reads
both. Kubernetes PVCs identify the block devices; ClickHouse system tables show
where the active table parts reside.

The demo uses three workers, three ClickHouse pods, three 50 GiB Block Volumes,
and one shared Object Storage bucket. In install mode, the demo generates its Kubernetes operator manifest
from Altinity's ClickHouse Operator 0.26.3 installation bundle, distributed under
Apache 2.0. [Altinity's source manifest](https://github.com/Altinity/clickhouse-operator/blob/0.26.3/deploy/operator/clickhouse-operator-install-bundle.yaml) · [Changes made for this demo](THIRD_PARTY_NOTICES.md)

## Validation results and scope

On November 29, 2026, this implementation passed all nine read-only checks on a fresh three-worker Enhanced OKE cluster while the automated-tiering implementation was running. Both implementations used one Altinity operator and separate namespaces, claims and bucket prefixes. Earlier runs also exercised standalone operator installation and OCI Cloud Shell.

| Check | Observed result | Evidence scope |
|---|---|---|
| ClickHouse pods | 3 Running and Ready, on 3 different workers | Existing live deployment |
| Block storage | 3 Bound PVCs, each 50 GiB | Existing live deployment |
| Hot data | 200,000 rows per pod; 600,000 total | Successful inserts and subsequent reads |
| Object-backed data | 10,000 rows per pod; 30,000 total | Successful inserts and subsequent reads |
| Active part placement | `hot` and `oci_object_storage`, respectively | `system.parts` checks |
| Payload reads | Successful for both table types on every pod | Nonempty-payload count queries |
| Fresh-install scripts | Install mode passed on a new OKE cluster | Three Ready instances, three bound 50 GiB volumes, ClickHouse 25.8.33.6 |
| Customer demo script | All 9 summary checks passed against the existing deployment | Read-only run outside Cloud Shell |
| OCI Cloud Shell execution | All nine read-only checks passed | Existing deployment |

## Storage layout

To run this implementation alongside automated tiering on a dedicated cluster, follow the [combined deployment instructions](../README.md#run-all-three-scenarios-on-one-dedicated-cluster). Install the tiering operator first with both demonstration namespaces in its watch configuration, then confirm this implementation plans to reuse it. Keep the shared operator running while either installation uses it.

The [ClickHouse manifest](k8s/clickhouse.yaml) defines three shards with one replica each.
Required pod anti-affinity spreads these pods across hostnames. Each mounts one
`hot-data` PVC at `/var/lib/clickhouse/hot`. Server metadata is under
`/var/lib/clickhouse/hot/server/`, and the named `hot` disk uses
`/var/lib/clickhouse/hot/data/`.

`demo.events` uses `hot_policy`. `demo.object_storage_events` uses
`oci_object_storage_policy`. Both are ordinary local MergeTree tables. They are
not replicated tables, and the demo does not create a Distributed table. Totals
in this article sum the independently queried shards; no automatic redistribution
or replication is implied. Sharing a bucket does not make the tables shared replicas.

The Object Storage disk keeps its metadata locally on the pod's Block Volume.
The local-looking path in `system.parts` therefore does not mean object-backed
payloads live entirely on block storage. Verify `disk_name` and the configured disk
type. Preserve both object data and local metadata; a bucket alone is not a complete
backup of this design. There is no automatic hot-to-object tiering in these policies.

## 1. Prepare OCI permissions, networking, and workers

Use an existing suitable OKE cluster, or have your administrator prepare a dedicated
cluster for a new installation. These repository scripts do not create OKE, node
pools, networking, IAM policies, or buckets. Creating those resources incurs charges.
For a full operator-from-scratch test, use a cluster without an existing Altinity
operator or its CRDs. The existing demo must not be used for that test.

Requirements:

- Three Ready, schedulable **amd64** worker nodes. The working environment used
  OKE Kubernetes `v1.36.4` and 16 GiB RAM workers. The repository pins the tested
  ClickHouse image digest; do not assume it supports a different CPU architecture.
- Each ClickHouse pod requests `500m` CPU and `1Gi` RAM and is limited to `2` CPU
  and `4Gi` RAM. Leave capacity for the operator and Kubernetes system pods, and
  for any other workloads. Taints must permit scheduling, with free pod IPs.
- Working DNS, worker egress to image registries and the regional S3-compatible
  Object Storage endpoint, and client network access to the Kubernetes API.
- The OCI Block Volume CSI driver, `blockvolume.csi.oraclecloud.com`, and OKE's
  IAM permissions for provisioning and attaching volumes. Allow quota and attachment
  headroom for three 50 GiB volumes. Do not manually create the three data volumes:
  Kubernetes provisions them from PVCs.

**Installation permissions:** namespace, Secret, ConfigMap, NetworkPolicy, StorageClass and
ClickHouseInstallation creation are required. `OPERATOR_MODE=install` additionally
requires CRD installation/management and cluster-scoped RBAC permissions for the
operator's ClusterRole and ClusterRoleBinding, as well as its namespaced resources.
Namespace-level permissions alone are not sufficient. OKE's OCI identity must be
authorized to provision and attach Block Volumes; the Customer Secret Key identity
must be authorized to read, write and manage the demo's Object Storage objects.

**Validation permissions:** read access to Kubernetes nodes, pods, PVCs and PVs,
`pods/exec`, and ClickHouse SELECT access to the demonstration and relevant system
tables. Validation does not require permission to create resources or read Secrets.

OCI IAM access to OKE and Kubernetes RBAC are separate checks. Ask the administrator
to authorize the intended cluster and compartment, following Oracle's
[OKE prerequisites](https://docs.oracle.com/en-us/iaas/Content/ContEng/Concepts/contengprerequisites.htm)
and [cluster-access instructions](https://docs.oracle.com/en-us/iaas/Content/ContEng/Tasks/contengdownloadkubeconfigfile.htm).
The console's **Access Cluster** dialog supplies the environment-specific access command.

The identity behind the Customer Secret Key needs Object Storage permissions in
the bucket's compartment. The installer additionally needs bucket creation permission
if creating a bucket. For a dedicated demo compartment, an administrator can use
the broad demo policy pattern below, then narrow it for the organization's requirements:

```text
Allow group <object-storage-demo-group> to manage object-family in compartment <demo-compartment-name>
```

This is an IAM policy template, not a shell command. It covers more than read-only
access: ClickHouse must write objects and may delete them during merges or table drops.
See [OCI S3 compatibility and authorization](https://docs.oracle.com/en-us/iaas/Content/Object/Tasks/s3compatibleapi.htm).

## 2–4. Configure and deploy

Use the selected kubeconfig context for your OKE cluster. The installer needs three schedulable AMD64 workers with OCI Block Volume CSI, a reachable private Standard bucket, and permission to list objects there using OCI CLI. ClickHouse uses an OCI Customer Secret Key with object read/write/delete access. A bucket shared by installations must keep each installation in its own top-level prefix. Exclude live data from expiration and archive rules.

Run these commands from the implementation directory in Bash. Supply the regional S3-compatible **bucket URL**, region, access key and secret key in the private file.

```bash
umask 077
cp oci/object-storage.env.example oci/object-storage.env
vi oci/object-storage.env
bash scripts/deploy.sh plan
ALLOW_NEW_RESOURCES=yes bash scripts/deploy.sh apply
bash scripts/verify.sh
```

Review the selected context and the three billable 50 GiB volumes before approving apply. The installer generates a random top-level prefix, checks it for existing objects, and records its location in a namespaced ConfigMap. An old input URL with a prefix is accepted for a new installation and gets a fresh prefix. The private input stays local and is ignored by Git. An existing private file can be supplied with `OBJECT_STORAGE_ENV_FILE`.

An optional one-command override such as `NAMESPACE=analytics bash scripts/deploy.sh plan` selects a different namespace. Repeat the override for apply. The installer saves the namespace under `build/targets/` for the selected context and API endpoint as soon as it creates the namespace. Later commands reuse it. From another checkout the scripts discover a unique matching ClickHouseInstallation. Discovery requires cluster-wide permission to list that resource. When multiple installations match, or discovery is restricted, pass `NAMESPACE` to the command. Run `bash scripts/target.sh` to print the resolved namespace.

By default the script installs the operator on a clean cluster and selects reuse mode when Altinity CRDs already exist. A reused operator must already watch the new namespace. To use an existing operator that already watches your new namespace, set `OPERATOR_MODE=reuse` for plan and apply. The script finds the operator deployment or accepts `OPERATOR_NAMESPACE` if multiple operators exist. Build and read operations use Bash 4+, kubectl, OCI CLI, jq, OpenSSL, awk, curl, sha256sum and standard shell utilities. Select your kubeconfig context using the OKE console’s **Access cluster** instructions.

## 5. Understand PVC provisioning and Object Storage configuration

The rendered StorageClass has the following configuration:

```yaml
apiVersion: storage.k8s.io/v1
kind: StorageClass
metadata:
  name: oci-bv-clickhouse-clean
provisioner: blockvolume.csi.oraclecloud.com
parameters:
  attachment-type: "paravirtualized"
reclaimPolicy: Delete
volumeBindingMode: WaitForFirstConsumer
allowVolumeExpansion: true
```

The CHI's PVC template requests `50Gi`, uses `ReadWriteOnce`, and refers to this
StorageClass. `WaitForFirstConsumer` means provisioning/binding follows scheduling;
an initial Pending PVC is not automatically an error. OCI's requirements are
documented in [Provisioning PVCs on Block Volume](https://docs.oracle.com/en-us/iaas/Content/ContEng/Tasks/contengcreatingpersistentvolumeclaim_topic-Provisioning_PVCs_on_BV.htm).



The exact Object Storage disk fragment in the CHI is:

```xml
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
```

The container receives the Secret through `envFrom.secretRef`. `hot_policy` selects
disk `hot`; `oci_object_storage_policy` selects disk `oci_object_storage`. The
policies are explicit table settings, not an automatic migration rule.


Verify deployment privately; the customer script below avoids printing addresses:

```bash
kubectl get pods -n "$(bash scripts/target.sh)" -l clickhouse.altinity.com/chi=oke-hot-object-demo
kubectl get pvc -n "$(bash scripts/target.sh)"
kubectl get chi oke-hot-object-demo -n "$(bash scripts/target.sh)"
bash scripts/validate.sh infrastructure
```

## 6. Connect to ClickHouse and inspect storage

The service is ClusterIP. Use `kubectl exec` for the walkthrough; it needs no
externally exposed ClickHouse endpoint:

```bash
POD=$(kubectl get pods -n "$(bash scripts/target.sh)" \
  -l clickhouse.altinity.com/chi=oke-hot-object-demo \
  -o jsonpath='{.items[0].metadata.name}')
kubectl exec -n "$(bash scripts/target.sh)" "$POD" -c clickhouse -- \
  clickhouse-client --config-file=/etc/clickhouse-demo/client.xml --readonly 2 --query "SELECT version(), 1 AS healthy"
bash scripts/validate.sh disks
```

For a local interactive client, use a temporary local-only port-forward in a
separate terminal, then close it after the walkthrough:

```bash
kubectl port-forward --address 127.0.0.1 -n "$(bash scripts/target.sh)" "pod/$POD" 9000:9000
# In another terminal, with permission to read this specific Secret:
(
  set -euo pipefail
  umask 077
  client_config=$(mktemp)
  trap 'rm -f -- "$client_config"' EXIT
  kubectl get secret clickhouse-demo-auth -n "$(bash scripts/target.sh)" \
    -o "jsonpath={.data.client\.xml}" | base64 --decode > "$client_config"
  clickhouse-client --config-file="$client_config" --host 127.0.0.1 --port 9000
)
```

The default ClickHouse user requires a Secret-backed password and accepts only
loopback connections. Use a cluster that enforces Kubernetes NetworkPolicy and
keep the ClusterIP service internal.

## 7. Load sample data

Run this step only in a fresh or disposable demo namespace. The loader drops and
recreates the demo tables, replacing any rows they contain.

Choose **one** loading approach below. Do not run both approaches against the same
tables. Each targets a new or explicitly disposable installation; neither is part
of the read-only customer demonstration.

### Option A: Automated loading

The smoke test runs first because it recreates `demo.events` on the first pod:

```bash
bash scripts/validate.sh smoke
BATCHES=2 ROWS_PER_BATCH=100000 bash scripts/validate.sh hot
bash scripts/validate.sh object-storage
bash scripts/validate.sh summary
```

`bash scripts/rehearse.sh` is an alternative wrapper for that same automated path:
it runs disks, smoke, both loads and the final summary with a timestamped log.
Do not run it in addition to the commands above. These scripts recreate the demo
tables, and use one execution thread, one insert thread, and 8,192-row blocks.

### Option B: Manual SQL loading

Skip Option A. Execute the SQL below independently on **each of the three pods**.
The following loop opens an interactive client on one pod at a time using the exact
memory-conscious client options in `scripts/validate.sh`:

```bash
for POD in $(kubectl get pods -n "$(bash scripts/target.sh)" \
  -l clickhouse.altinity.com/chi=oke-hot-object-demo \
  -o jsonpath='{range .items[*]}{.metadata.name}{"\n"}{end}'); do
  printf '\nManual load target: %s\n' "$POD"
  kubectl exec -it -n "$(bash scripts/target.sh)" "$POD" -c clickhouse -- \
    clickhouse-client --config-file=/etc/clickhouse-demo/client.xml --max_threads 1 --max_insert_threads 1 \
    --max_block_size 8192 --max_insert_block_size 8192 --multiquery
done
```

In each client session, execute the hot-table definition, both INSERT batches,
the Object Storage table definition/INSERT, and the verification SQL below. Type
`exit` only after completing that pod; the loop then opens the next pod. Do not
paste Bash commands into the SQL client. These SQL definitions recreate the tables.

The hot table definition used by `scripts/validate.sh` is:

```sql
CREATE DATABASE IF NOT EXISTS demo;
DROP TABLE IF EXISTS demo.events;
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
```

For each pod, insert the following two batches, matching the script's event-ID
offset and payload expression for `batch` 1 and 2:

```sql
-- Batch 1: 100,000 rows.
INSERT INTO demo.events
SELECT
    toDateTime('2026-01-01 00:00:00') + toIntervalSecond(number % 86400),
    number + (1 * 1000000000000),
    1,
    repeat(concat('batch-', toString(1), '-'), 16)
FROM numbers(100000);

-- Batch 2: another 100,000 rows with its own event-ID offset.
INSERT INTO demo.events
SELECT
    toDateTime('2026-01-01 00:00:00') + toIntervalSecond(number % 86400),
    number + (2 * 1000000000000),
    2,
    repeat(concat('batch-', toString(2), '-'), 16)
FROM numbers(100000);
```


`k8s/test-workload.yaml` supplies `object_storage.sql`, applied through the SQL
ConfigMap and streamed to `clickhouse-client` on all three pods:

```sql
CREATE DATABASE IF NOT EXISTS demo;
DROP TABLE IF EXISTS demo.object_storage_events;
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
SELECT now(), number, repeat('object-storage-', 64)
FROM numbers(10000);
```


For Option B, run this verification SQL in the same client before typing `exit`:

```sql
SELECT count(), countIf(length(payload) > 0) FROM demo.events;
SELECT count(), countIf(length(payload) > 0) FROM demo.object_storage_events;
SELECT table, disk_name, sum(rows) AS rows
FROM system.parts
WHERE database = 'demo'
  AND table IN ('events', 'object_storage_events') AND active
GROUP BY table, disk_name ORDER BY table, disk_name;
```

Complete the full manual sequence on all three pods to reproduce the aggregate
600,000 hot rows and 30,000 object-backed rows. A single pod accounts for only
200,000 and 10,000 rows respectively.

Use SELECT queries to verify both data and placement. These examples run on one
pod; the automated summary repeats the checks on all three:

```bash
kubectl exec -n "$(bash scripts/target.sh)" "$POD" -c clickhouse -- \
  clickhouse-client --config-file=/etc/clickhouse-demo/client.xml --readonly 2 --max_threads 1 --multiquery --query "
SELECT count(), countIf(length(payload) > 0) FROM demo.events;
SELECT count(), countIf(length(payload) > 0) FROM demo.object_storage_events;
SELECT table, disk_name, sum(rows) AS rows
FROM system.parts
WHERE database = 'demo'
  AND table IN ('events', 'object_storage_events') AND active
GROUP BY table, disk_name ORDER BY table, disk_name;
SELECT name, type FROM system.disks
WHERE name IN ('hot', 'oci_object_storage') ORDER BY name;
"
```

Expected per-pod counts are `200000` and `10000`; corresponding active parts should
use `hot` and `oci_object_storage`. Payload predicates ensure the read test does
more than retrieve a count from table metadata. Reads may use caches: this is not
a cold-read or Object Storage latency benchmark.


## Customer Demo: End-to-End Validation from OCI Cloud Shell

After loading the tables, run the read-only walkthrough from this directory.

```bash
bash scripts/demo.sh
```

### What the one-command walkthrough verifies

1. Kubernetes API reachability, with an actionable stop if access fails.
2. The three workers hosting ClickHouse are Ready (other workers may exist).
3. Exactly three nonterminating Running/Ready pods, on distinct workers.
4. The three attached `hot-data` PVCs are Bound and 50 GiB, with distinct PVs using
   the OCI Block Volume CSI driver and the same capacity.
5. Each ClickHouse server answers SQL and reports cluster `demo` with three shards
   and one replica per shard in `system.clusters`.
6. Exactly 200,000 hot rows and 10,000 object-backed rows per pod.
7. Active parts are exclusively on each expected disk, with at least one active part.
8. Payload reads succeed for all counted rows in both tables.

Output uses `Pod 1`, `worker A` and similar aliases, not private addresses or volume
identifiers. Placement values `1` mean the `system.parts` assertion passed. Each
check receives PASS/FAIL; dependent checks are marked NOT RUN if an earlier check
prevents completion. Any required failure returns a nonzero exit code. Raw errors
are suppressed for screen sharing; troubleshoot with kubectl privately.

The script needs node/pod/PVC/PV read access and `pods/exec`; an exec request is a
Kubernetes POST, but it runs only read-only database queries. No DDL/DML or Kubernetes
resource mutations occur. It validates per-pod health and configured shard layout,
not replicated availability or a cross-shard Distributed query.

The November 29, 2026 live run returned the following summary:

```text
FINAL VALIDATION SUMMARY
  PASS    OKE connectivity
  PASS    Three healthy workers
  PASS    Pod health and distribution
  PASS    Three OCI Block Volume PVCs (50 GiB each)
  PASS    ClickHouse health and shard layout
  PASS    Hot storage: 600,000 rows
  PASS    Object Storage: 30,000 rows
  PASS    Storage placement
  PASS    Queries read payloads from both storage types

PASS: End-to-end read-only validation complete.
```


Offline regression tests cover API failure, unhealthy nodes and pods, duplicate worker placement, incorrect PVCs, SQL errors, and incorrect counts or disk placement. Shell syntax and manifest checks support the procedure but do not execute a fresh installation or cleanup.

All nine read-only checks also passed from OCI Cloud Shell against the existing deployment. The fresh installation passed the same nine checks from a local client. If expected tables or rows are missing, the script
fails rather than silently loading data.

## Troubleshooting

| Symptom | Check | Resolution direction |
|---|---|---|
| API inaccessible from Cloud Shell | Active kubeconfig, OCI session, IAM/RBAC, endpoint reachability | Configure Access Cluster and the required network; no workload changes are needed to diagnose access |
| Pods Pending | `kubectl describe pod` and namespace events | Check three schedulable workers, resources, taints, anti-affinity, pod IP capacity and PVC binding |
| Pods crash or cannot pull images | Pod events and ClickHouse/operator logs | Check registry egress, architecture, Secret existence/keys, configuration and S3 access; inspect logs privately |
| PVCs remain Pending | `kubectl describe pvc`, pod scheduling, CSI driver | `WaitForFirstConsumer` needs a scheduled consumer; check OCI quotas, IAM, topology and attachment capacity |
| S3 authentication or signature error | Customer Secret Key validity, region, endpoint and bucket/prefix spelling | Use Customer Secret Keys, correct region and namespace; verify the key owner's Object Storage permissions without printing credentials |
| `MEMORY_LIMIT_EXCEEDED` | ClickHouse query error and pod limits | Use the script's one-thread, 8,192-row-block workload and small payloads; do not increase load size during the demo |
| Rows on the wrong disk | `system.tables.storage_policy`, `system.storage_policies`, active `system.parts.disk_name` | Check the table's policy and rendered CHI; changing configuration alone does not relocate existing parts |
| Missing/incorrect counts | Namespace, table names, per-shard counts and failed load logs | Use the correct existing environment; reload only in an explicitly authorized test installation |

Useful private diagnostics:

```bash
kubectl get events -n "$(bash scripts/target.sh)" --sort-by=.lastTimestamp
kubectl describe pod -n "$(bash scripts/target.sh)" "$POD"
kubectl get pvc -n "$(bash scripts/target.sh)"
kubectl logs -n "$(bash scripts/target.sh)" "$POD" -c clickhouse --tail=100
kubectl exec -n "$(bash scripts/target.sh)" "$POD" -c clickhouse -- clickhouse-client --config-file=/etc/clickhouse-demo/client.xml --query \
  "SELECT name, storage_policy FROM system.tables WHERE database='demo'"
```

The first rehearsal encountered a ClickHouse memory-limit error on one pod. After
reducing payload size and insert concurrency, the complete rerun passed. That is
why the walkthrough fixes the smaller workload instead of treating it as a stress test.

## Destructive cleanup — new disposable installations only

**Do not run this against the working demo.** The repository's `cleanup.sh` is
disabled. Both the CHI PVC policy and StorageClass use `Delete`: removing claims
can delete their OCI Block Volumes and all local metadata. Review backups and the
target resources before any cleanup. On the disposable install-mode test, the namespace and StorageClass were deleted, the three data volumes were released, and the dedicated Object Storage prefix was verified empty.

For an independently created disposable namespace only, explicitly select its name
and inspect the resources first. The guard refuses the protected namespace:

```bash
CLEANUP_NAMESPACE=$(bash scripts/target.sh) || exit 1
[[ -n "$CLEANUP_NAMESPACE" && "$CLEANUP_NAMESPACE" != clickhouse-demo ]] || exit 1
read -rp "Type the namespace to approve destructive cleanup: " approval
[[ "$approval" == "$CLEANUP_NAMESPACE" ]] || exit 1
kubectl get chi,pods,pvc -n "$CLEANUP_NAMESPACE"
# DESTRUCTIVE: execute only after reviewing the targets above.
kubectl delete chi oke-hot-object-demo -n "$CLEANUP_NAMESPACE" --wait=true
kubectl delete namespace "$CLEANUP_NAMESPACE" --wait=true
kubectl delete storageclass "oci-bv-$CLEANUP_NAMESPACE"
```

For a namespace that installed its own operator on a dedicated cluster, this leaves
cluster-scoped operator definitions. Do not delete shared CRDs or RBAC casually:
CRD deletion can affect every installation of that type. A cluster administrator
must review any remaining global resources separately. In reuse mode, leave the
existing operator and its global resources untouched.

Deleting Kubernetes resources does not guarantee that all bucket objects disappear.
After confirming the disposable prefix is no longer referenced, use the Object
Storage console to review and delete **only that prefix's objects**. Preserve the
shared bucket, other prefixes, existing OKE cluster and node pool. Verify the three
disposable Block Volumes were removed before assuming billing has stopped.

## Offline checks

For read-only cleanup discovery, `bash scripts/cleanup.sh` prints the namespace, StorageClass, PVCs, backing volume handles, bucket and dedicated prefix. Exit status 2 indicates automatic deletion is disabled.

These checks use mocked kubectl calls and do not contact OKE:

```bash
for file in scripts/*.sh scripts/lib/*.sh; do bash -n "$file"; done
bash scripts/test-validation.sh
bash scripts/test-deploy.sh
bash scripts/test-demo.sh
```

The package uses the active kubeconfig and OCI session. No private target file is required.
The optional rehearsal creates a local evidence directory; keep its generated logs private.

## Repository contents

- `scripts/lib/render-operator.awk`: OKE-specific adjustments to the upstream operator manifest.
- `k8s/clickhouse.yaml`: three-shard ClickHouseInstallation and hot/object policies.
- `k8s/storageclasses.yaml`: OCI Block Volume CSI StorageClass.
- `k8s/namespace.yaml`: namespace template.
- `k8s/test-workload.yaml`: SQL ConfigMap, including Object Storage workload.
- `oci/object-storage.env.example`: placeholder-only Customer Secret Key inputs.
- `scripts/`: deploy/render, loaders, read-only customer validation, shared SQL,
  offline regression tests and disabled automatic cleanup.

Payal Sharma’s original scripts and documentation are available under the
[MIT License](LICENSE). The Altinity operator is licensed under Apache 2.0.
[Third-party notices](THIRD_PARTY_NOTICES.md)

## Credential handling

Keep the OCI profile and kubeconfig outside the repository. Copy `oci/object-storage.env.example` to an ignored local file and use `OBJECT_STORAGE_ENV_FILE` to select it. Fill it from your approved secret store and restrict access to the file. A fresh operator installation creates its own Kubernetes Secret. See the [repository credential setup](../README.md#local-credential-and-secret-scanning).

## Demo authentication and ingress

Install OpenSSL before deploying. Each installation creates its own Kubernetes Secret and the in-pod client reads it from a read-only mount. The default user requires authentication and accepts loopback connections. On a cluster with Kubernetes NetworkPolicy enforcement enabled, ingress to the ClickHouse pods is limited to Altinity operator and metrics pods in the selected operator namespace and the installation’s own interserver traffic. The interactive port-forward binds to loopback. Restrict Kubernetes access to Secrets, pod exec, and port-forward. Keep the generated Secret when the installation is retained.
