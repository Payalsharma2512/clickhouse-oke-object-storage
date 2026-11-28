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

[Read the technical tutorial](BLOG.md) · [View the architecture](diagrams/architecture.svg) · [Figure inventory and screenshot commands](SCREENSHOTS.md)

<a id="destructive-cleanup--new-disposable-installations-only"></a>

**Cleanup.** Check the target environment and backups before removing volumes or objects. [Independent-storage cleanup](independent-storage/README.md#destructive-cleanup--new-disposable-installations-only) · [Tiering cleanup](automated-tiering/README.md#cleanup)

[License](LICENSE) · [Independent-storage notices](THIRD_PARTY_NOTICES.md) · [Tiering notices](automated-tiering/THIRD_PARTY_NOTICES.md)
