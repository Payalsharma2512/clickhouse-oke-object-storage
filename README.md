# ClickHouse on Oracle Kubernetes Engine: Block Storage, Object Storage, and Automated Tiering

Analytical and observability workloads often query data of different ages. A product analytics dashboard might read today's events, while an investigation needs months of service history. On Oracle Kubernetes Engine (OKE), a ClickHouse storage policy lets you choose where each table's data lives. Store a dataset on OCI Block Volume, write it directly to OCI Object Storage, or move older data to Object Storage while keeping the full history queryable through one table.

Read the [Oracle Cloud Infrastructure blog walkthrough](https://blogs.oracle.com/cloud-infrastructure/clickhouse-oke-block-object-tiering) for the architecture, deployment steps, and validation results for all three storage scenarios.

## Choose a storage policy

| Customer use case | Table and policy | Implementation |
|---|---|---|
| Keep an active events dataset on each shard's attached Block Volume | `demo.events` on `hot_policy` | [Independent storage](independent-storage/README.md) |
| Give a separate dataset object-backed storage from its first insert | `demo.object_storage_events` on `oci_object_storage_policy` | [Independent storage](independent-storage/README.md) |
| Keep recent telemetry on Block Volume and query older telemetry from Object Storage through the same table | `demo.telemetry` on `hot_cold_policy` with a five-minute movement TTL | [Automated tiering](automated-tiering/README.md) |

- **[Bash-based deployment](#deploy-one-example-with-bash).** From OCI Cloud Shell, configure the storage inputs and run the provided Bash scripts directly to preview, deploy, and validate ClickHouse on OKE.
- **[Codex-assisted deployment](#use-codex).** Use the repository's Codex workflow to orchestrate those same scripts. Codex guides you through prerequisite checks, configuration, deployment, validation, and troubleshooting.

Bash provides the deployment automation for both options. Both use the same Kubernetes manifests, storage configurations, SQL workloads, and validation scripts. The Bash deployment workflow and all three storage scenarios passed [live validation on OCI](#live-validation). The Codex workflow passed local checks and an offline walkthrough of read-only inspection. End-to-end validation of the Codex-assisted deployment on OCI is still pending.

## Solution Architecture

Each installation runs three independent ClickHouse shards, one per OKE worker, managed by the Altinity operator. Each shard has its own 50 GiB Block Volume and can reach a private Standard Object Storage bucket through the OCI S3-compatible API. The numbered paths show how each storage policy places data.

![Three ClickHouse shards on OKE with three storage paths: writes to attached Block Volumes, direct writes to a private Object Storage bucket, and age-based movement from Block Volume to the bucket.](docs/clickhouse-oke-architecture.png)

1. **Block Volume.** Inserts into `demo.events` create MergeTree data parts on the shard's attached volume.
2. **Direct Object Storage.** Inserts into `demo.object_storage_events` write part data to the bucket. Each shard keeps the metadata needed to locate its objects on its Block Volume. Recovery requires both the volume and the corresponding objects.
3. **Automated tiering.** New parts of `demo.telemetry` start on Block Volume. A five-minute movement TTL makes older parts eligible to move to Object Storage in the background. SQL reads both tiers through the same table.

## Use Codex

Clone this repository, open its root in Codex, and ask:

> Use $clickhouse-oke to plan all three storage scenarios on my OKE cluster. Check prerequisites, show the target and expected resources, and wait for approval before applying.

For an existing demo, ask: “Use $clickhouse-oke to inspect my populated deployment and report placement using read-only checks.” The [repository workflow](.agents/skills/clickhouse-oke/SKILL.md) lists the steps Codex follows.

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

Use Bash 4+, Git, kubectl, an authenticated OCI CLI, jq, OpenSSL, curl, awk and sha256sum. Tiering also uses Python 3.8+. Confirm three Ready, schedulable AMD64 workers with the OCI Block Volume CSI driver, registry and regional Object Storage connectivity, and permissions to create the documented resources. Prepare a private Standard bucket and an OCI Customer Secret Key pair. Use a cluster that enforces Kubernetes NetworkPolicy and keep the demo service internal.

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

All three storage strategies ran on one Enhanced OKE cluster. The two installations shared three AMD64 workers and one Altinity operator. Each used its own namespace, three 50 GiB volumes and a dedicated prefix in a private Standard bucket.

| Scenario | Recorded observation |
|---|---|
| Block Volume | Each shard returned 200,000 rows with nonempty payloads. Active parts accounted for all 600,000 rows on the hot disk across three shards. |
| Object Storage | Each shard returned 10,000 rows with nonempty payloads. Active parts accounted for all 30,000 rows on the object disk. All nine independent-storage checks passed. |
| Automated tiering | Each shard recorded a successful `MovePart` for 10,000 historical rows. All three checksums matched before and after movement. During the mixed-tier window, 30,000 historical rows were on Object Storage and 30,000 recent rows were on Block Volume across the three shards. |

The cleanup scripts identified each installation's volumes and Object Storage prefix without deleting data. Each shard has one replica. Availability, production sizing, cost and latency require workload-specific testing.

## If you need a new OKE cluster

The ClickHouse quickstart starts with an existing cluster. To create one, follow [Oracle's tutorial for creating an OKE cluster with Terraform](https://docs.oracle.com/en/learn/oke-clstr-trfm/index.html#related-links). For the combined ClickHouse deployment, select an Enhanced OKE cluster with three AMD64 managed workers. Verify Block Volume CSI and access to a private Standard bucket before starting the Bash quickstart.

Terraform adds control-plane, network and worker lifecycle decisions to the deployment. Review its plan separately and approve the infrastructure cost before applying. This repository has no live validation of that provisioning path.

<a id="destructive-cleanup--new-disposable-installations-only"></a>

**Cleanup.** Check the target environment and backups before removing volumes or objects. [Independent-storage cleanup](independent-storage/README.md#destructive-cleanup--new-disposable-installations-only) · [Tiering cleanup](automated-tiering/README.md#cleanup)

[License](LICENSE) · [Independent-storage notices](THIRD_PARTY_NOTICES.md) · [Tiering notices](automated-tiering/THIRD_PARTY_NOTICES.md)

## Local credential and secret scanning

Install [Gitleaks 8.30.1](https://github.com/gitleaks/gitleaks/releases/tag/v8.30.1), verify the release archive checksum, and put it on `PATH`. Use Bash (Git Bash on Windows) to run `git config --local core.hooksPath .githooks` from this checkout. If you have another hook configured, chain `bash scripts/security/scan.sh staged` into it instead. GitHub Actions checks new commits on pull requests and pushes.

Run `bash scripts/security/scan.sh staged` to check what is ready to commit or `bash scripts/security/scan.sh files` for a local file scan. The scanner reports status without printing matched text. When it blocks a commit, inspect the staged changes privately and move real credentials to your approved credential store. Keep generated diagnostics and credential-bearing files local and sanitize evidence before sharing it.

Keep OCI CLI profiles, signing keys and kubeconfigs outside the checkout. Provision a dedicated, least-privilege OCI Object Storage Customer Secret Key only where the S3 compatibility API requires one, and store it in an approved secret store such as OCI Vault. Copy the example into an ignored local file, populate it securely, and point `OBJECT_STORAGE_ENV_FILE` at that file. The deployment creates the Kubernetes Secret used by the storage configuration. Keep access keys, PAR URLs and generated Secret manifests out of documentation and deployment bundles.

Fresh operator installation requires OpenSSL. The deployment creates a namespace-local `clickhouse-operator` Secret with a generated password. Keep that Secret when upgrading an installation, and rotate exposed legacy operator defaults through your approved procedure. Reuse mode uses the existing operator configuration.

Fresh demo installations generate separate database credentials and apply a namespace-scoped ingress policy. Enable Kubernetes NetworkPolicy enforcement on the target cluster. Both walkthroughs use Kubernetes pod exec with a Secret-backed in-pod client. Existing installations require a separately authorized rollout to receive the new settings.

For manual commands in the published walkthrough, add `--config-file=/etc/clickhouse-demo/client.xml` to every in-pod `clickhouse-client` invocation. The [independent-storage walkthrough](independent-storage/README.md) shows the authenticated commands. The demo scripts already select this configuration.
