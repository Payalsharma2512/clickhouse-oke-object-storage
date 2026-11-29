#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "$0")/target.sh" existing
source ../independent-storage/scripts/lib/cleanup-inventory.sh
show_cleanup_inventory tiering-bucket
exit 2
