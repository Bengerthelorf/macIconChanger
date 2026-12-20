#!/bin/bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TEST_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/iconchanger-folder-manager.XXXXXX")"
trap 'rm -rf "$TEST_ROOT"' EXIT

swiftc \
    "$REPO_ROOT/IconChanger/Services/FolderManager.swift" \
    "$REPO_ROOT/tests/folder-manager.swift" \
    -o "$TEST_ROOT/test"
"$TEST_ROOT/test"
