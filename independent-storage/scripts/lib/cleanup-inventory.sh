#!/usr/bin/env bash
# Called after resolving namespace and pinning kubectl to the current context.
show_cleanup_inventory() {
  local configmap=$1 claim volume
  printf 'Context: %s\nNamespace: %s\n' "$TARGET_CONTEXT" "$NAMESPACE"
  kubectl get storageclass "oci-bv-$NAMESPACE" -o name
  kubectl get configmap "$configmap" -n "$NAMESPACE" \
    -o 'jsonpath=Bucket: {.data.bucket}{"\n"}Prefix: {.data.prefix}{"\n"}'
  local volumes
  volumes=$(kubectl get pvc -n "$NAMESPACE" \
    -o 'jsonpath={range .items[*]}{.metadata.name}{"\t"}{.spec.volumeName}{"\n"}{end}')
  while IFS=$'\t' read -r claim volume; do
    [[ -n $claim ]] || continue
    printf 'PVC: %s  PV: %s  ' "$claim" "${volume:-pending}"
    if [[ -n $volume ]]; then
      kubectl get pv "$volume" -o 'jsonpath=Volume handle: {.spec.csi.volumeHandle}{"\n"}'
    else
      printf '\n'
    fi
  done <<<"$volumes"
  echo 'Discovery only. Automatic deletion is disabled. Preserve shared networking, operator resources, and recoverable metadata with its objects.'
}
