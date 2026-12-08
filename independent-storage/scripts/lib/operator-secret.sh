#!/usr/bin/env bash
# Create per-installation credentials without putting the password in argv or a manifest.
create_operator_secret() (
  set +x
  umask 077
  local secret_file password
  secret_file=$(mktemp) || exit 1
  trap 'rm -f -- "$secret_file"' EXIT
  password=$(openssl rand -hex 32) || exit 1
  printf '%s' "$password" >"$secret_file" || exit 1
  kubectl create secret generic clickhouse-operator -n "$1" \
    --from-literal=username=clickhouse_operator --from-file=password="$secret_file"
)
