#!/usr/bin/env bash
# Run in a checkout of the published feature tip. Push both branches together
# only after Git has produced a clean, fast-forwardable result.
set -euo pipefail

branch=feature/dual-subtitles
git fetch --no-tags "$1" refs/heads/main
upstream=$(git rev-parse FETCH_HEAD)
before=$(git rev-parse HEAD)
git merge --no-edit "$upstream"
after=$(git rev-parse HEAD)
git push --atomic origin "$upstream:refs/heads/main" "HEAD:refs/heads/$branch"
if [[ "$before" == "$after" ]]; then
  echo "changed=false" >> "$GITHUB_OUTPUT"
else
  echo "changed=true" >> "$GITHUB_OUTPUT"
fi
echo "revision=$after" >> "$GITHUB_OUTPUT"
