#!/bin/bash
# Exercise release policy with a disposable identity. Never read release secrets.
set -euo pipefail
umask 077
root="$(cd "$(dirname "$0")/.." && pwd)"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/iconchanger-certificate.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/scripts" "$tmp/IconChanger"
cp "$root/scripts/"{select-signing-identity.py,sign-release.sh,verify-release-signature.sh} "$tmp/scripts/"
cp "$root/IconChanger/IconChanger.ad-hoc.entitlements" "$tmp/IconChanger/"
cd "$tmp"
openssl=/usr/bin/openssl
export ICONCHANGER_SIGNING_PASSWORD
ICONCHANGER_SIGNING_PASSWORD="$("$openssl" rand -hex 32)"
cat > fixture.cnf <<'EOF'
[req]
distinguished_name=dn
x509_extensions=ext
prompt=no
[dn]
CN=Disposable IconChanger CI identity
[ext]
basicConstraints=critical,CA:FALSE
keyUsage=critical,digitalSignature
extendedKeyUsage=critical,codeSigning
EOF
"$openssl" req -x509 -newkey rsa:2048 -sha256 -days 1 -config fixture.cnf \
    -passout env:ICONCHANGER_SIGNING_PASSWORD -keyout key.enc -out leaf.pem 2>/dev/null
"$openssl" x509 -in leaf.pem -outform DER -out leaf.der
"$openssl" pkcs12 -export -in leaf.pem -inkey key.enc \
    -passin env:ICONCHANGER_SIGNING_PASSWORD -passout env:ICONCHANGER_SIGNING_PASSWORD -out fixture.p12
export ICONCHANGER_SIGNING_P12
ICONCHANGER_SIGNING_P12="$(/usr/bin/base64 -i fixture.p12 | tr -d '\n')"

# A valid certificate with the wrong fingerprint must never reach the importer.
if "$root/scripts/sign-release.sh" ignored.app > rejection.log 2>&1; then
    echo "A wrong release certificate was accepted." >&2
    exit 1
fi
grep -Fq 'not the pinned' rejection.log
shasum -a 256 leaf.der | awk '{print $1}' > scripts/release-certificate.sha256
[[ "$(python3 scripts/select-signing-identity.py leaf.der)" == "$(shasum leaf.der | awk '{print $1}')" ]]
if ICONCHANGER_SIGNING_P12='' scripts/sign-release.sh ignored.app > rejection.log 2>&1; then
    echo "Missing credentials should stop signing." >&2
    exit 1
fi
grep -Fq 'Missing release certificate' rejection.log
if ICONCHANGER_SIGNING_PASSWORD=wrong scripts/sign-release.sh ignored.app > rejection.log 2>&1; then
    echo "An invalid password was accepted." >&2
    exit 1
fi

# CI passes its freshly built app so that this test also exercises the real
# bundle layout, CLI, Sparkle framework, entitlements and both architectures.
if [[ -n "${1:-}" ]]; then
    ditto "$1" IconChanger.app
    scripts/sign-release.sh IconChanger.app
    if "$root/scripts/verify-release-signature.sh" IconChanger.app > rejection.log 2>&1; then
        echo "A test certificate passed the release verification gate." >&2
        exit 1
    fi
    grep -Fq 'not the pinned' rejection.log
    mkdir image
    cp leaf.pem image/fixture.pem
    hdiutil create -quiet -srcfolder image -format UDZO -volname IconChangerTest fixture.dmg
    scripts/sign-release.sh fixture.dmg
fi

echo "PASS: release identity is pinned and missing, wrong or unreadable credentials fail closed"
