#!/bin/bash
# Creates "Earshot Local Signing", a self-signed code signing certificate, in your login keychain.
# Why: macOS ties permissions (microphone, call audio, accessibility) to the app's signature. Signed with a
# stable certificate, Earshot keeps its permissions across rebuilds. Ad-hoc signing would reset them every build.
# The private key never leaves your keychain. Safe to run twice: it does nothing if the certificate exists.
# Usage: scripts/setup-signing.sh [keychain]   (default: login keychain)
set -euo pipefail
NAME="Earshot Local Signing"
KC="${1:-$HOME/Library/Keychains/login.keychain-db}"
if security find-certificate -c "$NAME" "$KC" >/dev/null 2>&1; then
  echo "\"$NAME\" already in $(basename "$KC")"; exit 0
fi
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
cat > "$TMP/cert.cnf" <<CNF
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
CNF
/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -config "$TMP/cert.cnf" \
  -keyout "$TMP/key.pem" -out "$TMP/cert.pem" 2>/dev/null
PASS=$(/usr/bin/openssl rand -hex 16)
/usr/bin/openssl pkcs12 -export -inkey "$TMP/key.pem" -in "$TMP/cert.pem" -name "$NAME" \
  -out "$TMP/id.p12" -passout "pass:$PASS" 2>/dev/null
# -T lets codesign use the key without asking each build.
security import "$TMP/id.p12" -k "$KC" -P "$PASS" -T /usr/bin/codesign >/dev/null
echo "created \"$NAME\" in $(basename "$KC")"
