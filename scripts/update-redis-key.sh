#!/bin/bash
# Redis revoked the key that signed packages.redis.io on December 16, 2026, after it was stolen:
# https://redis.io/docs/latest/operate/oss_and_stack/install/install-stack/apt/#signing-key-change
#
# Removes the old key and, where the Redis package source is used, installs the new one.
# Usage: update-redis-key.sh [install]    "install" gets the new key on a server without Redis too
set -euo pipefail

OLD=54318FA4052D1E61A6B6F7BB5F4349D6BF53AA0C
NEW=7D18B3118601AE8E7164060C1DAFBC586C45B649
KEY=/usr/share/keyrings/redis-archive-keyring.gpg
APT=/etc/apt

if ! command -v gpg >/dev/null; then
    [ "${1:-}" != install ] && exit 0
    echo "gpg is not installed" >&2; exit 1
fi

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
export GNUPGHOME="$TMP"

fingerprints() { # of the main keys in a file, one per line
    { gpg --batch --show-keys --with-colons "$1" 2>/dev/null || true; } |
        awk -F: '$1 == "pub" { main = 1 } $1 == "fpr" && main { print $10; main = 0 }'
}

for file in /usr/share/keyrings/* $APT/keyrings/* $APT/trusted.gpg $APT/trusted.gpg.d/*; do
    [ -f "$file" ] || continue
    found=$(fingerprints "$file")
    grep -qx "$OLD" <<<"$found" || continue
    if [ "$(wc -l <<<"$found")" -eq 1 ]; then
        rm -f "$file"
    elif ! gpg --batch --yes --no-default-keyring --keyring "$file" --delete-keys "$OLD" 2>/dev/null; then
        echo "Remove the revoked Redis key $OLD from $file yourself" >&2; exit 1
    fi
    echo "Removed the revoked Redis key from $file"
done

sources=$(grep -lsE '^deb .*packages\.redis\.io' $APT/sources.list $APT/sources.list.d/*.list || true)
if [ -z "$sources" ] && [ "${1:-}" != install ]; then exit 0; fi

if [ "$(fingerprints "$KEY")" != "$NEW" ]; then
    if ! curl -fsSL --retry 3 https://packages.redis.io/keys/deb -o "$TMP/key.asc"; then
        echo "Could not download the Redis signing key. Try again later." >&2; exit 1
    fi
    if [ "$(fingerprints "$TMP/key.asc")" != "$NEW" ]; then
        echo "The downloaded Redis signing key is not the expected one ($NEW). It was not installed." >&2; exit 1
    fi
    gpg --batch --yes --dearmor -o "$TMP/key.gpg" "$TMP/key.asc"
    install -m 644 "$TMP/key.gpg" "$KEY"
    echo "Installed the new Redis signing key"
fi

# Older sources may use another key file, or none
for file in $sources; do
    sed -i -E "/packages\.redis\.io/{s#signed-by=[^] ]+#signed-by=$KEY#;s#^deb +https?:#deb [signed-by=$KEY] https:#}" "$file"
done
