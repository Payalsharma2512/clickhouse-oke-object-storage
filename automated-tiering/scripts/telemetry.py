"""Run from scripts/demo.sh. Each HTTP connection terminates on one local shard."""
import argparse
import contextlib
import json
import os
import re
import secrets
import subprocess
import threading
import time
from collections import Counter
from pathlib import Path
from queue import Queue
from urllib.error import HTTPError
from urllib.parse import urlencode
from urllib.request import ProxyHandler, Request, build_opener

NS = os.environ["NAMESPACE"]
KUBECTL = ["kubectl", "--context", os.environ["TARGET_CONTEXT"]]
DB = "demo.telemetry"
DISK = "oci_object_storage"
LOCAL = build_opener(ProxyHandler({}))


def cli(*args):
    return json.loads(subprocess.check_output(args, text=True))


def kube(*args):
    return cli(*KUBECTL, "-n", NS, *args, "-o", "json")


def require(ok, message):
    if not ok:
        raise RuntimeError(message)


def ready(obj):
    return any(c["type"] == "Ready" and c["status"] == "True"
               for c in obj["status"].get("conditions", []))


def health():
    pods = sorted(kube("get", "pods", "-l", "clickhouse.altinity.com/chi=telemetry")["items"],
                  key=lambda pod: pod["metadata"]["name"])
    nodes = {n["metadata"]["name"]: n for n in kube("get", "nodes")["items"]}
    used = {p["spec"]["nodeName"] for p in pods}
    require(len(pods) == len(used) == 3 and all(map(ready, pods))
            and all(ready(nodes[n]) for n in used), "Expected three Ready shards on distinct Ready workers")
    operator = kube("get", "deployment", "clickhouse-operator")
    require(operator["status"].get("readyReplicas") == 1, "Operator is unavailable")
    images = [c["image"] for c in operator["spec"]["template"]["spec"]["containers"]]
    require(len(images) == 2 and all(image.endswith(":0.26.3") for image in images),
            "Unexpected operator or metrics exporter image")
    claims = {c["metadata"]["name"]: c for c in kube("get", "pvc")["items"]}
    volumes = {v["metadata"]["name"]: v for v in kube("get", "pv")["items"]}
    attached = set()
    print("ClickHouse deployment health")
    print("Altinity ClickHouse Operator 0.26.3 Ready")
    for i, pod in enumerate(pods, 1):
        vol = next(v for v in pod["spec"]["volumes"] if v["name"] == "hot-data")
        claim = claims[vol["persistentVolumeClaim"]["claimName"]]
        pv = volumes[claim["spec"]["volumeName"]]
        require(claim["status"]["phase"] == "Bound" and claim["status"]["capacity"]["storage"] == "50Gi"
                and pv["spec"]["csi"]["driver"] == "blockvolume.csi.oraclecloud.com", "Unexpected data volume")
        attached.add(pv["spec"]["csi"]["volumeHandle"])
        print(f"Shard {i}  {pod['metadata']['name']}  distinct worker {i} Ready  OCI Block Volume 50Gi")
    require(len(attached) == 3, "Expected three distinct OCI Block Volumes")
    return [p["metadata"]["name"] for p in pods]


@contextlib.contextmanager
def connection(pod):
    with subprocess.Popen([*KUBECTL, "-n", NS, "port-forward", "--address", "127.0.0.1",
                           "pod/" + pod, ":8123"], stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                          text=True, bufsize=1) as proc:
        lines = Queue()
        def drain():
            for line in proc.stdout:
                if "Forwarding from" in line:
                    lines.put(line)
            lines.put("")
        threading.Thread(target=drain, daemon=True).start()
        try:
            match = re.search(r"127\.0\.0\.1:(\d+)", lines.get(timeout=90))
            require(match, "Could not open Kubernetes port-forward to " + pod)
            yield "http://127.0.0.1:" + match.group(1)
        finally:
            proc.terminate()


def query(url, sql, write=False, **params):
    settings = {"readonly": 0 if write else 2, "max_threads": 1,
                "max_insert_threads": 1, "max_execution_time": 45}
    settings.update({"param_" + k: v for k, v in params.items()})
    if not write:
        sql += " FORMAT JSONEachRow"
    req = Request(url + "/?" + urlencode(settings), data=sql.encode())
    try:
        with LOCAL.open(req, timeout=60) as resp:
            return [json.loads(line) for line in resp if line.strip()]
    except HTTPError as error:
        message = error.read().decode(errors="replace")
        raise RuntimeError(re.sub(r"https?://[^\s)]+", "[endpoint]", message)[:600]) from None


def policy(url):
    rows = query(url, """SELECT volume_name, disks, move_factor, perform_ttl_move_on_insert
        FROM system.storage_policies WHERE policy_name='hot_cold_policy' ORDER BY volume_priority""")
    require([(r["volume_name"], r["disks"]) for r in rows] == [("hot", ["hot"]), ("cold", [DISK])]
            and all(float(r["move_factor"]) == 0 for r in rows)
            and not int(rows[1]["perform_ttl_move_on_insert"]), "Unexpected hot_cold_policy")
    disks = query(url, "SELECT name,type FROM system.disks WHERE name IN ('hot','oci_object_storage') ORDER BY name")
    require([r["type"] for r in disks] == ["Local", "ObjectStorage"], "Unexpected physical disks")
    return rows


def signature(url, run, cohort):
    row = query(url, """SELECT count() AS rows, uniqExact(event_id) AS ids,
        countIf(length(payload)>0) AS payloads, sum(cityHash64(tuple(*))) AS checksum
        FROM demo.telemetry WHERE run_id={run:UInt64} AND cohort={cohort:UInt8}""", run=run, cohort=cohort)[0]
    require(all(int(row[k]) == 10000 for k in ["rows", "ids", "payloads"]), "Row, unique ID or payload count differs")
    return str(row["checksum"])


def placement(url, run, cohort):
    return {r["disk_name"]: int(r["rows"]) for r in query(url,
        """SELECT disk_name,sum(rows) AS rows FROM system.parts
        WHERE database='demo' AND table='telemetry' AND active AND partition_id={partition:String}
        GROUP BY disk_name""", partition=str(run * 2 + cohort))}


def show_records(urls, run):
    totals = {"service_name": Counter(), "metric_name": Counter()}
    for shard, url in enumerate(urls, 1):
        for cohort, label in [(1, "historical batch"), (0, "recent batch")]:
            rows = query(url, """SELECT event_time,event_id,service_name,host_id,metric_name,metric_value,severity
               FROM demo.telemetry WHERE run_id={run:UInt64} AND cohort={cohort:UInt8} ORDER BY event_id LIMIT 2""",
                         run=run, cohort=cohort)
            for r in rows:
                print(shard, label, *r.values(), sep="  ")
        for column, counter in totals.items():
            for r in query(url, f"SELECT {column},count() AS n FROM {DB} WHERE run_id={{run:UInt64}} GROUP BY {column}", run=run):
                counter[r[column]] += int(r["n"])
    for col, counts in totals.items():
        print(f"Rows by {col}, summed across three per-shard queries")
        for name in sorted(counts):
            print(f"  {name:<24} {counts[name]:>8}")
        require(sum(counts.values()) == 60000, "Aggregate row count differs")
    print("Total telemetry rows across three independent shards: 60000")


def execute(args):
    pods = health()
    with contextlib.ExitStack() as stack:
        urls = [stack.enter_context(connection(p)) for p in pods]
        print("Combined storage policy")
        for i, url in enumerate(urls, 1):
            ver = query(url, "SELECT version() AS v")[0]["v"]
            require(ver == "25.8.33.6", "Unexpected ClickHouse version")
            print(f"Shard {i}  ClickHouse {ver}", json.dumps(policy(url)))
        if args.read_only and args.run_id:
            run = args.run_id
        elif args.read_only:
            runs = [query(u, "SELECT run_id FROM demo.telemetry GROUP BY run_id HAVING uniqExact(cohort)=2 ORDER BY run_id DESC LIMIT 1") for u in urls]
            require(all(r for r in runs) and len({r[0]["run_id"] for r in runs}) == 1,
                    "No common completed run. Select a completed run with --run-id.")
            run = int(runs[0][0]["run_id"])
        else:
            run = time.time_ns() // 1000000 * 1000 + secrets.randbelow(1000)
        print("Run", run)
        for url in urls:
            if not args.read_only:
                query(url, "CREATE DATABASE IF NOT EXISTS demo", write=True)
                query(url, Path("sql/telemetry.sql").read_text(), write=True)
            ddl = query(url, "SELECT storage_policy,create_table_query FROM system.tables WHERE database='demo' AND name='telemetry'")[0]
            require(ddl["storage_policy"] == "hot_cold_policy" and "TO VOLUME 'cold'" in ddl["create_table_query"] and
                    "toIntervalMinute(5)" in ddl["create_table_query"], "Table TTL or policy differs")
        insert = Path("sql/insert.sql").read_text()
        if not args.read_only:
            print("Initial ingestion and placement on OCI Block Volume")
            for i, url in enumerate(urls, 1):
                query(url, insert, write=True, run=run, cohort=1, shard=i)
            baseline = [signature(u, run, 1) for u in urls]
            for i,u in enumerate(urls):
                state=placement(u,run,1)
                require(state=={"hot":10000}, "First batch was not wholly on hot")
                print(f"Shard {i+1}  demo.telemetry  {state}  checksum {baseline[i]}")
            print("Waiting for automatic five-minute TTL movement", flush=True)
            deadline=time.monotonic()+1200
            while [placement(u,run,1) for u in urls] != [{DISK:10000}] * len(urls):
                require(time.monotonic()<deadline, "Timed out waiting for automatic TTL movement")
                time.sleep(10)
            require(baseline==[signature(u,run,1) for u in urls], "Historical checksum changed during movement")
            print("Historical data moved automatically. All three historical checksums match.")
            for i, url in enumerate(urls, 1):
                deadline = time.monotonic() + 60
                while True:
                    moves = query(url, """SELECT event_time,part_name,disk_name,rows FROM system.part_log
                        WHERE database='demo' AND table='telemetry' AND partition_id={partition:String}
                        AND event_type='MovePart' AND error=0 AND disk_name={disk:String} AND rows>0
                        ORDER BY event_time DESC LIMIT 3""", partition=str(run*2+1), disk=DISK)
                    if moves:
                        break
                    require(time.monotonic() < deadline, f"No successful cold MovePart recorded on shard {i}")
                    time.sleep(2)
                for row in moves:
                    print(f"Shard {i} MovePart", *row.values(), sep="  ")
            for i,url in enumerate(urls,1):
                query(url, insert, write=True, run=run,cohort=0,shard=i)
        print("Active storage placement for demo.telemetry")
        for i,url in enumerate(urls,1):
            for cohort in (1,0):
                state=placement(url,run,cohort)
                require(sum(state.values())==10000 and set(state)<= {"hot",DISK}, "Unexpected parts")
                if not args.read_only:
                    require(state=={DISK if cohort else "hot":10000}, "Mixed-tier window not observed")
                print(f"Shard {i}  {'historical' if cohort else 'recent'} batch  {state}  checksum {signature(url,run,cohort)}")
        print("Telemetry records from the same table")
        show_records(urls,run)
        target = kube("get", "configmap", "tiering-bucket")["data"]
        location = ["--namespace-name", target["objectNamespace"], "--region", target["region"]] if "objectNamespace" in target else []
        objects=cli("oci","os","object","list","--bucket-name",target["bucket"],*location,"--prefix",target.get("prefix", "clickhouse-tiering/"),"--limit","1")
        require(objects.get("data"), "No ClickHouse-managed object found beneath the bucket prefix")
        print("Dedicated bucket prefix contains ClickHouse objects.")
        print("Read-only inspection passed." if args.read_only else "End-to-end validation passed: 60,000 rows, payloads, placement and historical checksums verified.")


if __name__=="__main__":
    parser=argparse.ArgumentParser(description="Append two batches per shard and observe automatic TTL movement, or inspect an existing run.")
    parser.add_argument("--read-only",action="store_true")
    parser.add_argument("--run-id",type=int)
    args=parser.parse_args()
    if args.run_id and not args.read_only:
        parser.error("--run-id is for read-only inspection")
    execute(args)
