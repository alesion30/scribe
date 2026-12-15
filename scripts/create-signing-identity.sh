#!/usr/bin/env bash
# Creates the self-signed code signing identity that scripts/build-app.sh signs Scribe.app with.
#
# macOS keeps the microphone, screen recording and calendar grants for as long as the
# signature stays the same. An ad-hoc signature changes with every build and loses them,
# so the app is signed with one fixed certificate that lives only in this Mac's keychain.
# Nothing here is meant for distribution.

set -euo pipefail

NAME="${SCRIBE_CODESIGN_IDENTITY:-Scribe Local Signing}"
KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

# Signing a throwaway copy is the only check that covers the certificate, its key and the key's access.
can_sign() {
    cp /usr/bin/true "$WORK/probe"
    codesign --force --sign "$NAME" "$WORK/probe" > /dev/null 2>&1
}

# An imported key is closed to Apple's tools until its partition list says otherwise, and codesign
# then fails with errSecInternalComponent. Changing it asks for the login keychain password.
allow_codesign() {
    echo "Enter your login keychain password (your Mac login password) to let codesign use the key."
    if ! security set-key-partition-list -S apple-tool:,apple: -s -l "$NAME" -t private "$KEYCHAIN" > /dev/null; then
        echo "Could not open the key of '$NAME' to codesign." >&2
        echo "Delete '$NAME' in Keychain Access (both the certificate and its private key), then run this script again." >&2
        exit 1
    fi
}

# A run that stopped after the import leaves a certificate codesign cannot use yet; finish that one
# instead of reporting it as done.
if security find-certificate -c "$NAME" "$KEYCHAIN" > /dev/null 2>&1; then
    if can_sign; then
        echo "'$NAME' is already in the login keychain and signs; nothing to do."
        exit 0
    fi
    allow_codesign
    can_sign || { echo "'$NAME' still cannot sign. Delete it in Keychain Access and run this script again." >&2; exit 1; }
    echo "'$NAME' can sign now. Build the app with: mise run app"
    exit 0
fi

# The system LibreSSL writes a PKCS#12 that security import reads; OpenSSL 3+ defaults to ciphers it rejects.
OPENSSL=/usr/bin/openssl

"$OPENSSL" req -x509 -newkey rsa:2048 -nodes -days 3650 \
    -subj "/CN=$NAME" \
    -keyout "$WORK/identity-key" -out "$WORK/identity-cert" \
    -addext "basicConstraints=critical,CA:false" \
    -addext "keyUsage=critical,digitalSignature" \
    -addext "extendedKeyUsage=critical,codeSigning" 2> /dev/null

# The export password only lives as long as this script; the keychain holds the key afterwards.
PASSWORD="$(uuidgen)"
"$OPENSSL" pkcs12 -export -name "$NAME" -passout "pass:$PASSWORD" \
    -inkey "$WORK/identity-key" -in "$WORK/identity-cert" -out "$WORK/identity.p12"

# -T lets codesign use the key without asking for the keychain password on every build.
security import "$WORK/identity.p12" -k "$KEYCHAIN" -P "$PASSWORD" -T /usr/bin/codesign > /dev/null

allow_codesign
can_sign || { echo "'$NAME' was created but cannot sign. Delete it in Keychain Access and run this script again." >&2; exit 1; }

echo "Created '$NAME' in the login keychain. Build the app with: mise run app"
