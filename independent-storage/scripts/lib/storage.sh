#!/usr/bin/env bash
# The private input is data, never shell code.
read_storage() {
  OBJECT_STORAGE_ENV_FILE=${OBJECT_STORAGE_ENV_FILE:-oci/object-storage.env}
  [[ -r $OBJECT_STORAGE_ENV_FILE ]] || target_error "Configure oci/object-storage.env first."
  local key lines endpoint
  for key in OBJECT_STORAGE_ENDPOINT OBJECT_STORAGE_REGION OBJECT_STORAGE_ACCESS_KEY OBJECT_STORAGE_SECRET_KEY; do
    lines=$(grep -c "^$key=" "$OBJECT_STORAGE_ENV_FILE" || true)
    [[ $lines == 1 ]] && grep -Eq "^$key=[^<>[:space:]]+[[:space:]]?$" "$OBJECT_STORAGE_ENV_FILE" ||
      target_error "Expected one configured $key."
  done
  endpoint=$(sed -n 's/^OBJECT_STORAGE_ENDPOINT=//p' "$OBJECT_STORAGE_ENV_FILE" | tr -d '\r')
  region=$(sed -n 's/^OBJECT_STORAGE_REGION=//p' "$OBJECT_STORAGE_ENV_FILE" | tr -d '\r')
  local pattern='^https://([a-zA-Z0-9-]+)\.compat\.objectstorage\.([a-z0-9-]+)\.([a-zA-Z0-9.-]+)/([a-zA-Z0-9._-]+)(/[^?#[:space:]]*)?$'
  [[ $endpoint =~ $pattern ]] || target_error "Expected an OCI S3-compatible bucket URL."
  [[ ${BASH_REMATCH[3]} == oraclecloud.com ]] || target_error "Expected an OCI oraclecloud.com endpoint."
  object_namespace=${BASH_REMATCH[1]}
  bucket=${BASH_REMATCH[4]}
  bucket_url="https://$object_namespace.compat.objectstorage.${BASH_REMATCH[2]}.${BASH_REMATCH[3]}/$bucket"
  [[ $region == "${BASH_REMATCH[2]}" ]] || target_error "Endpoint and region differ."
  storage_args=(--namespace-name "$object_namespace" --bucket-name "$bucket" --region "$region")
}
prepare_storage() {
  # One flat random directory per install, including when reading an old prefixed URL.
  local nonce
  nonce=$(openssl rand -hex 24)
  [[ $nonce =~ ^[0-9a-f]{48}$ ]] || target_error "Prefix allocation failed."
  prefix="clickhouse-$nonce/"
  oci os object list "${storage_args[@]}" --prefix "$prefix" --limit 1 --output json |
    jq -e 'type=="object" and
      ((has("data") and .data==[]) or
       (has("data") == false and .prefixes==[])) and
      ((has("prefixes") == false) or .prefixes==[])' >/dev/null ||
    target_error "Cannot confirm an unused installation prefix."
  secret_input=$(mktemp)
  trap 'rm -f "$secret_input"' EXIT
  case "$(uname -s)" in MINGW*|MSYS*) secret_input=$(cygpath -m "$secret_input") ;; esac
  sed -nE 's/\r$//; /^OBJECT_STORAGE_(REGION|ACCESS_KEY|SECRET_KEY)=/p' "$OBJECT_STORAGE_ENV_FILE" > "$secret_input"
  printf '\nOBJECT_STORAGE_ENDPOINT=%s/%s\n' "$bucket_url" "$prefix" >> "$secret_input"
}
record_storage() {
  kubectl create configmap "${1:-clickhouse-storage-target}" -n "$NAMESPACE" \
    --from-literal=bucket="$bucket" --from-literal=prefix="$prefix" \
    --from-literal=region="$region" --from-literal=objectNamespace="$object_namespace"
}
