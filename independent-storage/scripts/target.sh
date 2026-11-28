#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/lib/target.sh
resolve_target existing independent-storage
printf '%s\n' "$NAMESPACE"
