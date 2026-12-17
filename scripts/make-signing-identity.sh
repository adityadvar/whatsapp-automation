#!/bin/zsh
# One-time: makes a self-signed code-signing certificate in its own keychain.
# macOS ties a privacy grant to the app's signing identity, so signing every
# build with this certificate keeps the grant across rebuilds.
# Losing this folder means granting access again after the next build.
#
# Everything is made in a temp folder and moved into place only when complete,
# so an interrupted run leaves nothing half-made behind.
set -euo pipefail
umask 077

dir="$HOME/Library/Application Support/wa-export/signing"
keychain="$dir/wa-sign.keychain-db"
name="WA Export Local Signing"

if [[ -e "$keychain" && -e "$dir/keychain-password" ]] \
   && security unlock-keychain -p "$(<"$dir/keychain-password")" "$keychain" 2>/dev/null \
   && security find-identity -p codesigning "$keychain" | grep -q "$name"; then
  security lock-keychain "$keychain" 2>/dev/null || true
  echo "signing identity already set up"
  exit 0
fi

tmp="$(mktemp -d)"
trap 'security delete-keychain "$tmp/wa-sign.keychain-db" 2>/dev/null || true; rm -rf "$tmp"' EXIT
cd "$tmp"

/usr/bin/openssl rand -hex 16 | tr -d '\n' > keychain-password
pw="$(<keychain-password)"

cat > cert.cnf <<'EOF'
[req]
distinguished_name=dn
x509_extensions=ext
prompt=no
[dn]
CN=WA Export Local Signing
[ext]
basicConstraints=critical,CA:false
keyUsage=critical,digitalSignature
extendedKeyUsage=critical,codeSigning
EOF

/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -keyout key.pem -out cert.pem \
  -days 3650 -config cert.cnf 2>/dev/null
/usr/bin/openssl pkcs12 -export -inkey key.pem -in cert.pem -out id.p12 \
  -passout file:keychain-password -name "$name"

security create-keychain -p "$pw" "$tmp/wa-sign.keychain-db"
security unlock-keychain -p "$pw" "$tmp/wa-sign.keychain-db"
security import id.p12 -k "$tmp/wa-sign.keychain-db" -P "$pw" -T /usr/bin/codesign
security set-key-partition-list -S apple-tool:,apple: -s -k "$pw" "$tmp/wa-sign.keychain-db" >/dev/null
security lock-keychain "$tmp/wa-sign.keychain-db"

mkdir -p "$dir"
rm -f "$keychain" "$dir/keychain-password"
mv "$tmp/keychain-password" "$dir/keychain-password"
mv "$tmp/wa-sign.keychain-db" "$keychain"
echo "created: $keychain"
