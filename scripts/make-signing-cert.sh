#!/bin/bash
# Creates a self-signed code-signing certificate, "Tapper Local Signing", in
# the login keychain (once). build-app.sh signs with it when it exists.
#
# Why: an ad hoc signature changes with every build, and macOS ties the
# Accessibility / Input Monitoring / Microphone permissions to it, so each
# rebuild silently loses them (the app still shows in System Settings, but
# the entry no longer matches). With a fixed certificate the app's identity
# stays the same across builds and the permissions stick.
#
# Only for local development builds. Releases should use a Developer ID.
# Remove it with: security delete-identity -c "Tapper Local Signing"
set -euo pipefail

NAME="Tapper Local Signing"
KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"

if security find-certificate -c "$NAME" "$KEYCHAIN" >/dev/null 2>&1; then
    echo "\"$NAME\" already exists"
    exit 0
fi

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

cat > "$TMP/cert.cnf" <<EOF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $NAME
[ext]
basicConstraints = critical, CA:false
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
EOF

openssl req -x509 -newkey rsa:2048 -nodes -days 3650 \
    -config "$TMP/cert.cnf" -keyout "$TMP/key.pem" -out "$TMP/cert.pem" 2>/dev/null

# macOS's importer only reads the older PKCS#12 encryption.
PASS=tapper
LEGACY=()
openssl pkcs12 -help 2>&1 | grep -q -- "-legacy" && LEGACY=(-legacy)
openssl pkcs12 -export "${LEGACY[@]}" -inkey "$TMP/key.pem" -in "$TMP/cert.pem" \
    -name "$NAME" -passout "pass:$PASS" -out "$TMP/id.p12"

# -T: let codesign use the key without a keychain prompt each build.
security import "$TMP/id.p12" -k "$KEYCHAIN" -P "$PASS" -T /usr/bin/codesign >/dev/null
echo "created \"$NAME\" in the login keychain"
