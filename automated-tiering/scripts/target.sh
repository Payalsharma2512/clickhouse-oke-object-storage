#!/usr/bin/env bash
# Sourced by the two entry points. Require an OCI-generated kubeconfig.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
export MSYS2_ARG_CONV_EXCL='*'
case "$(uname -s)" in MINGW*|MSYS*) jq() { command jq --binary "$@"; } ;; esac
namespace=clickhouse-tiering
cluster_id=$(kubectl config view --minify -o json | jq -er '
  .users[0].user.exec.args | [.[] | select(startswith("ocid1.cluster."))] | unique | select(length == 1) | .[0]')
description=$(oci ce cluster get --cluster-id "$cluster_id")
jq -e '.data | .name=="clickhouse-tiering-oke" and .type=="ENHANCED_CLUSTER" and ."lifecycle-state"=="ACTIVE" and ."kubernetes-version"=="v1.36.4"' <<<"$description" >/dev/null ||
  { echo 'Select the dedicated clickhouse-tiering-oke kubeconfig.' >&2; exit 1; }
