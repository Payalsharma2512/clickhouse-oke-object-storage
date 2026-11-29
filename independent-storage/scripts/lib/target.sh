#!/usr/bin/env bash
# Source from the implementation directory. The state contains only a namespace.
case "$(uname -s)" in MINGW*|MSYS*) jq() { command jq --binary "$@"; } ;; esac
target_error() { echo "$*" >&2; exit 2; }
valid_namespace() {
  [[ $1 =~ ^[a-z]([a-z0-9-]*[a-z0-9])?$ && ${#1} -le 40 ]] ||
    target_error "Expected a DNS-label namespace of 1-40 characters."
}
default_independent_namespace=clickhouse-clean

resolve_target() {
  local action=$1 implementation=$2 default chi server key matches
  case "$implementation" in
    independent-storage) default=$default_independent_namespace; chi=oke-hot-object-demo ;;
    automated-tiering) default=clickhouse-tiering; chi=telemetry ;;
    *) target_error "Unknown implementation." ;;
  esac
  source "${DEMO_TARGET_FILE:-/dev/null}"
  TARGET_CONTEXT=${CLICKHOUSE_PINNED_CONTEXT:-$(command kubectl config current-context)}
  TARGET_CONTEXT=${TARGET_CONTEXT%$'\r'}
  [[ -n $TARGET_CONTEXT ]] || target_error "Select a Kubernetes context."
  server=$(command kubectl --context="$TARGET_CONTEXT" config view --minify -o jsonpath='{.clusters[0].cluster.server}')
  server=${server%$'\r'}
  [[ -n $server ]] || target_error "Selected context has no API endpoint."
  key=$(printf '%s\0%s\0' "$TARGET_CONTEXT" "$server" | sha256sum)
  target_file="build/targets/${key%% *}.namespace"
  if [[ -z ${NAMESPACE:-} ]]; then
    if [[ -f $target_file ]]; then
      IFS= read -r NAMESPACE < "$target_file" || target_error "Invalid saved target."
    elif [[ $action == deploy ]]; then
      NAMESPACE=$default
    else
      matches=$(command kubectl --context="$TARGET_CONTEXT" get clickhouseinstallations.clickhouse.altinity.com -A -o json |
        jq -er --arg chi "$chi" '[.items[] | select(.metadata.name==$chi) | .metadata.namespace] | if length==1 then .[0] else error("Expected one matching installation. Select NAMESPACE explicitly.") end')
      NAMESPACE=$matches
    fi
  fi
  valid_namespace "$NAMESPACE"
  export NAMESPACE TARGET_CONTEXT
}
# Pin every workload command to the context selected at entry.
kubectl() { command kubectl --context="$TARGET_CONTEXT" "$@"; }
save_target() {
  mkdir -p "$(dirname "$target_file")"
  local temporary
  temporary=$(mktemp "$target_file.XXXXXXXX")
  printf '%s\n' "$NAMESPACE" > "$temporary"
  mv -f "$temporary" "$target_file"
}
