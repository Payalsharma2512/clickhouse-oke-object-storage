# ClickHouse storage on Oracle Kubernetes Engine

If you collect telemetry on Oracle Kubernetes Engine (OKE), you may want recent events on OCI Block Volume and older events in OCI Object Storage, while keeping the full history queryable through one ClickHouse table. The automated tiering example shows that lifecycle. If you already know where each dataset belongs, the independent storage example shows how to choose its destination when you create the table.

## Choose a storage policy

| Customer use case | Table and policy | Implementation |
|---|---|---|
| Keep an active events dataset on each shard's attached Block Volume | `demo.events` on `hot_policy` | [Independent storage](independent-storage/README.md) |
| Give a separate dataset object-backed storage from its first insert | `demo.object_storage_events` on `oci_object_storage_policy` | [Independent storage](independent-storage/README.md) |
| Keep recent telemetry on Block Volume and query older telemetry from Object Storage through the same table | `demo.telemetry` on `hot_cold_policy` with a five-minute movement TTL | [Automated tiering](automated-tiering/README.md) |

**Start here.** For a fresh installation, choose the [Bash quickstart](#deploy-one-example-with-bash) or the [Codex workflow](#use-codex). If you already have a populated installation, enter its implementation directory and run `bash scripts/verify.sh`, then `bash scripts/demo.sh` for independent storage or `bash scripts/demo.sh --read-only` for tiering.

## How the storage fits together

The diagram shows the independent storage deployment. The Altinity operator manages three ClickHouse pods, one shard per OKE worker. Each pod claims its own 50 GiB Block Volume through a Kubernetes persistent volume claim (PVC). All three pods can also write to one private OCI Object Storage bucket through its S3-compatible endpoint.

![Three OKE workers each host a ClickHouse shard with its own 50 GiB Block Volume. Each shard also connects directly to a shared OCI Object Storage bucket.](docs/clickhouse-oke-architecture.png)

**Follow a write through the diagram.** On each shard, an insert into `demo.events` creates MergeTree data parts on the attached Block Volume. An insert into `demo.object_storage_events` sends the part data to the bucket and keeps the metadata needed to locate it on that shard's Block Volume. Recovery therefore needs both the volume and the corresponding objects. The bucket path in the figure is illustrative. The deployment script generates a separate prefix for each installation.

**What changes with automated tiering?** The three-shard layout stays the same. New parts of `demo.telemetry` start on Block Volume. When a part meets the five-minute movement rule, ClickHouse can move it to Object Storage in the background. The demo checks active parts in `system.parts` to show where they reside and reads both older and newer telemetry through the same table. The five-minute interval makes movement observable during the demo.

## Use Codex

Clone this repository, open its root in Codex, and ask:

> Use $clickhouse-oke to plan all three storage scenarios on my OKE cluster. Check prerequisites, show the target and expected resources, and wait for approval before applying.

For an existing demo, ask: “Use $clickhouse-oke to inspect my populated deployment and report placement using read-only checks.” The [deployment workflow](.agents/skills/clickhouse-oke/SKILL.md) uses the same Bash commands as the manual quickstart. The Bash implementation has live validation; the new Codex workflow has not been exercised end to end against OKE.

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

## Live validation

On November 29, 2026, all three scenarios ran on one Enhanced OKE cluster with three AMD64 workers, one Altinity operator, two namespaces and six bound 50 GiB volumes. Each installation used a separate prefix in one private Standard bucket.

| Scenario | Recorded observation |
|---|---|
| Block Volume | Each shard returned 200,000 rows with nonempty payloads. Active parts accounted for all 600,000 rows on the hot disk across three shards. |
| Object Storage | Each shard returned 10,000 rows with nonempty payloads. Active parts accounted for all 30,000 rows on the object disk. All nine independent-storage checks passed. |
| Automated tiering | Each shard recorded a successful `MovePart` for 10,000 historical rows. All three checksums matched before and after movement. During the mixed-tier window, 30,000 historical rows were on Object Storage and 30,000 recent rows were on Block Volume across the three shards. |

These results demonstrate placement and query integrity. Each shard has one replica. Availability, production sizing, cost and latency require workload-specific testing. Both cleanup inventories were exercised on the combined deployment; the cluster was retained.

## If you need a new OKE cluster

The quickstart starts with an existing cluster. For repeatable infrastructure provisioning, the [OCI Terraform OKE module](https://github.com/oracle-terraform-modules/terraform-oci-oke) supports Enhanced OKE, managed worker pools and either new or existing networking. Evaluate a pinned module release against your tenancy's IAM, subnet capacity, endpoint access, regional quotas and cost requirements. Select three AMD64 managed workers and verify Block Volume CSI and private Standard bucket access before starting the Bash quickstart.

Terraform adds control-plane, network and worker lifecycle decisions to the deployment. Review its plan separately and approve the infrastructure cost before applying. This repository has no live validation of that provisioning path.

<a id="destructive-cleanup--new-disposable-installations-only"></a>

**Cleanup.** Check the target environment and backups before removing volumes or objects. [Independent-storage cleanup](independent-storage/README.md#destructive-cleanup--new-disposable-installations-only) · [Tiering cleanup](automated-tiering/README.md#cleanup)

[License](LICENSE) · [Independent-storage notices](THIRD_PARTY_NOTICES.md) · [Tiering notices](automated-tiering/THIRD_PARTY_NOTICES.md)
