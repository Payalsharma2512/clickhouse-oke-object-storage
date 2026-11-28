#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "$0")/target.sh" existing
echo "Cleanup disabled for $TARGET_CONTEXT / $NAMESPACE. Review the namespace, volume handles and dedicated prefix before approving a teardown." >&2
exit 2
