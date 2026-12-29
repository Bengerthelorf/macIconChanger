#!/usr/bin/env python3
"""Check the translated icon workflow and formatting arguments without Xcode."""
import json
from pathlib import Path
import re

strings = json.loads(Path("IconChanger/Resources/Localizable.xcstrings").read_text())["strings"]
languages = ("ru", "zh-Hans", "zh-Hant", "zh-HK")


def arguments(text):
    # Swift format strings can use positional arguments to change word order.
    matches = re.findall(r"%(?:(\d+)\$)?(lld|d|@)", text.replace("%%", ""))
    return sorted((int(position or index), kind)
                  for index, (position, kind) in enumerate(matches, 1))


for key, item in strings.items():
    translations = item.get("localizations", {})
    source = translations.get("en", {}).get("stringUnit", {}).get("value", key)
    for language in languages:
        if language in translations:
            text = translations[language]["stringUnit"]["value"]
            assert arguments(source) == arguments(text), (language, key, text)

for key in (
    "Search apps and folders", "All", "Favorites", "History", "Choose Image…",
    "Auto-load", "Refresh", "Load Icons", "Retry", "Light and Dark Icons",
    "Set as Light Icon", "Set as Dark Icon", "Apply Icon", "Crop", "Apply Cropped Icon",
    "Icon Size", "Light / Dark Icons", "Estimated Monthly Usage", "(%lld remaining)",
    "Follow System", "Custom", "Clear glass", "Tinted glass", "Dock glass tint", "Dock glass appearance",
    "Remove Crop", "Use Preview Image", "Previous Icon", "Add Alias", "Remove Alias",
    "Show Less", "Restore Canceled", "Show Sidebar", "No items in this filter",
    "Change File Icons…", "Preview Files", "Include subfolders", "Change icons for %lld files?",
    "Permission Status", "Couldn’t open image", "Choose Another Image…", "The selected file is not a valid image.",
    "API Settings…", "Retry image for %@", "Retry this image without running another search.",
    "macOS may prevent changes to this system app.", "%lld results", "Failures only",
    "Only selected files will change. New files and default apps are unaffected.",
):
    for language in languages:
        unit = strings[key]["localizations"][language]["stringUnit"]
        assert unit["state"] == "translated" and unit["value"].strip() not in ("", key), (language, key)

print("PASS: Russian and Chinese icon workflow translations and format arguments")
