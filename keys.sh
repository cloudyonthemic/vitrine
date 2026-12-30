#!/bin/sh
# The two keys that releases are signed with. They stay in this Mac's keychain, never in the repository.
#
#   ./keys.sh make            makes them, once
#   ./keys.sh backup FILE     saves both in one file, locked with a password you choose
#   ./keys.sh restore FILE    puts them on another Mac
#   ./keys.sh public          shows the public half of the update key, which is in assets/Info.plist
#
# The update key proves that a new version is ours: without it, no installed copy can ever be updated.
# The certificate gives every version the same signature, so that macOS keeps the permissions it was given.
set -eu
cd "$(dirname "$0")"
update="Vitrine update key"
locker="Vitrine signing keychain"
chain="$HOME/Library/Keychains/vitrine-signing.keychain-db"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
umask 077

have() { security find-generic-password -s "$1" >/dev/null 2>&1; }
secret() { security find-generic-password -s "$1" -w; }
# Through standard input, so that the secret isn't in the list of running commands.
keep() { printf 'add-generic-password -a vitrine -s "%s" -w "%s"\n' "$1" "$2" | security -i >/dev/null; }
unlock() { printf 'unlock-keychain -p "%s" "%s"\n' "$(secret "$locker")" "$chain" | security -i >/dev/null; }
# Puts a certificate and its key, $1 with the password $2, in a keychain that codesign may use without asking.
install() {
    keep "$locker" "$(openssl rand -hex 24)"
    p=$(secret "$locker")
    printf 'create-keychain -p "%s" "%s"\nset-keychain-settings "%s"\nunlock-keychain -p "%s" "%s"\nimport "%s" -k "%s" -f pkcs12 -P "%s" -T /usr/bin/codesign\nset-key-partition-list -S apple-tool:,apple: -s -k "%s" "%s"\n' \
        "$p" "$chain" "$chain" "$p" "$chain" "$1" "$chain" "$2" "$p" "$chain" | security -i >/dev/null
}

case "${1:-}" in
make)
    if have "$update" || have "$locker" || [ -e "$chain" ]; then echo "This Mac has them already." >&2; exit 1; fi
    keep "$update" "$(openssl rand -base64 32)"
    printf '[req]\ndistinguished_name=dn\nx509_extensions=ext\nprompt=no\n[dn]\nCN=Vitrine\n[ext]\nbasicConstraints=critical,CA:false\nkeyUsage=critical,digitalSignature\nextendedKeyUsage=critical,codeSigning\n' > "$tmp/req"
    /usr/bin/openssl req -x509 -newkey rsa:3072 -nodes -sha256 -days 9125 -config "$tmp/req" -keyout "$tmp/key" -out "$tmp/cert" 2>/dev/null
    /usr/bin/openssl pkcs12 -export -inkey "$tmp/key" -in "$tmp/cert" -name Vitrine -out "$tmp/p12" -passout pass:vitrine
    install "$tmp/p12" vitrine
    echo "Made. Now save a copy somewhere safe: ./keys.sh backup FILE"
    ;;
backup)
    unlock
    mkdir "$tmp/keys"
    secret "$update" > "$tmp/keys/update"
    security export -k "$chain" -t identities -f pkcs12 -P vitrine -o "$tmp/keys/cert.p12" >/dev/null
    tar -C "$tmp" -cf "$tmp/all" keys
    /usr/bin/openssl enc -aes-256-cbc -pbkdf2 -iter 600000 -salt -in "$tmp/all" -out "$2"
    echo "Saved $2. Keep it off this Mac, and don't lose the password."
    ;;
restore)
    if have "$update" || have "$locker"; then echo "This Mac has them already." >&2; exit 1; fi
    /usr/bin/openssl enc -d -aes-256-cbc -pbkdf2 -iter 600000 -in "$2" -out "$tmp/all"
    tar -C "$tmp" -xf "$tmp/all"
    keep "$update" "$(cat "$tmp/keys/update")"
    install "$tmp/keys/cert.p12" vitrine
    echo "Restored."
    ;;
unlock) unlock ;;
chain) echo "$chain" ;;
identity) security find-identity -p codesigning "$chain" | awk '/"Vitrine"/ { print $2; exit }' ;;
update) secret "$update" ;;
public)
    printf 'import CryptoKit\nimport Foundation\nlet k = Data(base64Encoded: readLine()!)!\nprint(try Curve25519.Signing.PrivateKey(rawRepresentation: k).publicKey.rawRepresentation.base64EncodedString())\n' > "$tmp/public.swift"
    secret "$update" | xcrun swift "$tmp/public.swift"
    ;;
*) sed -n '2,11p' "$0"; exit 1 ;;
esac
