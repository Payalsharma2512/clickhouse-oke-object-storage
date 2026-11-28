#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "$0")/target.sh"
exec "${TIERING_PYTHON:-python3}" -u scripts/telemetry.py "$@"
