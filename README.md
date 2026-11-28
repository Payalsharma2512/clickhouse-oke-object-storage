# ClickHouse hot-to-cold tiering on OKE

Insert telemetry into one MergeTree table on each of three independent shards. New parts start on OCI Block Volume. A five-minute movement TTL makes older parts eligible for OCI Object Storage Standard. The table name stays `demo.telemetry` on both tiers.

## Deployment

In OCI Console, create an **Enhanced** OKE cluster named `clickhouse-tiering-oke` in the target compartment and VCN. Select Kubernetes `v1.36.4` and an API endpoint reachable from your Cloud Shell network. Create a managed node pool with three `VM.Standard.E5.Flex` instances, one OCPU, 16 GB of memory and a 50 GB boot volume per instance. Select private worker subnets and an OKE-compatible AMD64 image for the chosen Kubernetes version. For VCN-native pod networking, select a pod subnet with available addresses. Allow the workers to reach the image registries and OCI Object Storage. Enable the OCI Block Volume CSI driver. The deployment script creates the three data-volume claims.

Create a private Standard Object Storage bucket in the cluster compartment and keep its `clickhouse-tiering/` prefix dedicated to ClickHouse. Configure any bucket lifecycle rules so they cannot expire or archive live table objects.

Use OCI Cloud Shell with the kubeconfig for the dedicated Enhanced cluster `clickhouse-tiering-oke` in the correct region. The scripts confirm the cluster identity through OCI before accessing Kubernetes. Use three private AMD64 managed workers, one private Standard bucket in the cluster compartment, an unused `clickhouse-tiering/` prefix, and a clean cluster with no other ClickHouse operator. Required tools are Bash, kubectl, OCI CLI, jq, Python 3.8+, awk, curl, sha256sum and standard shell utilities. The operator is pinned at 0.26.3 and the ClickHouse server is pinned by image digest.

Run commands from this directory. Use the OCI Console **Access cluster** command to create a dedicated kubeconfig. The OCI CLI identity needs read access to the cluster and bucket, including permission to list objects. The installing Kubernetes user needs permission to install the operator, CRDs, RBAC, Secret, workload and StorageClass. The demo user needs read access to nodes, pods, the operator deployment, configmaps, claims and volumes, and permission to port-forward to the pods. The Customer Secret Key identity needs access to read, create, overwrite and delete objects in the dedicated prefix.

```bash
umask 077
export OBJECT_STORAGE_ENV_FILE="$(mktemp)"
cp oci/object-storage.env.example "$OBJECT_STORAGE_ENV_FILE"
vi "$OBJECT_STORAGE_ENV_FILE"
bash scripts/deploy.sh
```

The deployment creates three billable 50 GiB persistent volumes. Enter the four real values in the private file. Keep the endpoint's trailing slash. The Kubernetes Secret supplies those values to ClickHouse. Local data, server state and object-disk filesystem metadata persist on the volume mounted at `/var/lib/clickhouse/hot`. The demo client connects through loopback-only Kubernetes port-forwards. Restrict access to the namespace, Secrets and port-forward permission. A production deployment needs its own authentication, workload isolation and recovery design.

## Run the demonstration

```bash
bash scripts/demo.sh
```

This command **writes data**. It creates the database and table if needed and appends two synthetic batches per shard with a new run ID. Earlier runs are retained. The first batch must start entirely on the hot disk. The script measures its row count, distinct IDs, nonempty payloads and checksum on each shard, then polls for all its active parts to move to the object disk. Only then does it insert the recent batch. It queries both cohorts and sums per-shard counts on the client. A live run times out if movement takes more than 20 minutes after initial verification.

The partition key separates demonstration runs and cohorts so a background merge cannot combine the two batches. This intentionally small demonstration partitioning scheme is intended for a bounded number of runs. Choose a production partitioning strategy for the workload and retention period. Neither the table TTL nor the demo script deletes telemetry.

```bash
bash scripts/demo.sh --read-only
# To inspect a particular completed run:
read -rp 'Completed run ID: ' RUN_ID
bash scripts/demo.sh --read-only --run-id "$RUN_ID"
```

Read-only inspection reports actual disk placement. Both batches can be cold five minutes after the second insert. Run the write demonstration again for a fresh mixed-tier observation window. A run interrupted after insertion may retain a partial cohort; use a completed run ID when inspecting it.

## Cleanup

Keep the installation running while demonstrations and screenshot capture are in progress. For an explicitly approved teardown, first identify the dedicated cluster, node pool, three volume handles, namespace, bucket and prefix. Back up both local metadata and corresponding objects if the data must be recovered. Deleting the ClickHouse installation and its claims can delete the data volumes. Verify their OCI state. Review the dedicated bucket contents and remove them only when authorized, then remove the bucket. Remove the managed pool and its boot volumes and the dedicated control plane after workload cleanup. Preserve the shared VCN and subnets. This project's teardown sequence has not been executed.
