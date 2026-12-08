"""Offline check of the authenticated tiering query transport."""
import os
import subprocess
import unittest
from unittest.mock import patch

os.environ.setdefault("NAMESPACE", "offline")
os.environ.setdefault("TARGET_CONTEXT", "offline")

from telemetry import query


class QueryTests(unittest.TestCase):
    @patch("telemetry.subprocess.run")
    def test_read_uses_secret_backed_client(self, run):
        run.return_value = subprocess.CompletedProcess([], 0, '{"rows":1}\n', "")
        self.assertEqual(query("shard-0", "SELECT {n:UInt64} AS rows", n=1), [{"rows": 1}])
        args = run.call_args.args[0]
        self.assertIn("exec", args)
        self.assertIn("--config-file=/etc/clickhouse-demo/client.xml", args)
        self.assertIn("--param_n=1", args)
        self.assertNotIn("--password", args)
        self.assertEqual(args[args.index("--readonly") + 1], "2")
        self.assertEqual(run.call_args.kwargs["input"], "SELECT {n:UInt64} AS rows FORMAT JSONEachRow")

    @patch("telemetry.subprocess.run")
    def test_write_and_sanitized_error(self, run):
        run.return_value = subprocess.CompletedProcess([], 0, "", "")
        self.assertEqual(query("shard-0", "CREATE DATABASE demo", write=True), [])
        args = run.call_args.args[0]
        self.assertEqual(args[args.index("--readonly") + 1], "0")
        self.assertEqual(run.call_args.kwargs["input"], "CREATE DATABASE demo")
        run.side_effect = subprocess.CalledProcessError(1, [], stderr="private diagnostic")
        with self.assertRaisesRegex(RuntimeError, "^Authenticated ClickHouse query failed on shard-0$"):
            query("shard-0", "SELECT 1")


if __name__ == "__main__":
    unittest.main()
