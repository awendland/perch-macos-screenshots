#!/bin/sh
# Build and verify locally. Only --publish makes a GitHub release.
set -eu
cd "$(dirname "$0")"
case "${1:-}" in
    "") ;;
    --publish) test -z "$(git status --porcelain)" || { echo "Commit changes first"; exit 1; } ;;
    *) echo "Usage: ./release.sh [--publish]" >&2; exit 2 ;;
esac

./build.sh
app=build/Perch.app
plist="$app/Contents/Info.plist"
version=$(plutil -extract CFBundleShortVersionString raw "$plist")
account=$(plutil -extract CFBundleIdentifier raw "$plist")
tools=.build/sparkle/bin
repo=awendland/perch-macos-screenshots
if [ "$("$tools/generate_keys" --account "$account" -p)" != "$(plutil -extract SUPublicEDKey raw "$plist")" ]; then
    echo "Missing or incorrect Sparkle signing key for $account" >&2
    exit 1
fi
out=build/release
rm -rf "$out"
mkdir "$out"
zip="$out/Perch-$version.zip"
ditto -c -k --keepParent "$app" "$zip"
"$tools/generate_appcast" --account "$account" \
    --download-url-prefix "https://github.com/$repo/releases/download/v$version/" "$out"
feed="$out/appcast.xml"
"$tools/sign_update" --account "$account" --verify "$feed"
signature=$(xmllint --xpath 'string(//enclosure/@*[local-name()="edSignature"])' "$feed")
"$tools/sign_update" --account "$account" --verify "$zip" "$signature"

if [ "${1:-}" = --publish ]; then
    gh release create "v$version" --repo "$repo" --target "$(git rev-parse HEAD)" \
        --title "Perch $version" --generate-notes --latest "$zip" "$feed"
fi
