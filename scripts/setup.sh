#!/bin/bash
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"
missing=()
for tool in cargo gitleaks cargo-deny cargo-audit zizmor actionlint sccache python3 curl; do
  command -v "$tool" >/dev/null || missing+=("$tool")
done
if [ "${#missing[@]}" -gt 0 ]; then
  echo "setup: install ${missing[*]} (macOS: brew install gitleaks cargo-deny cargo-audit zizmor actionlint sccache)" >&2
  exit 1
fi
git config core.hooksPath .githooks
echo "setup: hooks on; prove a change with scripts/pre-pr.sh before you push"
