#!/bin/sh
# Signs $1 with one lasting identity. macOS ties permissions to the signature, and an ad-hoc one changes every build.
set -e
app="$1"
if [ -n "$PERCH_SIGN_IDENTITY" ]; then exec codesign --force --sign "$PERCH_SIGN_IDENTITY" "$app"; fi

dir="$HOME/Library/Application Support/Perch Signing"
keychain="$dir/signing.keychain-db"
name="Perch Local Signing"
umask 077

if [ ! -f "$dir/ready" ]; then
    [ ! -e "$keychain" ] || { echo "Half-made signing identity in $dir; remove that folder and retry." >&2; exit 1; }
    mkdir -p "$dir"
    tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
    /usr/bin/openssl rand -hex 24 > "$dir/password"
    pass=$(cat "$dir/password")
    cat > "$tmp/conf" <<CONF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $name
[ext]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
CONF
    /usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 7300 -config "$tmp/conf" -keyout "$tmp/key" -out "$tmp/cert" 2>/dev/null
    /usr/bin/openssl pkcs12 -export -inkey "$tmp/key" -in "$tmp/cert" -name "$name" -out "$tmp/p12" -passout "file:$dir/password"
    security create-keychain -p "$pass" "$keychain"
    security set-keychain-settings "$keychain"
    security import "$tmp/p12" -f pkcs12 -k "$keychain" -P "$pass" -T /usr/bin/codesign >/dev/null
    security set-key-partition-list -S apple-tool:,apple: -s -k "$pass" "$keychain" >/dev/null
    touch "$dir/ready"
fi

security unlock-keychain -p "$(cat "$dir/password")" "$keychain"
hash=$(security find-certificate -c "$name" -Z "$keychain" | awk '/SHA-1/ {print $NF}')
codesign --force --sign "$hash" --keychain "$keychain" "$app"
