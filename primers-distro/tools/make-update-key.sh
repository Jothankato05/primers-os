#!/bin/bash
# Make the key that signs PRIMERS OS updates. Run it once, on your own
# computer, not on a shared one (docs/updates.md has the steps):
#   tools/make-update-key.sh FOLDER
# Two files appear in FOLDER:
#   primers-updates.asc           public: goes into the repository
#   primers-updates-PRIVATE.asc   SECRET: whoever has it can change every PC.
# Keep a backup of the secret one offline (two USB sticks in different places).
# If it is lost, updates stop until every PC is reinstalled.
set -euo pipefail
[ $# -eq 1 ] || { echo "usage: $0 FOLDER" >&2; exit 2; }
out=$1
public="$out/primers-updates.asc" secret="$out/primers-updates-PRIVATE.asc"
for f in "$public" "$secret"; do
  [ ! -e "$f" ] || { echo "$f already exists: it is never replaced" >&2; exit 1; }
done
command -v gpg >/dev/null || { echo "gpg is missing (Ubuntu: sudo apt install gnupg; Mac: brew install gnupg; Windows: gpg4win.org)" >&2; exit 1; }
mkdir -p "$out"
GNUPGHOME=$(mktemp -d)
export GNUPGHOME
trap 'gpgconf --kill gpg-agent 2>/dev/null || true; rm -rf "$GNUPGHOME"' EXIT
chmod 700 "$GNUPGHOME"
gpg --batch --quiet --passphrase '' --quick-generate-key "PRIMERS OS updates" ed25519 sign never
umask 077
gpg --batch --quiet --armor --export-secret-keys > "$secret"
umask 022
gpg --batch --quiet --armor --export > "$public"
echo
echo "Public key:  $public"
echo "  put it in the repository as primers-distro/config/primers-updates.asc"
echo "SECRET key:  $secret"
echo "  1. GitHub: the repository's Settings > Secrets and variables > Actions >"
echo "     New repository secret, named UPDATES_KEY, with everything in this file"
echo "  2. copy the file to two USB sticks and keep them apart"
echo "  3. delete it from this computer. Never send it to anyone or paste it in a chat."
echo "Fingerprint: $(gpg --batch --with-colons --list-keys | awk -F: '/^fpr:/ {print $10; exit}')"
