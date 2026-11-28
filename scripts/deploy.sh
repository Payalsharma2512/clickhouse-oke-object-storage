#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "$0")/target.sh"
: "${OBJECT_STORAGE_ENV_FILE:?Set OBJECT_STORAGE_ENV_FILE to the private four-line input file}"
test -r "$OBJECT_STORAGE_ENV_FILE"
endpoint=$(sed -n 's/^OBJECT_STORAGE_ENDPOINT=//p' "$OBJECT_STORAGE_ENV_FILE" | tr -d '\r')
[[ "$endpoint" == https://*.compat.objectstorage.*.oraclecloud.com/*/clickhouse-tiering/ ]]
bucket=${endpoint%/clickhouse-tiering/}; bucket=${bucket##*/}
oci os bucket get --name "$bucket" | jq -e --arg comp "$(jq -r '.data."compartment-id"' <<<"$description")" \
  '.data | ."public-access-type"=="NoPublicAccess" and ."storage-tier"=="Standard" and ."compartment-id"==$comp' >/dev/null
kubectl get nodes -o json | jq -e '[.items[] | select(.status.nodeInfo.architecture=="amd64" and any(.status.conditions[]; .type=="Ready" and .status=="True"))] | length==3' >/dev/null
kubectl get csinodes -o json | jq -e '[.items[] | select(any(.spec.drivers[]; .name=="blockvolume.csi.oraclecloud.com"))] | length==3' >/dev/null
dir=$(mktemp -d); trap 'rm -rf "$dir"' EXIT
if [[ -n ${ALTINITY_BUNDLE_FILE:-} ]]; then
  cp "$ALTINITY_BUNDLE_FILE" "$dir/upstream.yaml"
else
  curl -fsSL --retry 2 -o "$dir/upstream.yaml" https://raw.githubusercontent.com/Altinity/clickhouse-operator/0.26.3/deploy/operator/clickhouse-operator-install-bundle.yaml
fi
(cd "$dir" && echo 'be2463c884b04376c7f1fe211b2fba60a0d13a9585911e9b25147b90d6a4e952  upstream.yaml' | sha256sum -c -)
awk -v ns="$namespace" -f scripts/render-operator.awk "$dir/upstream.yaml" >"$dir/operator.yaml"
kubectl apply -f k8s/namespace.yaml
kubectl create secret generic clickhouse-oci-object-storage -n "$namespace" --from-env-file="$OBJECT_STORAGE_ENV_FILE" --dry-run=client -o yaml | kubectl apply --server-side -f -
kubectl create configmap tiering-bucket -n "$namespace" --from-literal=bucket="$bucket" --dry-run=client -o yaml | kubectl apply -f -
kubectl apply --server-side -f - <"$dir/operator.yaml"
kubectl wait --for=condition=Established crd/clickhouseinstallations.clickhouse.altinity.com --timeout=2m
kubectl rollout status -n "$namespace" deployment/clickhouse-operator --timeout=5m
kubectl apply -f k8s/storageclasses.yaml -f k8s/clickhouse.yaml
for ((attempt=0;attempt<90;attempt++)); do
  pods=$(kubectl get pods -n "$namespace" -l clickhouse.altinity.com/chi=telemetry -o name)
  if [[ $(grep -c '^pod/' <<<"$pods") == 3 ]]; then
    kubectl wait --for=condition=Ready -n "$namespace" -l clickhouse.altinity.com/chi=telemetry pod --timeout=10m
    exit 0
  fi
  sleep 10
done
echo 'Timed out waiting for three telemetry pods.' >&2; exit 1
