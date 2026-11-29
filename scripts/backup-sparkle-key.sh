#!/bin/zsh
# Backs up this fork's Sparkle EdDSA update-signing key (keychain account "vespertine-td"; VESPERTINE_SPARKLE_ACCOUNT overrides)
# into an AES-256 encrypted disk image, copied to iCloud Drive and ~/Documents.
# You choose the image password interactively; the plaintext key only ever exists
# in a private temporary folder that is removed afterwards.
#
# Restore on a new Mac (after mounting the image with your password):
#   build/DDR/SourcePackages/artifacts/sparkle/Sparkle/bin/generate_keys --account vespertine-td -f "/Volumes/vespertine-td Sparkle Key/vespertine-td-sparkle-private-key.txt"
set -euo pipefail
cd "$(dirname $0)/.."

tools=$(dirname "$(find build -path '*artifacts/sparkle/Sparkle/bin/generate_keys' | head -1)")
[[ -x $tools/generate_keys ]] || { print -u2 "Sparkle tools not found; build the project once first."; exit 1; }
account=${VESPERTINE_SPARKLE_ACCOUNT:-vespertine-td}   # this fork's key (upstream's is "nocturne")
public=$("$tools/generate_keys" --account "$account" -p)

stamp=$(date +%Y-%m-%d)
image="$account-Sparkle-Key-$stamp.dmg"
icloud="$HOME/Library/Mobile Documents/com~apple~CloudDocs/Vespertine Backups"
local_copy="$HOME/Documents/Vespertine Backups"

work=$(mktemp -d)
chmod 700 "$work"
trap 'rm -rf "$work"' EXIT
mkdir "$work/payload"

"$tools/generate_keys" --account "$account" -x "$work/payload/$account-sparkle-private-key.txt"
cat > "$work/payload/README.txt" <<EOF
Vespertine — Sparkle EdDSA update-signing key
Backed up: $stamp
Keychain account: $account
Public key (must match SUPublicEDKey in project.yml): $public

Restore:
  generate_keys --account $account -f $account-sparkle-private-key.txt
(generate_keys ships with Sparkle: build/DDR/SourcePackages/artifacts/sparkle/Sparkle/bin/)

Anyone with this key can sign updates that installed copies of Vespertine will accept.
Keep this image and its password private.
EOF

print "Choose a password for the encrypted backup image (store it in the Passwords app)."
hdiutil create -quiet -encryption AES-256 -fs APFS -volname "$account Sparkle Key" \
  -srcfolder "$work/payload" "$work/$image"

mkdir -p "$icloud" "$local_copy"
cp "$work/$image" "$icloud/$image"
cp "$work/$image" "$local_copy/$image"
print "Encrypted backup saved to:"
print "  $icloud/$image"
print "  $local_copy/$image"
hdiutil imageinfo "$local_copy/$image" | grep -E "Encrypted|Format:" || true
