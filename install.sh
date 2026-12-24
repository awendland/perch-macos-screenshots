#!/bin/sh
# Builds a release Perch.app, installs it to /Applications and starts it.
set -e
cd "$(dirname "$0")"
swift build -c release
app=build/Perch.app
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp .build/release/Perch "$app/Contents/MacOS/Perch"
cp Support/Info.plist "$app/Contents/Info.plist"
cp Support/Perch.icns "$app/Contents/Resources/Perch.icns"
./sign.sh "$app"
pkill -x Perch 2>/dev/null && sleep 1 || true
ditto "$app" /Applications/Perch.app
open /Applications/Perch.app
