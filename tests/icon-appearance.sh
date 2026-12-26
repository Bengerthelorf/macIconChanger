#!/bin/bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TEST_BINARY="$(mktemp "${TMPDIR:-/tmp}/icon-appearance.XXXXXX")"
trap 'rm -f "$TEST_BINARY"' EXIT

swiftc \
    "$REPO_ROOT/IconChanger/Services/IconAppearancePolicy.swift" \
    "$REPO_ROOT/tests/icon-appearance.swift" \
    -o "$TEST_BINARY"

"$TEST_BINARY"

python3 - "$REPO_ROOT/IconChanger/Resources/AppIcon.icon" <<'PY'
import json
from pathlib import Path
import sys
from xml.etree import ElementTree

root = Path(sys.argv[1])
icon = json.loads((root / "icon.json").read_text())
layers = {layer["image-name"]: layer for group in icon["groups"] for layer in group["layers"]}
variants = {entry.get("appearance", "light"): entry["value"] for entry in layers["Tile.svg"]["fill-specializations"]}
assert variants["dark"] != variants["light"], "the application icon needs distinct artwork in dark mode"
for name, layer in layers.items():
    source = ElementTree.parse(root / "Assets" / name)
    # The generation-26 renderer fills the outline instead of drawing its strokes
    # when a solid color override is applied to the grid.
    if source.find(".//*[@fill='none'][@stroke]") is not None:
        assert "fill" not in layer, f"{name} must preserve the SVG strokes on macOS 26"
print("PASS: AppIcon includes dark artwork and preserves the grid in the macOS 26 source")
PY
