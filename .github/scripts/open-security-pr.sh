#!/usr/bin/env bash
# Usage: open-security-pr.sh <body-file>
# Resets the branch security/cargo-audit to BASE_SHA, commits Cargo.lock on it, and opens the PR into
# main, or updates the one already open. With CHANGED=false it closes that PR instead, if one is open.
# GH_TOKEN is the dfns-sdk-automation app's token, so the branch, the commit (Verified) and the PR are
# the app's, and the PR's CI runs.
# Env: GH_TOKEN, REPO, BASE_SHA (main), CHANGED (true|false). Run from a checkout of BASE_SHA.
set -euo pipefail

body="$1"
branch="security/cargo-audit"
title="chore(deps): update crates flagged by cargo audit"

open_pr=$(gh pr list --repo "$REPO" --head "$branch" --base main --state open --json number --jq '.[0].number // empty')

if [ "$CHANGED" != "true" ]; then
  if [ -n "$open_pr" ]; then
    gh pr close "$open_pr" --repo "$REPO" --delete-branch \
      --comment "\`cargo audit\` finds nothing to update on \`main\` any more."
  fi
  exit 0
fi

# Start the branch over from main on every run, so the PR only ever holds this run's update
if gh api "repos/$REPO/git/ref/heads/$branch" > /dev/null 2>&1; then
  gh api -X PATCH "repos/$REPO/git/refs/heads/$branch" -f sha="$BASE_SHA" -F force=true > /dev/null
else
  gh api "repos/$REPO/git/refs" -f ref="refs/heads/$branch" -f sha="$BASE_SHA" > /dev/null
fi

jq -n \
  --arg repo "$REPO" --arg branch "$branch" --arg head "$BASE_SHA" --arg message "$title" \
  --arg lock "$(base64 -w0 Cargo.lock)" \
  '{query: "mutation($input: CreateCommitOnBranchInput!) { createCommitOnBranch(input: $input) { commit { oid } } }",
    variables: {input: {
      branch: {repositoryNameWithOwner: $repo, branchName: $branch},
      expectedHeadOid: $head,
      message: {headline: $message},
      fileChanges: {additions: [{path: "Cargo.lock", contents: $lock}]}
    }}}' > security-commit.json
gh api graphql --input security-commit.json --jq .data.createCommitOnBranch.commit.oid

if [ -n "$open_pr" ]; then
  gh pr edit "$open_pr" --repo "$REPO" --title "$title" --body-file "$body"
else
  gh pr create --repo "$REPO" --base main --head "$branch" --title "$title" --body-file "$body"
fi
