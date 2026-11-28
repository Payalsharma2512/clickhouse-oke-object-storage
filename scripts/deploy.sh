#!/usr/bin/env bash
set -eu
for key in DEMO_TARGET_FILE OBJECT_STORAGE_ENV_FILE ALTINITY_BUNDLE_FILE; do
  if [[ -n ${!key:-} && ${!key} != /* ]]; then export "$key=$PWD/${!key}"; fi
done
if [[ -z ${OBJECT_STORAGE_ENV_FILE:-} && -f oci/object-storage.env ]]; then
  export OBJECT_STORAGE_ENV_FILE="$PWD/oci/object-storage.env"
fi
exec bash "$(dirname "$0")/../independent-storage/scripts/deploy.sh" "$@"
