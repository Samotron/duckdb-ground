#!/bin/bash
# Test script for building AGS DuckDB extension

set -e

echo "=== Building AGS DuckDB Extension ==="
echo

# Navigate to project root
cd ../..

# Build the extension
echo "Building extension..."
zig build -Dextension-name=ags_extension

echo
echo "=== Build Complete ==="
echo "Extension location:"
find zig-out -name "*.duckdb_extension" 2>/dev/null || echo "Extension file not found (this is normal for basic build)"

echo
echo "To build with metadata (for loading in DuckDB):"
echo "  make build-all"
echo
echo "To test in DuckDB:"
echo "  make duckdb"
