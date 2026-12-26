#!/bin/bash
# The two keys of a release: the "Shizumi Release" code signing identity and the Sparkle update key.
#   keys.sh create   creates what is missing in the login keychain and keeps a backup of both in ~/Shizumi-keys
#   keys.sh upload   stores that backup as secrets of the "release" environment on GitHub, for the Release workflow
# No key or password is ever printed or passed as a command argument, except to `security import`, which has no other way.
# A self-signed certificate does not pass Gatekeeper (the first open still asks), but it keeps the same signature
# across versions, so the app's container, its keychain items and Sparkle updates keep trusting the next build.
set -euo pipefail
umask 077
NAME="Shizumi Release"
REPO="${REPO:-Lapo-Bardotti/shizumi}"
ENVIRONMENT="release"
BACKUP="${BACKUP:-$HOME/Shizumi-keys}"
P12="$BACKUP/shizumi-release.p12"
SPARKLE_KEY="$BACKUP/sparkle-private-key.txt"
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
GENERATE_KEYS="$ROOT/.build/artifacts/sparkle/Sparkle/bin/generate_keys"
LOGIN="$HOME/Library/Keychains/login.keychain-db"

need_sparkle() {
  [[ -x $GENERATE_KEYS ]] || swift package --package-path "$ROOT" resolve
  [[ -x $GENERATE_KEYS ]] || { echo "Sparkle tools not found in $GENERATE_KEYS"; exit 1; }
}

create_identity() {
  if security find-certificate -c "$NAME" >/dev/null 2>&1; then
    echo "The identity \"$NAME\" is already in the Keychain."
    [[ -f $P12 ]] || echo "It has no backup yet: Keychain Access > My Certificates > \"$NAME\" > Export, to $P12"
    return
  fi
  [[ ! -e $P12 ]] || { echo "$P12 exists, but the identity is not in the Keychain. Open that file to import it."; exit 1; }
  local again tmp
  read -rsp "Choose a password for the backup file: " P12_PASSWORD; echo
  read -rsp "Once more: " again; echo
  [[ -n $P12_PASSWORD && $P12_PASSWORD == "$again" ]] || { echo "Empty, or the two do not match."; exit 1; }
  export P12_PASSWORD
  tmp="$(mktemp -d)"; trap "rm -rf '$tmp'" EXIT
  cat > "$tmp/cert.cnf" <<CNF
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
  # The system's LibreSSL writes a file that `security` reads; other OpenSSL versions may not.
  /usr/bin/openssl req -x509 -newkey rsa:3072 -nodes -days 7300 -config "$tmp/cert.cnf" \
    -keyout "$tmp/key.pem" -out "$tmp/cert.pem" 2>/dev/null
  /usr/bin/openssl pkcs12 -export -inkey "$tmp/key.pem" -in "$tmp/cert.pem" -name "$NAME" \
    -out "$tmp/id.p12" -passout env:P12_PASSWORD
  security import "$tmp/id.p12" -k "$LOGIN" -P "$P12_PASSWORD" -T /usr/bin/codesign >/dev/null
  mv "$tmp/id.p12" "$P12"
  # Trust it for code signing only; macOS asks for your password once.
  security add-trusted-cert -p codeSign -k "$LOGIN" "$tmp/cert.pem"
  echo "Created \"$NAME\"."
}

create_sparkle_key() {
  need_sparkle
  "$GENERATE_KEYS" -p >/dev/null 2>&1 || "$GENERATE_KEYS" >/dev/null
  [[ -f $SPARKLE_KEY ]] || "$GENERATE_KEYS" -x "$SPARKLE_KEY" >/dev/null
  echo "The Sparkle key is in the Keychain."
}

create() {
  mkdir -p "$BACKUP"
  create_identity
  create_sparkle_key
  echo "Backup in $BACKUP. Copy that folder and the password to a password manager or a disk away from this Mac:"
  echo "without them the next versions change signature, and installed apps stop accepting updates."
}

upload() {
  command -v gh >/dev/null || { echo "gh is missing (brew install gh; gh auth login)."; exit 1; }
  [[ -f $P12 && -f $SPARKLE_KEY ]] || { echo "The backup in $BACKUP is not complete. Run: $0 create"; exit 1; }
  # On a private repository of a free account, environments and their protection do not exist.
  [[ $(gh api "repos/$REPO" -q .private) == false ]] \
    || { echo "$REPO is private: make it public first, so the secrets can be limited to the main branch."; exit 1; }
  read -rsp "Password of $P12: " P12_PASSWORD; echo
  export P12_PASSWORD
  /usr/bin/openssl pkcs12 -in "$P12" -passin env:P12_PASSWORD -noout 2>/dev/null \
    || { echo "That password does not open the file."; exit 1; }
  # Only the main branch reaches the secrets, and every run waits for the owner's approval.
  printf '{"reviewers":[{"type":"User","id":%s}],"deployment_branch_policy":{"protected_branches":false,"custom_branch_policies":true}}' \
    "$(gh api user -q .id)" | gh api -X PUT "repos/$REPO/environments/$ENVIRONMENT" --input - >/dev/null
  if ! gh api "repos/$REPO/environments/$ENVIRONMENT/deployment-branch-policies" -q '.branch_policies[].name' | grep -qx main; then
    gh api -X POST "repos/$REPO/environments/$ENVIRONMENT/deployment-branch-policies" -f name=main >/dev/null
  fi
  base64 -i "$P12" | gh secret set SIGNING_CERTIFICATE --repo "$REPO" --env "$ENVIRONMENT"
  printf %s "$P12_PASSWORD" | gh secret set SIGNING_CERTIFICATE_PASSWORD --repo "$REPO" --env "$ENVIRONMENT"
  gh secret set SPARKLE_PRIVATE_KEY --repo "$REPO" --env "$ENVIRONMENT" < "$SPARKLE_KEY"
  echo "Done: three secrets in the \"$ENVIRONMENT\" environment of $REPO."
}

case "${1:-}" in
  create) create ;;
  upload) upload ;;
  *) echo "Usage: scripts/release/keys.sh create | upload"; exit 64 ;;
esac
