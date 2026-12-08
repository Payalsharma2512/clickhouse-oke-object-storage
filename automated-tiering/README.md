# ClickHouse hot-to-cold tiering on OKE

Insert telemetry into one MergeTree table on each of three independent shards. New parts start on OCI Block Volume. A five-minute movement TTL makes older parts eligible for OCI Object Storage Standard. The table name stays `demo.telemetry` on both tiers.

## Deployment

For all three scenarios on one clean cluster, install this implementation first with the two-namespace operator scope described in the [combined deployment instructions](../README.md#run-all-three-scenarios-on-one-dedicated-cluster). Set `WITH_INDEPENDENT_STORAGE=yes` for both plan and apply. The installer selects the default independent-storage namespace automatically. To use a custom second namespace, set `INDEPENDENT_STORAGE_NAMESPACE` and select the matching optional override in the independent installer. Both namespace names must be distinct and unused. The independent installer subsequently reuses the operator. Keep that operator and its namespace while either installation depends on it.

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

Use an active Enhanced OKE cluster with an OCI-generated kubeconfig. The OCI CLI identity needs read access to that cluster and bucket. Use a clean cluster for the pinned Altinity operator. The installer needs cluster-scoped CRD and RBAC permissions and permission to create Secrets and NetworkPolicies in the demo namespace. Workers need registry and Object Storage access. Use Bash 4+, kubectl, OCI CLI, jq, OpenSSL, Python 3.8+, awk, curl, sha256sum and standard shell utilities. The demo identity needs Kubernetes reads and `pods/exec` permissions. Local ClickHouse state and object disk metadata live on the attached Block Volumes. Preserve them with the corresponding objects for recovery.

## Run the demonstration

```bash
bash scripts/demo.sh
```

This command **writes data**. It creates the database and table if needed and appends two synthetic batches per shard with a new run ID. Earlier runs are retained. The first batch must start entirely on the hot disk. The script measures its row count, distinct IDs, nonempty payloads and checksum on each shard, then polls for all its active parts to move to the object disk. Only then does it insert the recent batch. It queries both cohorts and sums per-shard counts on the client. A live run times out if movement takes more than 20 minutes after initial verification.

Each shard must also report a successful cold-disk `MovePart` event for that run's historical partition in `system.part_log`. The script waits up to one minute for the log to flush before starting the recent batch. The live log preserves the mixed-tier observation after the recent batch becomes eligible for movement.

The partition key separates demonstration runs and cohorts so a background merge cannot combine the two batches. This intentionally small demonstration partitioning scheme is intended for a bounded number of runs. Choose a production partitioning strategy for the workload and retention period. Neither the table TTL nor the demo script deletes telemetry.

```bash
bash scripts/demo.sh --read-only
# To inspect a particular completed run:
read -rp 'Completed run ID: ' RUN_ID
bash scripts/demo.sh --read-only --run-id "$RUN_ID"
```

Read-only inspection reports actual disk placement. Both batches can be cold five minutes after the second insert. Run the write demonstration again for a fresh mixed-tier observation window. A run interrupted after insertion may retain a partial cohort; use a completed run ID when inspecting it.

## Cleanup

`bash scripts/cleanup.sh` prints the selected namespace, its StorageClass, bucket, prefix and volume handles. It exits with status 2 after discovery because deletion is disabled.

Run `bash scripts/cleanup.sh` to identify the target. Automatic cleanup is disabled. For an explicitly approved teardown, first identify the dedicated cluster, node pool, three volume handles, namespace, bucket and prefix. Back up both local metadata and corresponding objects if the data must be recovered. Deleting the ClickHouse installation and its claims can delete the data volumes. Verify their OCI state. Review the dedicated bucket contents and remove them only when authorized, then remove the bucket. Remove the managed pool and its boot volumes and the dedicated control plane after workload cleanup. Preserve the shared VCN and subnets. This project's teardown sequence has not been executed.

## Credential handling

Keep the OCI profile and kubeconfig outside the repository. Copy `oci/object-storage.env.example` to an ignored local file and use `OBJECT_STORAGE_ENV_FILE` to select it. Fill it from your approved secret store and restrict access to the file. A fresh operator installation creates its own Kubernetes Secret. See the [repository credential setup](../README.md#local-credential-and-secret-scanning).

## Demo authentication and ingress

The demo authenticates from inside each shard using a read-only client configuration mounted from the installation’s Kubernetes Secret. The default ClickHouse user accepts authenticated loopback connections. On a cluster with Kubernetes NetworkPolicy enforcement enabled, the selected ClickHouse pods accept only operator and metrics traffic and their own interserver traffic. Restrict Kubernetes access to Secrets and pod exec.
