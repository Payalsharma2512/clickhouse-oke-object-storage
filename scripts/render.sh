#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
out=$(bash independent-storage/scripts/render.sh "$@")
printf 'independent-storage/%s\n' "$out"
