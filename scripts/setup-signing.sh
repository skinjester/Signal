#!/usr/bin/env bash
# Create a self-signed certificate so local builds keep a stable identity.
set -euo pipefail
name="SIGNAL Development"
if security find-identity -p codesigning | grep -q "\"$name\""; then
  echo "$name already exists."
  exit 0
fi
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
cat > "$work/cert.cnf" <<EOF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $name
[ext]
basicConstraints = critical, CA:false
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
EOF
/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -config "$work/cert.cnf" \
  -keyout "$work/key.pem" -out "$work/cert.pem" 2>/dev/null
password="$(/usr/bin/openssl rand -hex 16)"
/usr/bin/openssl pkcs12 -export -inkey "$work/key.pem" -in "$work/cert.pem" -name "$name" \
  -out "$work/identity.p12" -passout "pass:$password"
keychain="$(security default-keychain -d user | tr -d ' "')"
security import "$work/identity.p12" -k "$keychain" -P "$password" -T /usr/bin/codesign
echo "Created $name in $keychain."
