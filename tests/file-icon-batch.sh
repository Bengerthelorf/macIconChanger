#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
TEST_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/iconchanger-batch.XXXXXX")"
trap 'rm -rf "$TEST_ROOT"' EXIT
swiftc IconChanger/Utilities/AppPaths.swift IconChanger/Services/FileIconBatch.swift \
    tests/file-icon-batch.swift -o "$TEST_ROOT/test"
"$TEST_ROOT/test" "$TEST_ROOT"
