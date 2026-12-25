#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
VERSION=v2.0.1
ARCH=$(uname -m)
[[ "$ARCH" == arm64 ]] || { echo 'This build currently supports Apple Silicon only.' >&2; exit 1; }
mkdir -p Vendor/DuckDB Sources/CDuckDB/include
ARCHIVE=$(mktemp -t scan-duckdb).tar.gz
trap 'rm -f "$ARCHIVE"' EXIT
curl -L --fail "https://github.com/duckdb/duckdb/releases/download/$VERSION/duckdb-static-libs-osx-arm64.tar.gz" -o "$ARCHIVE"
EXPECTED=adaada35202db67d010b06277320aa700f1313d9997b549a948349c9fd749a41
ACTUAL=$(shasum -a 256 "$ARCHIVE" | cut -d ' ' -f 1)
[[ "$ACTUAL" == "$EXPECTED" ]] || { echo 'DuckDB archive checksum mismatch' >&2; exit 1; }
# Libraries from another DuckDB version would be linked in next to these, so start clean.
rm -f Vendor/DuckDB/*.a
EXTRACT=$(mktemp -d -t scan-duckdb-libs); trap 'rm -rf "$EXTRACT"; rm -f "$ARCHIVE"' EXIT
tar -xzf "$ARCHIVE" -C "$EXTRACT"
cp "$EXTRACT"/*.a Vendor/DuckDB/
cp "$EXTRACT/duckdb.h" Sources/CDuckDB/include/duckdb.h
