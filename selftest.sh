#!/bin/sh
# Drives the real panel with synthetic events against throwaway folders. Snapshots land in $1.
set -e
cd "$(dirname "$0")"
out="${1:-$(mktemp -d /private/tmp/perch.XXXXXX)}"; mkdir -p "$out"
swift build 2>&1 | { grep -E "error|warning" || true; }
PERCH_SELFTEST="$out" .build/debug/Perch 2>&1 | grep -v sandbox_extension
echo "snapshots: $out"
