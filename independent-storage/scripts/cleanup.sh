#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."
namespace=$(bash scripts/target.sh)
echo "Selected namespace: $namespace" >&2
echo 'Cleanup disabled: preserve the working deployment, shared operator/CRDs, PVCs, and OCI data.' >&2
echo 'Any future cleanup needs a separately reviewed list of the new resources to remove.' >&2
exit 2
