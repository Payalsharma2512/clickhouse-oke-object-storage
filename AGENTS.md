# Working with ClickHouse on OKE

For customer deployments, use the [repository deployment skill](.agents/skills/clickhouse-oke/SKILL.md). Start from the customer's objective: inspect an existing installation, plan a new one, run a demonstration, or inventory resources for cleanup.

Run commands inside the selected implementation directory. The root scripts target independent storage. Both implementations have a `demo.sh`, and their write behavior differs. For all three scenarios on one clean cluster, follow the [combined installation order](README.md#run-all-three-scenarios-on-one-dedicated-cluster).

The Bash scripts own target selection, manifest rendering, storage configuration and validation. Use their entry points and preserve their guards. Keep credentials in the customer's local configuration and raw infrastructure inventory out of shared transcripts or Git. Scope approval to the named target and operation before creating resources, changing a cluster, writing sample data or deleting anything.

For repository changes, distinguish historical [live validation](README.md#live-validation) from checks performed on the current change. Use the implementation guides for test commands and operational limits.
