#!/bin/bash
# Sign and package a CI build. Publishing runs separately without signing keys.
set -euo pipefail
cd "$(dirname "$0")"
umask 077
tmp=$(mktemp -d)
keychain="$tmp/release.keychain-db"
trap 'security delete-keychain "$keychain" 2>/dev/null || true; rm -rf "$tmp"' EXIT
printf '%s' "${PERCH_IDENTITY:?}" | base64 -D > "$tmp/identity.p12"
printf '%s' "${SPARKLE_KEY:?}" > "$tmp/sparkle.key"
unset PERCH_IDENTITY SPARKLE_KEY
password=$(openssl rand -hex 32)
security create-keychain -p "$password" "$keychain"
# Hosted runners don't automatically add a new keychain to the search list.
if [ "${GITHUB_ACTIONS:-}" = true ]; then security list-keychains -d user -s "$keychain"; fi
security unlock-keychain -p "$password" "$keychain"
security import "$tmp/identity.p12" -k "$keychain" -P "${PERCH_PASSWORD:?}" -T /usr/bin/codesign
unset PERCH_PASSWORD
security set-key-partition-list -S apple-tool:,apple: -s -k "$password" "$keychain" >/dev/null

app=build/Perch.app
plist="$app/Contents/Info.plist"
build=$((GITHUB_RUN_NUMBER + 2))
version="1.1.$GITHUB_RUN_NUMBER"
plutil -replace CFBundleVersion -string "$build" "$plist"
plutil -replace CFBundleShortVersionString -string "$version" "$plist"
# codesign accepts a SHA-1 identity selector. Pin the certificate separately with SHA-256.
fingerprint=$(security find-certificate -c "Perch CI Signing" -p "$keychain" | openssl x509 -outform DER | shasum -a 256 | cut -d' ' -f1)
test "$fingerprint" = 48ba8729b8f626296d4b0ffd31c742eef81fa5301a47a4a85e6a0c3ccaa156be
identity=$(security find-certificate -c "Perch CI Signing" -Z "$keychain" | awk '/SHA-1 hash:/ {print $3}')
test -n "$identity"
codesign --force --sign "$identity" --keychain "$keychain" "$app"
codesign --verify --deep --strict "$app"

out=build/release
rm -rf "$out"
mkdir "$out"
zip="$out/Perch-$version.zip"
ditto -c -k --keepParent "$app" "$zip"
tools=.build/sparkle/bin
"$tools/generate_appcast" --ed-key-file "$tmp/sparkle.key" \
    --download-url-prefix "https://github.com/awendland/perch-macos-screenshots/releases/download/v$version/" "$out"
feed="$out/appcast.xml"
"$tools/sign_update" --ed-key-file "$tmp/sparkle.key" --verify "$feed"
signature=$(xmllint --xpath 'string(//enclosure/@*[local-name()="edSignature"])' "$feed")
"$tools/sign_update" --ed-key-file "$tmp/sparkle.key" --verify "$zip" "$signature"
