#!/usr/bin/env bash
# Reconcile the dedicated proposal only after successful publication checks.
set -euo pipefail

: "${BRANCH:?}"
: "${ASSET:?}"
: "${CONFIG:?}"

existing="$(gh pr list --head "$BRANCH" --base main --state open \
  --json number,isCrossRepository \
  --jq '[.[] | select(.isCrossRepository == false)][0].number // empty')"
if git diff --quiet -- "$ASSET" "$CONFIG"; then
  if [ -n "$existing" ]; then
    gh pr close "$existing" --comment "The published PIR config matches main again."
  fi
  exit 0
fi

digest="$(sha256sum "$ASSET" | cut -d' ' -f1)"
body="The [production document](https://valargroup.github.io/wallet-pir-config/prod/static-wallet-pir-config.json) matches its [immutable copy](https://valargroup.github.io/wallet-pir-config/pins/prod/$digest/static-wallet-pir-config.json) and passed the wallet's mainnet config verifier.

SHA-256 \`$digest\`

Review the mirror URLs and attestation policy before merging. A new pin invalidates cached server lists and timing hints. The wallet retains the user's endpoint preference and checks presets against the new list."

gh auth setup-git
expected="$(git ls-remote origin "refs/heads/$BRANCH" | cut -f1)"
if [ -n "$existing" ] && [ -n "$expected" ]; then
  git fetch --depth=1 origin "refs/heads/$BRANCH"
  if git diff --quiet FETCH_HEAD -- "$ASSET" "$CONFIG"; then
    # A previous push may have succeeded while the PR edit failed.
    current="$(gh pr view "$existing" --json body --jq .body)"
    if [[ "$current" != *"$digest"* ]]; then
      gh pr edit "$existing" --body "$body"
    fi
    exit 0
  fi
fi

git config user.name "github-actions[bot]"
git config user.email "41898282+github-actions[bot]@users.noreply.github.com"
git switch -C "$BRANCH"
git add -- "$ASSET" "$CONFIG"
git commit -m "Update the bundled mainnet PIR config and SHA-256 pin"
git push --force-with-lease="refs/heads/$BRANCH:$expected" origin "HEAD:refs/heads/$BRANCH"

if [ -n "$existing" ]; then
  gh pr edit "$existing" --body "$body"
else
  gh pr create --base main --head "$BRANCH" --title "Update wallet PIR config" --body "$body"
fi
