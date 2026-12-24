#!/bin/sh
# Drives the real panel with synthetic events against throwaway folders. Snapshots land in $1.
set -e
cd "$(dirname "$0")"
out="${1:-$(mktemp -d /private/tmp/perch.XXXXXX)}"; mkdir -p "$out"
swift build 2>&1 | { grep -E "error|warning" || true; }
# A stand-in for another menu bar screenshot app.
rival="$out/Rival.app/Contents"; mkdir -p "$rival/MacOS"
printf 'import AppKit\nNSApplication.shared.run()\n' > "$out/rival.swift"
swiftc "$out/rival.swift" -o "$rival/MacOS/Rival"
plutil -create xml1 "$rival/Info.plist"
plutil -insert CFBundleIdentifier -string com.alexwendland.perch.rival "$rival/Info.plist"
plutil -insert CFBundleExecutable -string Rival "$rival/Info.plist"
plutil -insert CFBundlePackageType -string APPL "$rival/Info.plist"
plutil -insert LSUIElement -bool true "$rival/Info.plist"
PERCH_SELFTEST="$out" .build/debug/Perch 2>&1 | grep -v sandbox_extension
echo "snapshots: $out"
