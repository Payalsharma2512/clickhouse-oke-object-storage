#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "$0")/target.sh" existing
exec "${TIERING_PYTHON:-python3}" -c 'import sys; sys.path.insert(0,"scripts"); import telemetry; telemetry.health()'
