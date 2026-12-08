#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/lib/target.sh
resolve_target deploy independent-storage
MODE=${OPERATOR_MODE:-auto}
if [[ $MODE == auto ]]; then
  crds=$(kubectl get crd -o name)
  if [[ $crds == *clickhouse.altinity.com* ]]; then MODE=reuse; else MODE=install; fi
fi
[[ "$MODE" == reuse || "$MODE" == install ]] || { echo 'OPERATOR_MODE must be reuse or install'; exit 2; }
for tool in kubectl oci sed grep tr wc dirname mkdir sleep sort; do command -v "$tool" >/dev/null || { echo "Missing $tool"; exit 1; }; done
[[ "${1:-plan}" == plan || "${1:-plan}" == apply ]] || { echo 'Usage: deploy.sh [plan|apply]'; exit 2; }
if [[ "$MODE" == reuse ]]; then
  if [[ -z ${OPERATOR_NAMESPACE:-} ]]; then
    OPERATOR_NAMESPACE=$(kubectl get deployment -A --field-selector metadata.name=clickhouse-operator -o json |
      jq -er '[.items[].metadata.namespace] | if length==1 then .[0] else error("Select OPERATOR_NAMESPACE for reuse") end')
  fi
  valid_namespace "$OPERATOR_NAMESPACE"
else
  OPERATOR_NAMESPACE=$NAMESPACE
fi
out=$(OPERATOR_MODE="$MODE" OPERATOR_NAMESPACE="$OPERATOR_NAMESPACE" bash scripts/render.sh)
echo "Context: $TARGET_CONTEXT; target namespace: $NAMESPACE; operator mode: $MODE; manifests: $out"
echo 'Creates 3 ClickHouse pods, 3 new 50 GiB OCI Block Volumes, and new Object Storage data.'
echo 'No cleanup is performed. Existing namespaces are rejected.'
[[ "${1:-plan}" == apply ]] || exit 0
[[ "${ALLOW_NEW_RESOURCES:-}" == yes ]] || { echo 'Review additional resources and set ALLOW_NEW_RESOURCES=yes after approval'; exit 2; }
source scripts/lib/storage.sh
source scripts/lib/demo-secret.sh
command -v openssl >/dev/null || { echo "Install OpenSSL before deploying ClickHouse"; exit 1; }
if [[ "$MODE" == install ]]; then
  source scripts/lib/operator-secret.sh
fi
read_storage
# API/auth errors are fatal; --ignore-not-found only tolerates genuine absence.
existing=$(kubectl get namespace "$NAMESPACE" --ignore-not-found -o name)
[[ -z "$existing" ]] || { echo 'Refusing to modify an existing namespace; choose a fresh namespace'; exit 1; }
registered=$(kubectl get csinodes -o jsonpath='{range .items[*]}{.spec.drivers[*].name}{"\n"}{end}')
ready_for_bv=$(printf '%s\n' "$registered" | tr -d '\r' | grep -Ec '(^| )blockvolume\.csi\.oraclecloud\.com( |$)' || true)
[[ "$ready_for_bv" -ge 3 ]] || { echo 'Expected OCI Block Volume CSI registration on at least three workers'; exit 1; }
sc=$(kubectl get storageclass "oci-bv-$NAMESPACE" --ignore-not-found -o name)
[[ -z "$sc" ]] || { echo 'StorageClass already exists; refusing to modify it'; exit 1; }
if [[ "$MODE" == reuse ]]; then
  kubectl wait --for=condition=Established crd/clickhouseinstallations.clickhouse.altinity.com --timeout=60s
  kubectl rollout status deployment/clickhouse-operator -n "$OPERATOR_NAMESPACE" --timeout=60s
  echo 'Prerequisite: existing operator must already watch this namespace; it will not be modified.'
else
  crds=$(kubectl get crd -o name)
  [[ "$crds" != *clickhouse.altinity.com* ]] || { echo 'Install mode requires a cluster without existing Altinity CRDs/operators'; exit 1; }
fi
prepare_storage
kubectl create -f "$out/namespace.yaml"
save_target
kubectl create -f "$out/network-policy.yaml"
create_demo_secret "$NAMESPACE"
kubectl create secret generic clickhouse-oci-object-storage -n "$NAMESPACE" --from-env-file="$secret_input"
record_storage
if [[ "$MODE" == install ]]; then
  create_operator_secret "$NAMESPACE"
  kubectl apply --server-side -f "$out/clickhouse-operator.yaml"
  kubectl wait --for=condition=Established crd/clickhouseinstallations.clickhouse.altinity.com --timeout=120s
  kubectl rollout status deployment/clickhouse-operator -n "$NAMESPACE" --timeout=180s
fi
kubectl create -f "$out/storageclasses.yaml"
kubectl create -f "$out/test-workload.yaml"
kubectl create -f "$out/clickhouse.yaml"
deadline=$((SECONDS + 900))
while true; do
  names=$(kubectl get pods -n "$NAMESPACE" -l clickhouse.altinity.com/chi=oke-hot-object-demo -o name)
  count=$(printf '%s\n' "$names" | sed '/^$/d' | wc -l)
  [[ "$count" -eq 3 ]] && break
  (( SECONDS < deadline )) || { echo 'Timed out waiting for three pods; inspect events, no automatic cleanup performed'; exit 1; }
  sleep 5
done
kubectl wait --for=condition=Ready pod -n "$NAMESPACE" -l clickhouse.altinity.com/chi=oke-hot-object-demo --timeout=15m
CLICKHOUSE_PINNED_CONTEXT="$TARGET_CONTEXT" bash scripts/validate.sh infrastructure
