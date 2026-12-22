#!/bin/bash
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"
# Relative so every worktree resolves its own .githooks. An absolute path in the shared
# config (a worktree rewrite, or a tool that expands the path) points at one tree and breaks
# the others; put the relative value back before anything else, so a missing tool never leaves
# the absolute path in place.
hooks="$(git config --local --get core.hooksPath 2>/dev/null || true)"
if [ -n "$hooks" ] && [ "$hooks" != ".githooks" ]; then
  echo "setup: core.hooksPath was $hooks; setting the relative path .githooks so worktrees keep working" >&2
fi
git config --local core.hooksPath .githooks
missing=()
for tool in cargo gitleaks cargo-deny cargo-audit sccache python3 curl; do
  command -v "$tool" >/dev/null || missing+=("$tool")
done
if [ "${#missing[@]}" -gt 0 ]; then
  echo "setup: install ${missing[*]} (macOS: brew install gitleaks cargo-deny cargo-audit sccache)" >&2
  exit 1
fi
if ! python3 -I -c 'import playwright.sync_api' 2>/dev/null; then
  echo "setup: install Playwright, which the loops open the phone's page with: python3 -m pip install playwright && python3 -m playwright install webkit" >&2
  exit 1
fi
echo "setup: hooks on; prove a change with scripts/pre-pr.sh before you push"
