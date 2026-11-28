# Figure inventory and capture guide
All available images can be used as supplied. Figures 12 and 15 have genuine output in the article and need a manual capture only for a terminal image. For each, replace the corresponding text output with the saved image above the existing caption. Preserve Payal Sharma’s actual Cloud Shell prompt, commands and returned rows. Exclude credentials, private addresses and confidential identifiers.
| Figure | Status | File | Section | Timing | Caption |
|---:|---|---|---:|---|---|
| 1 | Available | `diagrams/architecture.png` | 1 | Any time | Two OKE deployments share the three-shard topology. One uses independent table policies. The other uses a movement TTL within each shard’s telemetry table. |
| 2 | Available | `figures/image2.png` | 5 | Operator ready | The operator deployment is ready and both operator pod containers are running. |
| 3 | Available | `figures/worker-placement.png` | 5 | All shards ready | Each ClickHouse pod runs on a distinct Ready worker. |
| 4 | Available | `figures/image3.png` | 5 | Claims bound | Three bound claims provide 50 GiB per shard. |
| 5 | Available | `figures/figure-5-volumes.png` | 5 | After provisioning | The OCI Console lists the three backing block volumes. |
| 6 | Available | `figures/image6.png` | 6 | Policies loaded | Each independent policy selects one disk. |
| 7 | Available | `figures/image7.png` | 7 | After hot load | Each shard returned 200,000 rows from demo.events and reported 200,000 active-part rows on hot. |
| 8 | Available | `figures/image8.png` | 8 | After object load | Each shard returned 10,000 object-backed rows and placed them on oci_object_storage. |
| 9 | Available | `figures/figure-9-objects.png` | 8 | After object load | The OCI Console shows ClickHouse-managed prefixes under the installation’s private bucket prefix. |
| 10 | Available | `figures/image10.png` | 8 | After both loads | Every hot and object-backed row returned a nonempty payload on each shard. |
| 11 | Available | `figures/image11.png` | 8 | After both loads | OCI Cloud Shell reports all nine checks passed for the independent-policy deployment. |
| 12 | Manual capture | `figures/combined-policy.png` | 9 | Any time after deployment | The recorded shard configuration lists hot first and disables TTL moves on insert for cold. |
| 13 | Available, recorded transcript | `automated-tiering/screenshots/01-automatic-movement.png` | 9 | After historical movement | Recorded Cloud Shell output shows hot ingestion followed by a MovePart event for 10,000 rows on each shard. |
| 14 | Available, recorded transcript | `automated-tiering/screenshots/02-mixed-placement.png` | 9 | Recorded interval before recent parts moved | Recorded Cloud Shell output shows recent and historical parts of demo.telemetry on different disks during the observation window. |
| 15 | Manual capture | `figures/telemetry-records.png` | 9 | Any time with the completed run present | Shard 1 returns individual historical and recent telemetry records through the same SQL table. |
| 16 | Available, recorded transcript | `automated-tiering/screenshots/03-validation.png` | 9 | After validation | Recorded Cloud Shell output shows client-summed query results and the final validation of row counts, placement, payloads and historical checksums. |

## Capture the two remaining images
Use OCI Cloud Shell connected to the tiering cluster, with permission to port-forward to its pods. From a clean Bash terminal open the tested loopback forwards. Keep the terminal open for the queries. The historical and recent samples use completed Cloud Shell run `1795738805058066`.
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
export RUN_ID=1795738805058066
```

### Figure 12. Combined policy
Run after deployment. Both volumes are visible on shard 1.

```bash
curl --noproxy '*' -fsS "http://127.0.0.1:18123/?readonly=2" --data-binary @- <<'SQL'
SELECT volume_name, disks, move_factor, perform_ttl_move_on_insert
FROM system.storage_policies
WHERE policy_name = 'hot_cold_policy'
ORDER BY volume_priority
FORMAT PrettyCompact
SQL
```

### Figure 15. Historical and recent records
Run while the completed data is present. The query reads both cohorts through the same table even if the recent cohort has since moved. Figure 14 supplies the historical placement observation.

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

Figures 13, 14 and 16 preserve the original Cloud Shell lifecycle output for the same run. A later placement query can show both cohorts on cold storage. The public tutorial includes the actual placement, movement, checksum and aggregation SQL.
