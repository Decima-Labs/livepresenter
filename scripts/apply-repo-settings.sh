#!/bin/bash
set -euo pipefail
usage="usage: scripts/apply-repo-settings.sh <owner/repo>: applies the repository's security settings and the main-branch ruleset; safe to run again"
[ "$#" -eq 1 ] || { echo "$usage" >&2; exit 2; }
repo="$1"
[[ "$repo" =~ ^[A-Za-z0-9-]+/[A-Za-z0-9._-]+$ ]] || { echo "$usage" >&2; exit 2; }
cd "$(git rev-parse --show-toplevel)"

gh api -X PATCH "repos/$repo" --silent \
  -F allow_merge_commit=true -F allow_squash_merge=false -F allow_rebase_merge=false \
  -F delete_branch_on_merge=true -F web_commit_signoff_required=false \
  -F 'security_and_analysis[secret_scanning][status]=enabled' \
  -F 'security_and_analysis[secret_scanning_push_protection][status]=enabled'
gh api -X PUT "repos/$repo/private-vulnerability-reporting" --silent
gh api -X PUT "repos/$repo/vulnerability-alerts" --silent
gh api -X PUT "repos/$repo/automated-security-fixes" --silent
gh api -X PUT "repos/$repo/actions/permissions/workflow" --silent \
  -f default_workflow_permissions=read -F can_approve_pull_request_reviews=false
gh api -X PUT "repos/$repo/actions/permissions" --silent \
  -F enabled=true -f allowed_actions=selected -F sha_pinning_required=true
patterns="$(grep -hoE 'uses: [A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+' .github/workflows/*.yml | awk '{print $2}' | sort -u | grep -v '^github/' | sed 's|$|@*|')"
args=(-F github_owned_allowed=true -F verified_allowed=false)
while IFS= read -r pattern; do args+=(-f "patterns_allowed[]=$pattern"); done <<<"$patterns"
gh api -X PUT "repos/$repo/actions/permissions/selected-actions" --silent "${args[@]}"
gh api -X PUT "repos/$repo/actions/permissions/fork-pr-contributor-approval" --silent \
  -f approval_policy=all_external_contributors

existing="$(gh api "repos/$repo/rulesets" --jq '.[] | select(.name == "main") | .id')"
if [ -n "$existing" ]; then
  gh api -X PUT "repos/$repo/rulesets/$existing" --silent --input .github/rulesets/main.json
else
  gh api -X POST "repos/$repo/rulesets" --silent --input .github/rulesets/main.json
fi

gh api "repos/$repo" --jq '{merge_commit: .allow_merge_commit, squash: .allow_squash_merge, secret_scanning: .security_and_analysis.secret_scanning.status, push_protection: .security_and_analysis.secret_scanning_push_protection.status}'
gh api "repos/$repo/actions/permissions/workflow"
gh api "repos/$repo/actions/permissions"
gh api "repos/$repo/private-vulnerability-reporting"
gh api "repos/$repo/rulesets" --jq '.[] | {name, enforcement}'
