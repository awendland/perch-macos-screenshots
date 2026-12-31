#!/bin/sh
# Builds a release Perch.app, installs it to /Applications and starts it.
set -e
cd "$(dirname "$0")"
./build.sh
app=build/Perch.app
pkill -x Perch 2>/dev/null && sleep 1 || true
ditto "$app" /Applications/Perch.app
open /Applications/Perch.app
