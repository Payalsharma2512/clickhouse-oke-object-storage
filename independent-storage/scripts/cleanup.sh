#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."
source scripts/lib/target.sh
resolve_target existing independent-storage
source scripts/lib/cleanup-inventory.sh
show_cleanup_inventory clickhouse-storage-target
exit 2
