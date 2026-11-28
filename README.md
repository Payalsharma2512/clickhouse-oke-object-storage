# ClickHouse storage on Oracle Kubernetes Engine

Choose a table’s storage destination or let ClickHouse move older telemetry parts while SQL continues to read the same table. These examples were validated on two separate OKE deployments.

| Scenario | Table and policy | Implementation |
|---|---|---|
| 1. Block Volume | `demo.events` on `hot_policy` | [Independent storage](independent-storage/README.md) |
| 2. Object Storage | `demo.object_storage_events` on `oci_object_storage_policy` | [Independent storage](independent-storage/README.md) |
| 3. Automated tiering | `demo.telemetry` on `hot_cold_policy` with a five-minute movement TTL | [Automated tiering](automated-tiering/README.md) |

```bash
git clone https://github.com/Payalsharma2512/clickhouse-oke-object-storage.git
cd clickhouse-oke-object-storage
```

From the clone root, enter **one** implementation directory and follow its README. Each has its own deployment target, prerequisites and credential inputs. Existing independent-storage commands also work from the repository root.

Both implementations use the selected Kubernetes context. New installations save their namespace locally and their bucket and prefix in a namespaced ConfigMap. The root scripts forward to independent storage and use its saved target. The root `k8s/` files retain the original manifest names for existing consumers. Use the deployment script to render manifests for a new installation.

From either implementation directory, configure the four values and deploy to the selected Kubernetes context.

```bash
umask 077
cp oci/object-storage.env.example oci/object-storage.env
vi oci/object-storage.env
bash scripts/deploy.sh plan
ALLOW_NEW_RESOURCES=yes bash scripts/deploy.sh apply
bash scripts/verify.sh
```

Infrastructure verification is read-only and works before loading data. In `independent-storage`, run `bash scripts/rehearse.sh` once to load the example tables, then `bash scripts/demo.sh` to inspect them. In `automated-tiering`, run `bash scripts/demo.sh` to insert telemetry and observe TTL movement, then `bash scripts/demo.sh --read-only` to inspect a completed run.

<a id="destructive-cleanup--new-disposable-installations-only"></a>

**Cleanup.** Check the target environment and backups before removing volumes or objects. [Independent-storage cleanup](independent-storage/README.md#destructive-cleanup--new-disposable-installations-only) · [Tiering cleanup](automated-tiering/README.md#cleanup)

[License](LICENSE) · [Independent-storage notices](THIRD_PARTY_NOTICES.md) · [Tiering notices](automated-tiering/THIRD_PARTY_NOTICES.md)
