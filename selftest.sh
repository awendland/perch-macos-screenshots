#!/bin/sh
# Drives the real panel with synthetic events against throwaway folders. Snapshots land in $1.
set -e
cd "$(dirname "$0")"
out="${1:-$(mktemp -d /private/tmp/perch.XXXXXX)}"; mkdir -p "$out"
log=$(swift build 2>&1) || { echo "$log" | grep error; echo "BUILD FAILED"; exit 1; }
echo "$log" | grep warning || true
PERCH_SELFTEST="$out" .build/debug/Perch 2>&1 | grep -v sandbox_extension
echo "snapshots: $out"
