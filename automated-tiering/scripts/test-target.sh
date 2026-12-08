#!/usr/bin/env bash
# Exercise deployment and target selection with an isolated checkout and fake APIs.
set -euo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/automated-tiering" "$tmp/independent-storage/scripts" "$tmp/bin"
cp -R "$root/automated-tiering/"{k8s,scripts} "$tmp/automated-tiering/"
mkdir "$tmp/automated-tiering/oci" "$tmp/independent-storage/k8s"
cp "$root/independent-storage/k8s/network-policy.yaml" "$tmp/independent-storage/k8s/"
cp -R "$root/independent-storage/scripts/lib" "$tmp/independent-storage/scripts/"
export PATH="$tmp/bin:$PATH" CALLS="$tmp/calls" CTX=first
unset NAMESPACE DEMO_TARGET_FILE OBJECT_STORAGE_ENV_FILE CLICKHOUSE_PINNED_CONTEXT ALLOW_NEW_RESOURCES
cd "$tmp/automated-tiering"
cat > "$tmp/bin/oci" <<'MOCK'
#!/usr/bin/env bash
case "$1 $2 $3" in
  'ce cluster get') echo '{"data":{"type":"ENHANCED_CLUSTER","lifecycle-state":"ACTIVE","name":"customer"}}' ;;
  'os bucket get') echo '{"data":{"public-access-type":"NoPublicAccess","storage-tier":"Standard"}}' ;;
  'os object list') printf '%s\n' "$OBJECT_LIST_REPLY" ;;
  *) exit 8 ;;
esac
MOCK
cat > "$tmp/bin/kubectl" <<'MOCK'
#!/usr/bin/env bash
set -eu
[[ "$*" != 'config current-context' ]] || { echo "$CTX"; exit; }
[[ $1 == "--context=$CTX" ]] || exit 91
shift
echo "$*" >> "$CALLS"
case "$*" in
  'config view'*jsonpath*) echo "https://${SERVER:-offline.invalid}" ;;
  'config view'*) echo '{"users":[{"user":{"exec":{"args":["--cluster-id","ocid1.cluster.oc1.offline.fixture","--region","offline-region"]}}}]}' ;;
  'get clickhouseinstallations.'*)
    jq -n --argjson n "${COUNT:-1}" '{items:[range($n)|{metadata:{name:"telemetry",namespace:"legacy"}}]}' ;;
  'get nodes'*) jq -n '{items:[range(4)|{metadata:{name:tostring},status:{nodeInfo:{architecture:"amd64"},conditions:[{type:"Ready",status:"True"}]}}]}' ;;
  'get csinodes'*) jq -n '{items:[range(4)|{metadata:{name:tostring},spec:{drivers:[{name:"blockvolume.csi.oraclecloud.com"}]}}]}' ;;
  'get pods'*) printf 'pod/%s\n' 1 2 3 ;;
  'get namespace'*|'get storageclass'*|'get crd'*|wait*|rollout*) ;;
  'create secret generic clickhouse-operator'*) input=${!#}; [[ $input == --from-file=password=* ]] && grep -Eq '^[0-9a-f]{64}$' "${input#--from-file=password=}" || exit 93 ;;
  'create secret'*) input=${!#}; grep -Eq '^OBJECT_STORAGE_ENDPOINT=https://tenant.compat.objectstorage.test-region.oraclecloud.com/bucket/clickhouse-[0-9a-f]{48}/$' "${input#--from-env-file=}" ;;
  'create -f -')
    input=$(cat)
    grep -q '^  name: clickhouse-demo-auth$' <<<"$input" || exit 94
    pw=$(sed -nE 's/.*<password>([a-f0-9]{64})<\/password>.*/\1/p' <<<"$input")
    hash=$(printf '%s' "$pw" | openssl dgst -sha256 -r)
    [[ $pw =~ ^[a-f0-9]{64}$ ]] &&
      grep -Fq "  password_sha256_hex: \"${hash%% *}\"" <<<"$input" || exit 95
    ;;
  'create '*|'apply '*) ;;
  *) exit 92 ;;
esac
MOCK
chmod +x "$tmp/bin/"*
cat > oci/object-storage.env <<'ENV'
OBJECT_STORAGE_ENDPOINT=https://tenant.compat.objectstorage.test-region.oraclecloud.com/bucket/
OBJECT_STORAGE_REGION=test-region
OBJECT_STORAGE_ACCESS_KEY=offline
OBJECT_STORAGE_SECRET_KEY=offline
ENV
if [[ -z ${ALTINITY_BUNDLE_FILE:-} ]]; then
  export ALTINITY_BUNDLE_FILE="$tmp/operator.yaml"
  printf 'kind: Deployment\nmetadata:\n  namespace: kube-system\n' > "$ALTINITY_BUNDLE_FILE"
  hash=$(sha256sum "$ALTINITY_BUNDLE_FILE")
  sed -i "s/be2463c884b04376c7f1fe211b2fba60a0d13a9585911e9b25147b90d6a4e952/${hash%% *}/" scripts/render.sh
fi
bash scripts/deploy.sh plan
if bash scripts/deploy.sh apply; then exit 1; fi
if grep -Eq '^(create|apply|delete)' "$CALLS"; then exit 1; fi
for reply in '{}' '{"data":[{"name":"occupied"}]}' '{"prefixes":["occupied/"]}'; do
  if OBJECT_LIST_REPLY="$reply" ALLOW_NEW_RESOURCES=yes bash scripts/deploy.sh apply; then exit 1; fi
done
if grep -Eq '^(create|apply|delete)' "$CALLS"; then exit 1; fi
export OBJECT_LIST_REPLY='{"prefixes":[]}'
WITH_INDEPENDENT_STORAGE=yes bash scripts/deploy.sh plan | grep -F 'Operator watch scope: clickhouse-tiering and clickhouse-clean'
ALLOW_NEW_RESOURCES=yes bash scripts/deploy.sh apply
[[ $(bash scripts/target.sh) == clickhouse-tiering ]]
[[ $(CTX=other bash scripts/target.sh) == legacy ]]
[[ $(SERVER=another.invalid bash scripts/target.sh) == legacy ]]
if COUNT=2 CTX=other bash scripts/target.sh; then exit 1; fi
NAMESPACE=customer-ns ALLOW_NEW_RESOURCES=yes bash scripts/deploy.sh apply
[[ $(bash scripts/target.sh) == customer-ns ]]
grep -q '^create secret generic clickhouse-operator -n customer-ns ' "$CALLS"
grep -q '^create -f build/customer-ns/network-policy.yaml$' "$CALLS"
grep -q '^create -f -$' "$CALLS"
grep -Eq 'create configmap tiering-bucket -n customer-ns .*prefix=clickhouse-[0-9a-f]{48}/' "$CALLS"
[[ $(grep 'create configmap' "$CALLS" | sed -E 's/.*prefix=([^ ]+).*/\1/' | sort -u | wc -l) -eq 2 ]]
[[ $(grep 'namespace:' build/customer-ns/clickhouse.yaml | head -1) == *customer-ns ]]
echo 'PASS: tiering defaults, approval, generated prefixes, context isolation, legacy discovery, ambiguity and persisted override'
