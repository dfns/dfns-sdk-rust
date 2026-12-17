#!/usr/bin/env bash
# Usage: security-update.sh <body-file>
# Updates in Cargo.lock every crate that cargo audit flags as vulnerable, unsound or yanked, within the
# Cargo.toml ranges. Writes the PR body to <body-file> and appends to $GITHUB_OUTPUT (or stdout):
#   changed=true|false  Cargo.lock was updated
#   remaining=N         vulnerabilities left after the update (need a Cargo.toml change or a new release)
# Run from the repository root with cargo and cargo-audit on PATH.
set -euo pipefail

body="$1"
out="${GITHUB_OUTPUT:-/dev/stdout}"

# Findings as one JSON object per line: {kind, id, name, version, title, url}. "unmaintained" warnings
# are left out: a newer version of the same crate does not fix them.
findings() {
  # cargo audit exits 1 when it finds a vulnerability: the JSON is what matters here
  { cargo audit --json 2> /dev/null || true; } | jq -c '
    ([.vulnerabilities.list[]? | {kind: "vulnerability", id: .advisory.id, name: .package.name,
      version: .package.version, title: .advisory.title, url: .advisory.url}]
    + [(.warnings // {}) | to_entries[] | select(.key == "unsound" or .key == "yanked") | .key as $kind
       | .value[] | {kind: $kind, id: (.advisory.id // "-"), name: .package.name, version: .package.version,
                     title: (.advisory.title // "Yanked version"), url: (.advisory.url // "")}])[]'
}

before=$(findings)
if [ -z "$before" ]; then
  echo "cargo audit: nothing to update"
  { echo "changed=false"; echo "remaining=0"; } >> "$out"
  exit 0
fi

updates=$(mktemp)
for package in $(jq -r '"\(.name)@\(.version)"' <<< "$before" | sort -u); do
  # --recursive also updates the crate's own dependencies, which a fixed version may need newer (url
  # 2.5.9 needs form_urlencoded 1.2.3). A fix that needs a new major version, or a newer Rust than the
  # MSRV, stays out.
  if ! cargo update --recursive -p "$package" 2>> "$updates"; then
    echo "::warning::cargo update -p $package failed"
  fi
done

after=$(findings)
remaining=$(jq -s '[.[] | select(.kind == "vulnerability")] | length' <<< "${after:-}")
changed=false
git diff --quiet -- Cargo.lock || changed=true

{
  echo "\`cargo audit\` flags these crates in \`Cargo.lock\`:"
  echo
  echo "| Crate | Version | Finding | Fixed here |"
  echo "| --- | --- | --- | --- |"
  while read -r finding; do
    still=$(jq -c --argjson f "$finding" 'select(.id == $f.id and .name == $f.name)' <<< "${after:-}")
    fixed=yes
    [ -n "$still" ] && fixed=no
    jq -r --arg fixed "$fixed" '
      "| `\(.name)` | \(.version) | \(if .url != "" then "[\(.id)](\(.url))" else .id end) \(.kind): \(.title) | \($fixed) |"
    ' <<< "$finding"
  done <<< "$before"
  echo
  changes=$(grep -E '^\s*(Updating|Adding|Removing) ' "$updates" | grep -v 'crates.io index' | sed 's/^ *//' || true)
  if [ -n "$changes" ]; then
    echo "Changes to \`Cargo.lock\` (\`cargo update --recursive -p\`, within the \`Cargo.toml\` ranges and the MSRV):"
    echo
    echo '~~~'
    echo "$changes"
    echo '~~~'
    echo
  fi
  if [ "$remaining" -gt 0 ]; then
    echo "$remaining vulnerabilities need more than a lockfile update (a \`Cargo.toml\` range or a new major version): fix them by hand."
    echo
  fi
  echo "Opened by the \`security-updates\` workflow. Each run resets this branch to \`main\` and updates the PR."
} > "$body"

{ echo "changed=$changed"; echo "remaining=$remaining"; } >> "$out"
