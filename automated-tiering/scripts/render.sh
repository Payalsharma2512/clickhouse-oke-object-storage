#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
source ../independent-storage/scripts/lib/target.sh
NAMESPACE=${NAMESPACE:-clickhouse-tiering}
valid_namespace "$NAMESPACE"
[[ $NAMESPACE != clickhouse-demo ]] || target_error "Protected namespace."
dir="build/$NAMESPACE"
mkdir -p "$dir"
work=$(mktemp -d "$dir/.operator.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
if [[ -n ${ALTINITY_BUNDLE_FILE:-} ]]; then
  cp "$ALTINITY_BUNDLE_FILE" "$work/upstream.yaml"
else
  curl -fsSL --retry 2 -o "$work/upstream.yaml" https://raw.githubusercontent.com/Altinity/clickhouse-operator/0.26.3/deploy/operator/clickhouse-operator-install-bundle.yaml
fi
(cd "$work" && echo 'be2463c884b04376c7f1fe211b2fba60a0d13a9585911e9b25147b90d6a4e952  upstream.yaml' | sha256sum -c --status -)
if [[ -n ${INDEPENDENT_STORAGE_NAMESPACE:-} ]]; then
  valid_namespace "$INDEPENDENT_STORAGE_NAMESPACE"
  [[ $INDEPENDENT_STORAGE_NAMESPACE != "$NAMESPACE" && $INDEPENDENT_STORAGE_NAMESPACE != clickhouse-demo ]] ||
    target_error "Select a distinct, unprotected independent-storage namespace."
fi
awk -v ns="$NAMESPACE" -v second="${INDEPENDENT_STORAGE_NAMESPACE:-}" -f scripts/render-operator.awk "$work/upstream.yaml" >"$dir/operator.yaml"
for manifest in namespace storageclasses clickhouse; do
  sed "s/INSTALL_NAMESPACE/$NAMESPACE/g" "k8s/$manifest.yaml" > "$dir/$manifest.yaml"
done
sed "s/INSTALL_NAMESPACE/$NAMESPACE/g; s/INSTALL_CHI/telemetry/g; s/INSTALL_OPERATOR_NAMESPACE/$NAMESPACE/g" \
  ../independent-storage/k8s/network-policy.yaml > "$dir/network-policy.yaml"
printf '%s\n' "$dir"
