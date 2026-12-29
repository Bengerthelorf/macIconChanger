#!/usr/bin/env python3
"""Verify the release certificate pin and return the identifier used by codesign."""

import hashlib
import sys
from pathlib import Path


if len(sys.argv) != 2:
    sys.exit("Usage: select-signing-identity.py CERTIFICATE.der")

der = Path(sys.argv[1]).read_bytes()
pin = Path(__file__).with_name("release-certificate.sha256").read_text().strip()
if not der or hashlib.sha256(der).hexdigest() != pin:
    sys.exit("The signing certificate is not the pinned IconChanger release certificate.")

# macOS identifies a keychain identity by SHA-1. Trust is pinned by SHA-256 above.
print(hashlib.sha1(der).hexdigest())
