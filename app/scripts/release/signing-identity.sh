#!/bin/sh
# Creates, once, the "Shizumi Release" code signing identity in the login keychain.
# A self-signed certificate does not pass Gatekeeper (the first open still asks), but it keeps the same signature
# across versions, so the app's container, its keychain items and Sparkle updates keep trusting the next build.
# With an Apple Developer ID, run release.sh with SIGN_IDENTITY="Developer ID Application: ..." instead.
# Usage: scripts/release/signing-identity.sh
set -eu
NAME="Shizumi Release"
if security find-certificate -c "$NAME" >/dev/null 2>&1; then
  echo "The identity \"$NAME\" is already in the Keychain."; exit 0
fi
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
cat > "$TMP/cert.cnf" <<CNF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $NAME
[ext]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
CNF
openssl req -x509 -newkey rsa:3072 -nodes -days 7300 -config "$TMP/cert.cnf" \
  -keyout "$TMP/key.pem" -out "$TMP/cert.pem" 2>/dev/null
PASS="$(openssl rand -hex 16)"
openssl pkcs12 -export -legacy -inkey "$TMP/key.pem" -in "$TMP/cert.pem" -name "$NAME" \
  -out "$TMP/id.p12" -passout "pass:$PASS" 2>/dev/null \
  || openssl pkcs12 -export -inkey "$TMP/key.pem" -in "$TMP/cert.pem" -name "$NAME" -out "$TMP/id.p12" -passout "pass:$PASS"
security import "$TMP/id.p12" -k "$HOME/Library/Keychains/login.keychain-db" -P "$PASS" -T /usr/bin/codesign
# Trust it for code signing only; macOS asks for your password once.
security add-trusted-cert -p codeSign -k "$HOME/Library/Keychains/login.keychain-db" "$TMP/cert.pem"
echo "Done: \"$NAME\" created. Keep a backup of it (Keychain Access > Export): without it the next versions change signature."
