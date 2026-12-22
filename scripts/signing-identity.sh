#!/bin/bash
# Create (or remove) a private code-signing identity for Macaw in your login
# keychain, so macOS keeps Macaw's permissions when you update it.
#
# Why: macOS ties Accessibility, Input Monitoring and Microphone to the app's code
# signature. The default ad-hoc build is a new identity every time, so every update asks
# for the permissions again. Builds signed with this identity are the same app to macOS.
#
# The key now guards those permissions, so it is made to ask you every time:
#   - no app may use it without your approval, not even codesign or security: each
#     build shows a keychain prompt. Enter your login password and click "Allow".
#     Never "Always Allow": that would let any program sign code as Macaw,
#     silently, and so use its permissions;
#   - it can't be exported, and the certificate is good for code signing only;
#   - it exists only on this Mac.
#
# Usage:  scripts/signing-identity.sh            create it (once)
#         scripts/signing-identity.sh --remove   delete it (permissions then reset on the next install)
set -euo pipefail

NAME="macaw local signing"
KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"

exists() { security find-certificate -c "$NAME" "$KEYCHAIN" >/dev/null 2>&1; }

if [[ "${1:-}" == "--remove" ]]; then
  if exists; then
    security delete-identity -c "$NAME" "$KEYCHAIN" >/dev/null
    echo "Deleted \"$NAME\". The next ./install.sh signs ad hoc and asks for the permissions again."
  else
    echo "There is no \"$NAME\" identity."
  fi
  exit 0
fi

if exists; then
  echo "\"$NAME\" already exists; ./install.sh uses it."
  exit 0
fi

umask 077
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

cat > "$WORK/cert.cnf" <<EOF
[ req ]
distinguished_name = dn
x509_extensions = ext
prompt = no
[ dn ]
CN = $NAME
[ ext ]
basicConstraints = critical, CA:false
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
subjectKeyIdentifier = hash
EOF
# macOS's own LibreSSL: its PKCS#12 files are ones the keychain can import.
/usr/bin/openssl req -x509 -newkey rsa:3072 -sha256 -days 3650 -nodes \
  -keyout "$WORK/key.pem" -out "$WORK/cert.pem" -config "$WORK/cert.cnf" 2>/dev/null
PASS="$(/usr/bin/openssl rand -hex 24)"
/usr/bin/openssl pkcs12 -export -inkey "$WORK/key.pem" -in "$WORK/cert.pem" \
  -name "$NAME" -out "$WORK/identity.p12" -passout "pass:$PASS"
rm -f "$WORK/key.pem"

# -x: the private key can't be exported. -T "": no application may use it without asking.
security import "$WORK/identity.p12" -k "$KEYCHAIN" -P "$PASS" -x -T "" >/dev/null

echo "Created \"$NAME\" in your login keychain."
echo "From now on ./install.sh signs with it, and updates keep Macaw's permissions."
echo "Each build shows a keychain prompt: enter your login password and click Allow (not Always Allow)."
