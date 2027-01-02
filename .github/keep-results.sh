#!/bin/sh
# keep-results.sh NAME: puts results/ on the branch browser-results, under NAME,
# and a summary on the page of the run.
set -e
name=$1; here=$(pwd); mkdir -p results
{ echo "## $name"; for f in results/*.txt; do [ -f "$f" ] && { echo "**$(basename "$f" .txt)**"; echo '```'; tail -c 3000 "$f"; echo '```'; }; done; } >> "${GITHUB_STEP_SUMMARY:-/dev/null}"
url="https://x-access-token:$TOKEN@github.com/$GITHUB_REPOSITORY"
for try in 1 2 3 4 5 6; do
  rm -rf /tmp/kept
  git clone -q --depth 1 --branch browser-results "$url" /tmp/kept 2> /dev/null || { git init -q /tmp/kept; git -C /tmp/kept checkout -q -b browser-results; }
  rm -rf "/tmp/kept/$name"; cp -R "$here/results" "/tmp/kept/$name"
  echo "$GITHUB_SHA $(date -u +%FT%TZ)" > "/tmp/kept/$name/run.txt"
  cd /tmp/kept; git add -A
  git -c user.name=browsers -c user.email=browsers@users.noreply.github.com commit -q -m "$name"
  git push -q "$url" HEAD:refs/heads/browser-results && exit 0
  cd "$here"; sleep $((try * 3))
done
exit 1
