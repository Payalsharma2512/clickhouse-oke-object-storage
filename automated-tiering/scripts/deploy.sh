#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "$0")/target.sh" deploy
[[ $NAMESPACE != clickhouse-demo ]] || target_error "Protected namespace."
echo "Target: $TARGET_CONTEXT / $NAMESPACE. Creates three billable 50 GiB volumes and Object Storage data."
case ${1:-apply} in plan) exit 0 ;; apply) ;; *) target_error "Usage: deploy.sh [plan|apply]" ;; esac
[[ ${ALLOW_NEW_RESOURCES:-} == yes ]] || target_error "Set ALLOW_NEW_RESOURCES=yes after reviewing the plan."
source ../independent-storage/scripts/lib/storage.sh
read_storage
cluster_id=$(kubectl config view --minify -o json | jq -er '
  .users[0].user.exec.args | [.[] | select(startswith("ocid1.cluster."))] | unique | select(length == 1) | .[0]')
cluster_region=$(kubectl config view --minify -o json | jq -r '
  .users[0].user.exec.args | index("--region") as $i | if $i then .[$i+1] else "" end')
region_args=()
[[ -z $cluster_region ]] || region_args=(--region "$cluster_region")
description=$(oci ce cluster get --cluster-id "$cluster_id" "${region_args[@]}")
jq -e '.data | .type=="ENHANCED_CLUSTER" and ."lifecycle-state"=="ACTIVE"' <<<"$description" >/dev/null ||
  target_error "Select an active Enhanced OKE cluster with an OCI-generated kubeconfig."
oci os bucket get --namespace-name "$object_namespace" --name "$bucket" --region "$region" |
  jq -e '.data | ."public-access-type"=="NoPublicAccess" and ."storage-tier"=="Standard"' >/dev/null
existing=$(kubectl get namespace "$NAMESPACE" --ignore-not-found -o name)
sc=$(kubectl get storageclass "oci-bv-$NAMESPACE" --ignore-not-found -o name)
crds=$(kubectl get crd -o name)
[[ -z $existing && -z $sc && $crds != *clickhouse.altinity.com* ]] || target_error "Namespace, StorageClass or Altinity CRDs already exist."
nodes=$(kubectl get nodes -o json)
kubectl get csinodes -o json | jq -e --argjson nodes "$nodes" '
  [.items[] | select(any(.spec.drivers[]; .name=="blockvolume.csi.oraclecloud.com")) | .metadata.name] as $csi |
  [$nodes.items[] | select(.metadata.name as $n | $csi | index($n)) |
   select(.status.nodeInfo.architecture=="amd64" and (.spec.unschedulable!=true) and
   any(.status.conditions[]; .type=="Ready" and .status=="True"))] | length>=3' >/dev/null
dir=$(bash scripts/render.sh)
prepare_storage
kubectl create -f "$dir/namespace.yaml"
save_target
kubectl create secret generic clickhouse-oci-object-storage -n "$NAMESPACE" --from-env-file="$secret_input"
record_storage tiering-bucket
kubectl apply --server-side -f - <"$dir/operator.yaml"
kubectl wait --for=condition=Established crd/clickhouseinstallations.clickhouse.altinity.com --timeout=2m
kubectl rollout status -n "$NAMESPACE" deployment/clickhouse-operator --timeout=5m
kubectl create -f "$dir/storageclasses.yaml" -f "$dir/clickhouse.yaml"
for ((attempt=0;attempt<90;attempt++)); do
  pods=$(kubectl get pods -n "$NAMESPACE" -l clickhouse.altinity.com/chi=telemetry -o name)
  if [[ $(grep -c '^pod/' <<<"$pods") == 3 ]]; then
    kubectl wait --for=condition=Ready -n "$NAMESPACE" -l clickhouse.altinity.com/chi=telemetry pod --timeout=10m
    exit 0
  fi
  sleep 10
done
echo 'Timed out waiting for three telemetry pods.' >&2; exit 1
