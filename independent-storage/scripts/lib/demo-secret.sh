#!/usr/bin/env bash
# Send the generated credentials to Kubernetes over stdin. Never render them to disk.
create_demo_secret() (
  set +x
  local password password_hash
  password=$(openssl rand -hex 32) || exit 1
  password_hash=$(printf '%s' "$password" | openssl dgst -sha256 -r) || exit 1
  password_hash=${password_hash%% *}
  [[ $password =~ ^[a-f0-9]{64}$ && $password_hash =~ ^[a-f0-9]{64}$ ]] || exit 1
  if ! kubectl create -f - >/dev/null 2>&1 <<EOF
apiVersion: v1
kind: Secret
metadata:
  name: clickhouse-demo-auth
  namespace: $1
type: Opaque
stringData:
  password_sha256_hex: "$password_hash"
  client.xml: |
    <config>
      <host>127.0.0.1</host>
      <user>default</user>
      <password>$password</password>
    </config>
EOF
  then
    echo "Unable to create the ClickHouse demo authentication Secret." >&2
    exit 1
  fi
)
