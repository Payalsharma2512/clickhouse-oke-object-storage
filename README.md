# ClickHouse storage on Oracle Kubernetes Engine

If you collect telemetry on Oracle Kubernetes Engine (OKE), you may want recent events on OCI Block Volume and older events in OCI Object Storage, while keeping the full history queryable through one ClickHouse table. The automated tiering example shows that lifecycle. If you already know where each dataset belongs, the independent storage example shows how to choose its destination when you create the table.

## Choose a storage policy

| Scenario | Table and policy | Implementation |
|---|---|---|
| 1. Block Volume | `demo.events` on `hot_policy` | [Independent storage](independent-storage/README.md) |
| 2. Object Storage | `demo.object_storage_events` on `oci_object_storage_policy` | [Independent storage](independent-storage/README.md) |
| 3. Automated tiering | `demo.telemetry` on `hot_cold_policy` with a five-minute movement TTL | [Automated tiering](automated-tiering/README.md) |

## How the storage fits together

The diagram shows the independent storage deployment. The Altinity operator manages three ClickHouse pods, one shard per OKE worker. Each pod claims its own 50 GiB Block Volume through a Kubernetes persistent volume claim (PVC). All three pods can also write to one private OCI Object Storage bucket through its S3-compatible endpoint.

![Three OKE workers each host a ClickHouse shard with its own 50 GiB Block Volume. Each shard also connects directly to a shared OCI Object Storage bucket.](docs/clickhouse-oke-architecture.png)

**Follow a write through the diagram.** On each shard, an insert into `demo.events` creates MergeTree data parts on the attached Block Volume. An insert into `demo.object_storage_events` sends the part data to the bucket and keeps the metadata needed to locate it on that shard's Block Volume. Recovery therefore needs both the volume and the corresponding objects. The bucket path in the figure is illustrative. The deployment script generates a separate prefix for each installation.

**What changes with automated tiering?** The three-shard layout stays the same. New parts of `demo.telemetry` start on Block Volume. When a part meets the five-minute movement rule, ClickHouse can move it to Object Storage in the background. The demo checks active parts in `system.parts` to show where they reside and reads both older and newer telemetry through the same table. The five-minute interval makes movement observable during the demo.

## Deploy one example with Bash

Run the commands in a Bash terminal. First use **Access cluster** in the OCI Console to configure your kubeconfig for the intended OKE cluster. For the automated tiering example below, use a clean, active Enhanced OKE cluster where the Altinity operator and its CRDs have yet to be installed. To run all three scenarios together, start with the [combined deployment sequence](#run-all-three-scenarios-on-one-dedicated-cluster).

```bash
git clone https://github.com/Payalsharma2512/clickhouse-oke-object-storage.git
cd clickhouse-oke-object-storage
cd automated-tiering  # For the per-table example, use independent-storage instead
kubectl config current-context
```

Run the remaining commands from the implementation directory you selected. Each has its own deployment target, prerequisites and credential inputs. Existing independent-storage commands also work from the repository root.

Both implementations use the selected Kubernetes context. New installations save their namespace locally and their bucket and prefix in a namespaced ConfigMap. The root scripts forward to independent storage and use its saved target. The root `k8s/` files retain the original manifest names for existing consumers. Use the deployment script to render manifests for a new installation.

Use Bash 4+, Git, kubectl, an authenticated OCI CLI, jq, OpenSSL, curl, awk and sha256sum. Tiering also uses Python 3.8+. Confirm three Ready, schedulable AMD64 workers with the OCI Block Volume CSI driver, registry and regional Object Storage connectivity, and permissions to create the documented resources. Prepare a private Standard bucket and an OCI Customer Secret Key pair. Keep the demo on a trusted network. The independent storage example uses a passwordless default ClickHouse user.

On the first run, copy the example configuration and enter the regional S3-compatible bucket URL, OCI region, access key and secret key in the private file. If you already configured that file, use it as is.

```bash
umask 077
cp oci/object-storage.env.example oci/object-storage.env
vi oci/object-storage.env
```

Preview the deployment and check the cluster context, namespace and planned volumes.

```bash
bash scripts/deploy.sh plan
```

When the plan shows the intended target, apply it and check the resulting infrastructure. Each installation provisions three billable 50 GiB Block Volumes.

```bash
ALLOW_NEW_RESOURCES=yes bash scripts/deploy.sh apply
bash scripts/verify.sh
```

Infrastructure verification is read-only and works before loading data. Choose the walkthrough for your installation.

- **Independent storage.** On a fresh demo installation, run `bash scripts/rehearse.sh` once. It recreates `demo.events` and `demo.object_storage_events`, replacing their contents with sample data. On a populated installation, use `bash scripts/demo.sh` for read-only inspection.
- **Automated tiering.** Run `bash scripts/demo.sh` to insert telemetry and observe older parts move. Use `bash scripts/demo.sh --read-only` to inspect a completed run.

## Run all three scenarios on one dedicated cluster

Start with a clean Enhanced OKE cluster and three schedulable AMD64 workers. Allow capacity for two ClickHouse pods per worker, the operator, system pods, and six 50 GiB Balanced data volumes. With OCI VCN-native pod networking, check the available private IPs against the pool's configured maximum pods per node. OKE preallocates pod addresses. A dedicated private pod subnet avoids competing with existing pools for those addresses. Verify all three workers are Ready before deployment.

Configure the private Object Storage input in each implementation directory. Both can use the same Standard bucket. Each installation allocates its own prefix.

Deploy **automated-tiering first**. From that directory, run the following commands to install one operator that watches both demonstration namespaces.

```bash
WITH_INDEPENDENT_STORAGE=yes bash scripts/deploy.sh plan
WITH_INDEPENDENT_STORAGE=yes ALLOW_NEW_RESOURCES=yes bash scripts/deploy.sh apply
bash scripts/verify.sh
```

Then enter `../independent-storage` and run the common plan, apply and verify commands. The plan should report operator mode `reuse`. Run the independent loader once on the fresh installation. It recreates the sample tables. For subsequent demonstrations:

| Working directory | Command | Result |
|---|---|---|
| `independent-storage` | `bash scripts/demo.sh` | Read-only inspection of 600,000 block-backed and 30,000 object-backed rows |
| `automated-tiering` | `bash scripts/demo.sh` | Appends 60,000 telemetry rows per run and captures the mixed-tier window |
| `automated-tiering` | `bash scripts/demo.sh --read-only` | Inspects a completed run at its current placement |

Existing Block Volume-backed tables can adopt a compatible policy that retains the original volumes and disks, plus a movement TTL. The separate telemetry table and five-minute TTL serve this demonstration. Choose production intervals for the workload. The cold tier uses Standard Object Storage. Preserve the local disk metadata with its objects for recovery. The examples use independent shards without replica redundancy and provide no measured cost or performance comparison.

<a id="destructive-cleanup--new-disposable-installations-only"></a>

**Cleanup.** Check the target environment and backups before removing volumes or objects. [Independent-storage cleanup](independent-storage/README.md#destructive-cleanup--new-disposable-installations-only) · [Tiering cleanup](automated-tiering/README.md#cleanup)

[License](LICENSE) · [Independent-storage notices](THIRD_PARTY_NOTICES.md) · [Tiering notices](automated-tiering/THIRD_PARTY_NOTICES.md)
