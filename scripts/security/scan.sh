#!/usr/bin/env bash
set -euo pipefail

cd "$(git rev-parse --show-toplevel)"
expected_version=8.30.1
scanner=gitleaks
if [[ -x .work/tools/gitleaks.exe ]]; then
  scanner=./.work/tools/gitleaks.exe
fi
if ! command -v "$scanner" >/dev/null 2>&1; then
  echo "Install Gitleaks $expected_version and put it on PATH." >&2
  exit 2
fi
if [[ $("$scanner" version 2>/dev/null) != "$expected_version" ]]; then
  echo "Gitleaks $expected_version is required." >&2
  exit 2
fi

mode=${1:-staged}
case "$mode" in
  staged)
    args=(git --pre-commit --staged)
    ;;
  history)
    args=(git --log-opts='--all --reflog --full-history -m --no-ext-diff --no-textconv')
    ;;
  range)
    if [[ $# != 3 || ! $2 =~ ^[0-9a-f]{40}$ || ! $3 =~ ^[0-9a-f]{40}$ ]]; then
      echo "Pass a base and head commit ID." >&2
      exit 2
    fi
    git cat-file -e "$3^{commit}" 2>/dev/null || exit 2
    if [[ $2 == 0000000000000000000000000000000000000000 ]]; then
      revisions=$3
    elif git cat-file -e "$2^{commit}" 2>/dev/null; then
      revisions="$2..$3"
    else
      echo "The base commit is unavailable. Fetch it and retry." >&2
      exit 2
    fi
    args=(git --log-opts="$revisions --full-history -m --no-ext-diff --no-textconv")
    ;;
  files)
    args=(dir)
    ;;
  *)
    echo "Usage: scan.sh [staged|history|range <base> <head>|files]" >&2
    exit 2
    ;;
esac

# Suppress the scanner's own output, including paths or context that could contain secrets.
status=0
"$scanner" "${args[@]}" --config .gitleaks.toml --ignore-gitleaks-allow \
  --max-archive-depth 3 --max-decode-depth 3 \
  --redact=100 --no-banner --exit-code 42 . >/dev/null 2>&1 || status=$?
case "$status" in
  0) echo "Gitleaks scan passed." ;;
  42) echo "Gitleaks blocked the change because it detected sensitive material." >&2; exit 1 ;;
  *) echo "Gitleaks could not complete the scan (status $status)." >&2; exit 2 ;;
esac
