#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
export MSYS2_ARG_CONV_EXCL='*'
case "$(uname -s)" in MINGW*|MSYS*) jq() { command jq --binary "$@"; } ;; esac
source ../independent-storage/scripts/lib/target.sh
resolve_target "${1:-existing}" automated-tiering
if [[ ${BASH_SOURCE[0]} == "$0" ]]; then printf '%s\n' "$NAMESPACE"; fi
