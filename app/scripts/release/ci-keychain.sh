#!/bin/bash
# Puts the signing identity in a keychain of its own on a GitHub runner, for release.sh. Never run it on your Mac.
# With SIGNING_CERTIFICATE (base64 of the .p12) and SIGNING_CERTIFICATE_PASSWORD it imports the real identity;
# with REHEARSAL=true it makes throwaway keys instead, which only prove that the steps work.
# Writes to $GITHUB_ENV: SIGN_KEYCHAIN and SPARKLE_KEY_FILE, both inside $RUNNER_TEMP.
set -euo pipefail
umask 077
[[ ${GITHUB_ACTIONS:-} == true ]] || { echo "Only for a GitHub runner."; exit 1; }
NAME="Shizumi Release"
KEYS="$RUNNER_TEMP/keys"; mkdir -p "$KEYS"
KEYCHAIN="$KEYS/release.keychain-db"
SPARKLE_KEY_FILE="$KEYS/sparkle.txt"

if [[ ${REHEARSAL:-false} == true ]]; then
  SIGNING_CERTIFICATE_PASSWORD="$(openssl rand -hex 16)"; export SIGNING_CERTIFICATE_PASSWORD
  printf '[req]\ndistinguished_name=dn\nx509_extensions=ext\nprompt=no\n[dn]\nCN=%s\n[ext]\nbasicConstraints=critical,CA:false\nkeyUsage=critical,digitalSignature\nextendedKeyUsage=critical,codeSigning\n' \
    "$NAME" > "$KEYS/cert.cnf"
  /usr/bin/openssl req -x509 -newkey rsa:3072 -nodes -days 2 -config "$KEYS/cert.cnf" \
    -keyout "$KEYS/key.pem" -out "$KEYS/cert.pem" 2>/dev/null
  /usr/bin/openssl pkcs12 -export -inkey "$KEYS/key.pem" -in "$KEYS/cert.pem" -name "$NAME" \
    -out "$KEYS/id.p12" -passout env:SIGNING_CERTIFICATE_PASSWORD
  openssl rand -base64 32 | tr -d '\n' > "$SPARKLE_KEY_FILE"
else
  : "${SIGNING_CERTIFICATE:?missing secret}" "${SIGNING_CERTIFICATE_PASSWORD:?missing secret}" "${SPARKLE_PRIVATE_KEY:?missing secret}"
  printf %s "$SIGNING_CERTIFICATE" | base64 -D > "$KEYS/id.p12"
  printf %s "$SPARKLE_PRIVATE_KEY" | tr -d '\n' > "$SPARKLE_KEY_FILE"
fi

PASSWORD="$(openssl rand -hex 16)"
security create-keychain -p "$PASSWORD" "$KEYCHAIN"
security set-keychain-settings -lut 7200 "$KEYCHAIN"
security unlock-keychain -p "$PASSWORD" "$KEYCHAIN"
security import "$KEYS/id.p12" -k "$KEYCHAIN" -P "$SIGNING_CERTIFICATE_PASSWORD" -T /usr/bin/codesign >/dev/null
# Without this list codesign would open a dialog that nobody can answer.
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$PASSWORD" "$KEYCHAIN" >/dev/null
# codesign --keychain only finds an identity in a keychain that is also on the search list.
# shellcheck disable=SC2046
security list-keychains -d user -s "$KEYCHAIN" $(security list-keychains -d user | tr -d '"')
rm -f "$KEYS/id.p12" "$KEYS/key.pem" "$KEYS/cert.pem" "$KEYS/cert.cnf"
{ echo "SIGN_KEYCHAIN=$KEYCHAIN"; echo "SPARKLE_KEY_FILE=$SPARKLE_KEY_FILE"; } >> "$GITHUB_ENV"
echo "Keychain ready."
