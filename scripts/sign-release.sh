#!/bin/bash
# The persistent identity is imported only for the lifetime of this step.
set +x
set -euo pipefail
umask 077
scripts="$(cd "$(dirname "$0")" && pwd)"
target="${1:?Expected an app or disk image}"
: "${ICONCHANGER_SIGNING_P12:?Missing release certificate}"
: "${ICONCHANGER_SIGNING_PASSWORD:?Missing certificate password}"
tmp="$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/iconchanger-sign.XXXXXX")"
keychain="$tmp/signing.keychain-db"
cleanup() {
    if [[ -f "$keychain" ]]; then
        security delete-keychain "$keychain"
    fi
    rm -rf "$tmp"
}
trap cleanup EXIT

# Keep the long-lived password off the command line. Only the disposable
# import password is passed to security(1), whose importer needs legacy PKCS#12.
printf '%s' "$ICONCHANGER_SIGNING_P12" | /usr/bin/base64 -D > "$tmp/identity.p12"
unset ICONCHANGER_SIGNING_P12
openssl=/usr/bin/openssl
"$openssl" pkcs12 -in "$tmp/identity.p12" -nokeys -clcerts \
    -passin env:ICONCHANGER_SIGNING_PASSWORD -out "$tmp/cert.pem"
"$openssl" x509 -in "$tmp/cert.pem" -checkend 0 -noout
"$openssl" x509 -in "$tmp/cert.pem" -outform DER -out "$tmp/cert.der"
identity="$(python3 "$scripts/select-signing-identity.py" "$tmp/cert.der")"

IMPORT_PASSWORD="$("$openssl" rand -hex 32)"
export IMPORT_PASSWORD
"$openssl" pkcs12 -in "$tmp/identity.p12" -nocerts -aes256 \
    -passin env:ICONCHANGER_SIGNING_PASSWORD -passout env:IMPORT_PASSWORD -out "$tmp/key.enc"
unset ICONCHANGER_SIGNING_PASSWORD
"$openssl" pkcs12 -export -in "$tmp/cert.pem" -inkey "$tmp/key.enc" \
    -passin env:IMPORT_PASSWORD -passout env:IMPORT_PASSWORD \
    -keypbe PBE-SHA1-3DES -certpbe PBE-SHA1-3DES -macalg sha1 -out "$tmp/import.p12"
keychain_password="$("$openssl" rand -hex 32)"
security create-keychain -p "$keychain_password" "$keychain"
security set-keychain-settings -lut 300 "$keychain"
security unlock-keychain -p "$keychain_password" "$keychain"
security import "$tmp/import.p12" -P "$IMPORT_PASSWORD" -k "$keychain" -x -T /usr/bin/codesign
unset IMPORT_PASSWORD
security set-key-partition-list -S apple-tool:,apple: -s -k "$keychain_password" "$keychain" >/dev/null
unset keychain_password

# Hosted macOS runners can omit an imported keychain from the search list
# used for chain resolution, even with --keychain. Preserve the existing list.
# The EXIT trap removes the temporary keychain and its search-list entry.
if [[ "${RUNNER_ENVIRONMENT:-}" == github-hosted ]]; then
    python3 - "$keychain" <<'PY'
import shlex
import subprocess
import sys

command = ["/usr/bin/security", "list-keychains", "-d", "user"]
existing = shlex.split(subprocess.check_output(command, text=True))
if sys.argv[1] not in existing:
    subprocess.run([*command, "-s", sys.argv[1], *existing], check=True)
PY
fi

# Match the exact fingerprint reported by Security.framework. Without -v,
# find-identity includes self-signed identities outside Apple's trust chain.
identity="$(printf '%s' "$identity" | tr '[:lower:]' '[:upper:]')"
identities="$(security find-identity -p codesigning "$keychain")"
if ! grep -Fq "$identity" <<< "$identities"; then
    echo "The temporary keychain has no matching code signing identity." >&2
    exit 1
fi

sign=(/usr/bin/codesign --force --sign "$identity" --keychain "$keychain" --timestamp=none)
case "$target" in
    *.app)
        # Xcode strips headers when embedding Sparkle. Re-seal the framework
        # before signing its container. There is no Apple-issued Team ID.
        "${sign[@]}" --options runtime "$target/Contents/Frameworks/Sparkle.framework"
        "${sign[@]}" --options runtime "$target/Contents/Resources/IconChangerCLI"
        "${sign[@]}" --options runtime \
            --entitlements "$scripts/../IconChanger/IconChanger.ad-hoc.entitlements" "$target"
        ;;
    *.dmg) "${sign[@]}" "$target" ;;
    *) echo "Expected an app or disk image." >&2; exit 1 ;;
esac
"$scripts/verify-release-signature.sh" "$target"
