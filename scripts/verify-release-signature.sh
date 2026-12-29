#!/bin/bash
# Verify the actual signer, including the copy sealed inside the DMG.
set -euo pipefail

scripts="$(cd "$(dirname "$0")" && pwd)"
target="${1:?Expected an app or disk image}"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/iconchanger-verify.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT

verify_leaf() {
    local file="$1" slot="$2" identity
    codesign --display --extract-certificates="$tmp/$slot" "$file" || return 1
    if [[ ! -s "$tmp/${slot}0" ]]; then
        echo "Missing signing certificate on $file." >&2
        return 1
    fi
    identity="$(python3 "$scripts/select-signing-identity.py" "$tmp/${slot}0")" || return 1
    codesign --verify --strict --all-architectures \
        -R="certificate leaf = H\"$identity\"" "$file" || return 1
    printf '%s' "$identity"
}

case "$target" in
    *.app)
        leaf="$(verify_leaf "$target" app)"
        verify_leaf "$target/Contents/Resources/IconChangerCLI" cli >/dev/null
        verify_leaf "$target/Contents/Frameworks/Sparkle.framework" sparkle >/dev/null
        codesign --verify --deep --strict --all-architectures "$target"

        # A CDHash-based or custom requirement can still pass a signature check
        # while invalidating a user's TCC and Keychain grants on the next build.
        expected="designated => identifier \"com.zhuhaoyu.IconChanger\" and certificate leaf = H\"$leaf\""
        for arch in arm64 x86_64; do
            details="$(codesign --display --arch "$arch" -r- --verbose=2 "$target" 2>&1)"
            grep -Fxq "$expected" <<<"$details" || {
                echo "Unexpected IconChanger designated requirement ($arch)." >&2
                exit 1
            }
            grep -Eq 'flags=.*runtime' <<<"$details" || {
                echo "Hardened Runtime is missing ($arch)." >&2
                exit 1
            }
        done
        ;;
    *.dmg) verify_leaf "$target" dmg >/dev/null ;;
    *) echo "Expected an app or disk image." >&2; exit 1 ;;
esac
echo "Verified pinned release signature on $(basename "$target")."
