# Capture the nine figures for Part 2

Figures 1 and 4 are diagrams, Figure 7 is an OCI Console capture, and the other six are Cloud Shell captures. Use the figure numbers and captions below in the editorial article. Keep Payal Sharma’s real Cloud Shell prompt, command and returned rows visible. Mask private node addresses and resource identifiers consistently across captures so the worker-to-pod mapping remains visible.

## Prepare two Cloud Shell terminals

Use two Bash terminals on the same Cloud Shell machine in Ashburn. In both, enter the repository and select the OCI-generated kubeconfig for the dedicated cluster. For Payal’s existing validated session directory, the exact commands are:

```bash
cd "$HOME/clickhouse-tiering-run.GOmZp2Rx/clickhouse-oke-hot-cold-tiering" &&
export KUBECONFIG="$PWD/../kubeconfig"
export OCI_CLI_REGION=us-ashburn-1
```

For your own checkout, use its root and the dedicated cluster kubeconfig from OKE **Access cluster**. Do not display kubeconfig or secret contents. The demo authenticates to OCI and Kubernetes using the Cloud Shell identity. The manifest sets an empty password for the loopback-only ClickHouse `default` user. Limit Kubernetes pod port-forward permission to trusted identities.

In **terminal B**, open three loopback HTTP forwards. This is the connection path used by `scripts/telemetry.py`. Fixed local ports make it easy to select a particular shard. Use a fresh terminal B with these ports free. Wait for each tunnel to report ready.

```bash
for shard in 0 1 2; do
  kubectl -n clickhouse-tiering port-forward --address 127.0.0.1 \
    "pod/chi-telemetry-demo-${shard}-0-0" "$((18123 + shard)):8123" \
    >"${TMPDIR:-/tmp}/clickhouse-forward-$$-$shard.log" 2>&1 &
done
for port in 18123 18124 18125; do
  printf 'Shard %s: ' "$((port - 18122))"
  curl --noproxy '*' -fsS --retry-connrefused --retry 8 --retry-delay 1 \
    "http://127.0.0.1:$port/ping" || break
done
```

Continue when all three endpoints return `Ok.` and the three jobs are running (`jobs -l`). Ports 18123, 18124 and 18125 address shards 1, 2 and 3, respectively. Leave B open while using the SQL blocks below. Closing the forwards ends these local connections.

## Capture order for a new run

1. Capture Figures 2 and 3 in B. Then start the Figure 9 lifecycle command **once** in terminal A.
2. As soon as A prints `Run <number>`, enter that number in B using the following command. When A prints `Waiting for automatic five-minute TTL movement`, run the Figure 9 historical checksum SQL in B to capture the hot baseline.
3. Keep the Figure 6 command ready in B. **Run it immediately when A prints `Active storage placement for demo.telemetry`.** By that point all three recent inserts have finished. Capture Figure 6 first, then Figure 8 if you want its records to correspond to the live mixed placement. The recent batch becomes eligible five minutes after its own insert. Background scheduling determines the actual move time.
4. After the move, capture Figure 5, rerun the Figure 9 checksum SQL for the same run, and capture A’s validation result. Figure 7 and the aggregations can be captured later.

```bash
read -rp 'Run ID printed in terminal A: ' RUN_ID
```

For comparison with the article’s existing rows and checksums, use `RUN_ID=1795738805058066` in B. A current query of that run displays its **current** state. Only the saved lifecycle log records its original mixed observation. A new run produces different timestamps, run and partition IDs, and checksums. Keep each before/after comparison within one run.

## Figure 1. Solution architecture

*ClickHouse on Enhanced OKE with dedicated Block Volumes and shared OCI Object Storage, using a combined hot-to-cold storage policy.*

Section 1. Insert the architecture artwork. The repository source image is `diagrams/architecture.png`; the editorial slot names its WebP export `part2-storage-architecture.webp`.

## Figure 2. Deployment health

*Three ClickHouse shards running on separate OKE workers with dedicated persistent storage.*

Section 5. Save as `02-deployment-health.png`. Capture the Ready workers, the three pod-to-worker assignments, and the three Bound claims. The custom columns add the worker and PVC names to the article’s pod check.

```bash
kubectl get nodes
kubectl -n clickhouse-tiering get pods -l clickhouse.altinity.com/chi=telemetry \
  -o 'custom-columns=POD:.metadata.name,READY:.status.containerStatuses[0].ready,WORKER:.spec.nodeName,PVC:.spec.volumes[?(@.name=="hot-data")].persistentVolumeClaim.claimName'
kubectl get pvc -n clickhouse-tiering
```

## Figure 3. Combined storage policy

*The combined ClickHouse storage policy defines the hot and cold storage volumes.*

Section 6. Save as `03-storage-policy.png`. This query shows volume priority, disk membership and both settings on shard 1. The lifecycle script checks the policy on all three.

```bash
curl --noproxy '*' -fsS "http://127.0.0.1:18123/?readonly=2" --data-binary @- <<'SQL'
SELECT volume_name, disks, move_factor, perform_ttl_move_on_insert
FROM system.storage_policies
WHERE policy_name = 'hot_cold_policy'
ORDER BY volume_priority
FORMAT PrettyCompact
SQL
```

## Figure 4. Data lifecycle

*Automatic TTL-based movement from OCI Block Volume to OCI Object Storage while maintaining SQL access through the same ClickHouse table.*

Section 7. Insert the lifecycle artwork. The repository source image is `diagrams/lifecycle.png`; the editorial slot names its WebP export `part2-data-lifecycle.webp`.

## Figure 5. Automatic movement

*Recorded ClickHouse movement events confirm automatic migration of historical telemetry from OCI Block Volume to OCI Object Storage.*

Section 8. Save as `05-automatic-movement.png`. Query the historical partition on each shard after the move. The tested workload uses this filter. If a fresh event has not flushed to the log yet, repeat the read shortly afterward.

```bash
for port in 18123 18124 18125; do
  echo "Shard $((port - 18122))"
  curl --noproxy '*' -fsS "http://127.0.0.1:$port/?readonly=2&param_partition=$((2*RUN_ID+1))" --data-binary @- <<'SQL'
SELECT event_time, part_name, disk_name, rows
FROM system.part_log
WHERE database = 'demo' AND table = 'telemetry'
  AND partition_id = {partition:String} AND event_type = 'MovePart'
ORDER BY event_time DESC LIMIT 3
FORMAT PrettyCompact
SQL
done
```

## Figure 6. Mixed-tier placement

*Recent and historical parts of the same ClickHouse table reside on different storage tiers.*

Section 9. Save as `06-mixed-tier-placement.png`. Query both active partitions per shard in the window described above. The larger partition ID is historical (`cohort=1`), the smaller is recent (`cohort=0`). Capture only when each shard shows 10,000 historical rows on `oci_object_storage` and 10,000 recent rows on `hot`. If the window has passed, use a later fresh run or label the original saved evidence explicitly as **recorded Cloud Shell output, run 1795738805058066**.

```bash
for port in 18123 18124 18125; do
  echo "Shard $((port - 18122))"
  curl --noproxy '*' -fsS "http://127.0.0.1:$port/?readonly=2&param_historical=$((2*RUN_ID+1))&param_recent=$((2*RUN_ID))" --data-binary @- <<'SQL'
SELECT partition_id, disk_name, sum(rows) AS rows
FROM system.parts
WHERE database = 'demo' AND table = 'telemetry' AND active
  AND partition_id IN ({historical:String}, {recent:String})
GROUP BY partition_id, disk_name
ORDER BY partition_id DESC
FORMAT PrettyCompact
SQL
done
```

## Figure 7. ClickHouse objects

*ClickHouse-managed objects in OCI Object Storage.*

Section 9. Save as `07-object-storage.png`. In the Ashburn OCI Console, open **Storage → Buckets → the dedicated private Standard bucket → Objects → clickhouse-tiering/**. Open a populated subdirectory to show ClickHouse-managed objects. The deployment also uses the following lookup to identify the correct bucket:

```bash
kubectl -n clickhouse-tiering get configmap tiering-bucket -o jsonpath='{.data.bucket}{"\n"}'
```

## Figure 8. Telemetry records

*SQL queries return individual telemetry records from both storage tiers.*

Section 10. Save as `08-telemetry-records.png`. Shard 1 matches the article’s sample. Run immediately after Figure 6 to show events while the batches occupy different tiers. The SELECT alone reports logical records; Figure 6 establishes physical placement.

```bash
for cohort in 1 0; do
  echo "Shard 1, cohort $cohort (1 historical, 0 recent)"
  curl --noproxy '*' -fsS "http://127.0.0.1:18123/?readonly=2&param_run=$RUN_ID&param_cohort=$cohort" --data-binary @- <<'SQL'
SELECT event_time, event_id, service_name, host_id, metric_name, metric_value, severity
FROM demo.telemetry
WHERE run_id = {run:UInt64} AND cohort = {cohort:UInt8}
ORDER BY event_id LIMIT 2
FORMAT PrettyCompact
SQL
done
```

### Service and metric aggregates for section 10

Run in B. As in the workload, query each independent shard and sum its counts on the client. This block stops on a failed shard query and prints totals only after receiving all three sets. The output supports Figure 8 and the section 10 text without adding a figure number.

```bash
(
  set -e -o pipefail
  for column in service_name metric_name; do
    printf '\n%s  rows across three shards\n' "$column"
    totals=$(for port in 18123 18124 18125; do
      curl --noproxy '*' -fsS "http://127.0.0.1:$port/?readonly=2&param_run=$RUN_ID" --data-binary \
        "SELECT $column, count() AS n FROM demo.telemetry WHERE run_id={run:UInt64} GROUP BY $column FORMAT TabSeparated" || exit 1
    done)
    printf '%s\n' "$totals" | awk -F '\t' '{n[$1]+=$2} END {for (k in n) print k, n[k]}' | sort
  done
)
```

## Figure 9. Historical integrity and final validation

*End-to-end validation confirms successful data movement, query results, and historical data integrity.*

Section 11. Save as `09-final-validation.png`. In **terminal A**, start this block once at the start of the capture sequence. It writes two batches per shard and uses a fresh log file. Keep the real invocation and final success output available in terminal scrollback.

```bash
set -o pipefail
LOG=$(mktemp "$HOME/tiering-demo.XXXXXXXX")
bash scripts/demo.sh | tee "$LOG"
```

In **terminal B**, run the following SQL twice with the same `RUN_ID`: first during the wait after the initial insert and again after the move. Capture the result rows for each pass. A single after-the-fact checksum cannot establish a before/after comparison.

```bash
for port in 18123 18124 18125; do
  echo "Shard $((port - 18122))"
  curl --noproxy '*' -fsS "http://127.0.0.1:$port/?readonly=2&param_run=$RUN_ID" --data-binary @- <<'SQL'
SELECT count() AS rows, uniqExact(event_id) AS ids,
       countIf(length(payload) > 0) AS payloads,
       sum(cityHash64(tuple(*))) AS checksum
FROM demo.telemetry
WHERE run_id = {run:UInt64} AND cohort = 1
FORMAT PrettyCompact
SQL
done
```

Each shard should return 10,000 rows, IDs and nonempty payloads. Compare each shard with itself. The recorded historical checksums for the article’s run were `8777004512808054402`, `7129495065173628694` and `3202747454594178514` on shards 1, 2 and 3 respectively, both before and after movement.

Capture terminal A’s final validation line following the 60,000-row total and bucket check. To inspect that same completed run, use the printed ID in terminal A:

```bash
read -rp 'Completed run ID: ' RUN_ID
bash scripts/demo.sh --read-only --run-id "$RUN_ID"
```
