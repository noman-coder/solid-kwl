#!/usr/bin/env bash
# Build hui APK / AAB ko PRIVATE repo ki release mein dalta hai.
#   publish_release.sh <release-naam> <app-folder> <file>...
# Secret RELEASE_TOKEN (sirf releases wale private repo par Contents: read and write).
# Repo variable RELEASE_REPO (optional); warna <owner>/apk-releases.
set -euo pipefail
cd "${GITHUB_WORKSPACE:-.}"
[ $# -ge 3 ] || { echo "Use: publish_release.sh <naam> <app-folder> <file>..."; exit 1; }
tag="$1"; app="$2"; shift 2
repo="${RELEASE_REPO:-}"
[ -n "$repo" ] || repo="${GITHUB_REPOSITORY_OWNER}/apk-releases"

[ -n "${GH_TOKEN:-}" ] || { echo "::error::GitHub Secret RELEASE_TOKEN nahi mila."; exit 1; }
# public repo mein kabhi upload na ho
private=$(gh api "repos/$repo" --jq .private) || { echo "::error::$repo nahi mila, ya token ko is ki ijazat nahi."; exit 1; }
[ "$private" = "true" ] || { echo "::error::$repo private nahi hai, upload rok diya."; exit 1; }

version=$(sed -n 's/^version:[[:space:]]*\([0-9][0-9.+]*\).*/\1/p' "$app/pubspec.yaml" | head -1 | tr '+' '-')
[ -n "$version" ] || { echo "::error::$app/pubspec.yaml mein version nahi mila."; exit 1; }

if ! gh release view "$tag" --repo "$repo" >/dev/null 2>&1; then
  gh release create "$tag" --repo "$repo" --title "$tag" --notes "$tag builds" \
    || gh release view "$tag" --repo "$repo" >/dev/null   # doosra build abhi bana chuka ho
fi

out=$(mktemp -d)
for f in "$@"; do
  [ -f "$f" ] || { echo "::error::File nahi mili: $f"; exit 1; }
  ext="${f##*.}"
  kind=""
  case "$f" in *-release."$ext") kind="-release" ;; esac
  cp "$f" "$out/$tag-$version$kind.$ext"
done
gh release upload "$tag" "$out"/* --repo "$repo" --clobber
echo "Upload ho gaya: $repo -> release '$tag' (version $version)"

# notification ke liye download links (scripts/notify.sh)
if [ -n "${GITHUB_ENV:-}" ]; then
  base="https://github.com/$repo/releases/download/$tag"
  for f in "$out"/*.apk; do
    [ -f "$f" ] || continue
    apk=$(basename "$f")
    echo "APK_NAME=$apk" >> "$GITHUB_ENV"
    echo "RELEASE_URL=$base/$apk" >> "$GITHUB_ENV"
  done
  for f in "$out"/*.aab; do
    [ -f "$f" ] || continue
    aab=$(basename "$f")
    echo "AAB_NAME=$aab" >> "$GITHUB_ENV"
    echo "AAB_URL=$base/$aab" >> "$GITHUB_ENV"
  done
fi
