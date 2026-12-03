#!/bin/bash
set -euo pipefail
usage="usage: scripts/apply-repo-settings.sh <owner/repo> [ruleset...]: applies the repository's security settings and every ruleset in .github/rulesets, or only the named rulesets; safe to run again"
[ "$#" -ge 1 ] || { echo "$usage" >&2; exit 2; }
repo="$1"
shift
[[ "$repo" =~ ^[A-Za-z0-9-]+/[A-Za-z0-9._-]+$ ]] || { echo "$usage" >&2; exit 2; }
cd "$(git rev-parse --show-toplevel)"
for name in "$@"; do
  [[ "$name" =~ ^[a-z0-9-]+$ && -f ".github/rulesets/$name.json" ]] || { echo "no ruleset .github/rulesets/$name.json; $usage" >&2; exit 2; }
done

apply_ruleset() {
  local name="$1" existing
  existing="$(gh api "repos/$repo/rulesets?includes_parents=false" --jq ".[] | select(.name == \"$name\") | .id")"
  if [ -n "$existing" ]; then
    gh api -X PUT "repos/$repo/rulesets/$existing" --silent --input ".github/rulesets/$name.json"
  else
    gh api -X POST "repos/$repo/rulesets" --silent --input ".github/rulesets/$name.json"
  fi
}

if [ "$#" -gt 0 ]; then
  for name in "$@"; do apply_ruleset "$name"; done
  gh api "repos/$repo/rulesets" --jq '.[] | {name, target, enforcement}'
  exit 0
fi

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
gh api -X PUT "repos/$repo/actions/permissions/selected-actions" --silent \
  -F github_owned_allowed=true -F verified_allowed=false
gh api -X PUT "repos/$repo/actions/permissions/fork-pr-contributor-approval" --silent \
  -f approval_policy=all_external_contributors
gh api -X PATCH "repos/$repo/code-scanning/default-setup" --silent -f state=configured -f query_suite=extended

for file in .github/rulesets/*.json; do apply_ruleset "$(basename "$file" .json)"; done

gh api "repos/$repo" --jq '{merge_commit: .allow_merge_commit, squash: .allow_squash_merge, secret_scanning: .security_and_analysis.secret_scanning.status, push_protection: .security_and_analysis.secret_scanning_push_protection.status}'
gh api "repos/$repo/actions/permissions/workflow"
gh api "repos/$repo/actions/permissions"
gh api "repos/$repo/private-vulnerability-reporting"
gh api "repos/$repo/rulesets" --jq '.[] | {name, target, enforcement}'
