#!/usr/bin/env bash
cd "$(dirname "$0")/.." || exit 1
if [[ -n ${DEMO_TARGET_FILE:-} && $DEMO_TARGET_FILE != /* ]]; then
  export DEMO_TARGET_FILE="$PWD/$DEMO_TARGET_FILE"
fi
exec bash "independent-storage/scripts/rehearse.sh" "$@"
