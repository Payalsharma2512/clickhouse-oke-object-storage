#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/repo"
cp -R scripts k8s "$tmp/repo/"
if [[ -n ${ALTINITY_BUNDLE_FILE:-} && $ALTINITY_BUNDLE_FILE != /* ]]; then
  export ALTINITY_BUNDLE_FILE="$PWD/$ALTINITY_BUNDLE_FILE"
fi
cd "$tmp/repo"
if [[ -z ${ALTINITY_BUNDLE_FILE:-} ]]; then
  # Exercise the real integrity check offline using a small release fixture.
  export ALTINITY_BUNDLE_FILE="$tmp/upstream.yaml"
  printf 'kind: Deployment\nmetadata:\n  namespace: kube-system\n' > "$ALTINITY_BUNDLE_FILE"
  digest=$(sha256sum "$ALTINITY_BUNDLE_FILE")
  sed -i "s/^  sha256=.*/  sha256=${digest%% *}/" scripts/render.sh
fi
export CALLS="$tmp/calls" OPERATOR_NAMESPACE=offline-operator
cat > "$tmp/kubectl" <<'MOCK'
#!/usr/bin/env bash
if [[ "$*" == 'config current-context' ]]; then echo offline; exit; fi
[[ $1 == --context=offline ]] || exit 91
shift
if [[ "$*" == 'config view --minify -o jsonpath='* ]]; then echo https://offline.invalid; exit; fi
if [[ "$*" == 'get clickhouseinstallations.clickhouse.altinity.com -A -o json' ]]; then
  echo '{"items":[{"metadata":{"name":"oke-hot-object-demo","namespace":"offline-discovered"}}]}'; exit
fi
echo "$*" >> "$CALLS"
case "$*" in
  'create secret generic clickhouse-operator'*) input=${!#}; [[ $input == --from-file=password=* ]] && grep -Eq '^[0-9a-f]{64}$' "${input#--from-file=password=}" || exit 93 ;;
  'create -f -')
    input=$(cat)
    grep -q '^  name: clickhouse-demo-auth$' <<<"$input" || exit 94
    pw=$(sed -nE 's/.*<password>([a-f0-9]{64})<\/password>.*/\1/p' <<<"$input")
    hash=$(printf '%s' "$pw" | openssl dgst -sha256 -r)
    [[ $pw =~ ^[a-f0-9]{64}$ ]] &&
      grep -Fq "  password_sha256_hex: \"${hash%% *}\"" <<<"$input" || exit 95
    ;;
  'get namespace'*) [[ "$SCENARIO" != existing ]] || echo namespace/clickhouse-clean ;;
  'get csinodes'*) [[ "$SCENARIO" == missing-csi ]] || printf 'blockvolume.csi.oraclecloud.com\n%.0s' {1..3} ;;
  'get storageclass'*) ;;
  'get crd -o name') [[ "$SCENARIO" != existing-crd ]] || echo customresourcedefinition.apiextensions.k8s.io/clickhouseinstallations.clickhouse.altinity.com ;;
  'get pods'*nodeName*) printf 'node-0\nnode-1\nnode-2\n' ;;
  'get pods'*claimName*) printf 'claim-0\nclaim-1\nclaim-2\n' ;;
  'get pods'*) printf 'pod-0\npod-1\npod-2\n' ;;
  'get pvc'*status.phase*) [[ "$SCENARIO" == unbound ]] && echo Pending || echo Bound ;;
  'get pvc'*) echo "pv-$3" ;;
  *) ;;
esac
exit 0
MOCK
cat > "$tmp/oci" <<'MOCK'
#!/usr/bin/env bash
[[ $1 == os && $2 == object && $3 == list ]] || exit 1
if [[ $SCENARIO == occupied ]]; then echo '{"data":[{}]}'; else echo '{"data":[]}'; fi
MOCK
chmod +x "$tmp/oci" "$tmp/kubectl"
export PATH="$tmp:$PATH"
cat > "$tmp/secret.env" <<'ENV'
OBJECT_STORAGE_ENDPOINT=https://tenant.compat.objectstorage.us-ashburn-1.oraclecloud.com/bucket/
OBJECT_STORAGE_REGION=us-ashburn-1
OBJECT_STORAGE_ACCESS_KEY=offline
OBJECT_STORAGE_SECRET_KEY=offline
ENV
export OBJECT_STORAGE_ENV_FILE="$tmp/secret.env" ALLOW_NEW_RESOURCES=yes
printf 'corrupt manifest\n' > "$tmp/corrupt.yaml"
touch "$CALLS"
if ALTINITY_BUNDLE_FILE="$tmp/corrupt.yaml" OPERATOR_MODE=install bash scripts/deploy.sh apply > "$tmp/output" 2>&1; then
  echo 'FAIL: accepted corrupt manifest'; exit 1
fi
grep -q 'failed SHA-256 verification' "$tmp/output"
[[ ! -s "$CALLS" ]]
echo 'PASS: corrupt manifest blocked before cluster access'
for scenario in existing occupied existing-crd missing-csi unbound reuse install; do
  : > "$CALLS"
  mode=reuse
  [[ "$scenario" != install && "$scenario" != existing-crd ]] || mode=install
  if SCENARIO="$scenario" OPERATOR_MODE="$mode" bash scripts/deploy.sh apply > "$tmp/output" 2>&1; then
    [[ "$scenario" == reuse || "$scenario" == install ]] || { cat "$tmp/output"; echo "FAIL: accepted $scenario"; exit 1; }
    grep -q 'create secret generic' "$CALLS"
    grep -q 'create -f build/clickhouse-clean/clickhouse.yaml' "$CALLS"
    grep -q '^create -f build/clickhouse-clean/network-policy.yaml$' "$CALLS"
    grep -q '^create -f -$' "$CALLS"
    if [[ "$scenario" == reuse ]]; then
      ! grep -q '^create secret generic clickhouse-operator ' "$CALLS"
      ! grep -q 'apply.*clickhouse-operator.yaml' "$CALLS"
    else
      grep -q '^create secret generic clickhouse-operator ' "$CALLS"
      grep -q 'apply --server-side.*clickhouse-operator.yaml' "$CALLS"
    fi
  else
    [[ "$scenario" != reuse && "$scenario" != install ]] || { cat "$tmp/output"; exit 1; }
    if [[ "$scenario" != unbound ]]; then
      ! grep -Eq '^(apply|create|delete|patch)' "$CALLS"
    fi
  fi
  echo "PASS: deployment $scenario"
done
if NAMESPACE=clickhouse-demo bash scripts/render.sh >/dev/null 2>&1; then echo 'FAIL: protected namespace accepted'; exit 1; fi
if NAMESPACE=clickhouse-demo bash scripts/validate.sh hot >/dev/null 2>&1; then echo 'FAIL: protected write accepted'; exit 1; fi
echo 'PASS: protected namespace guards'
