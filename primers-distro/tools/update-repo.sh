#!/bin/bash
# The PRIMERS OS update source: a signed apt repository in a folder
# (docs/decisions/0009-updates.md), published by publish-update.yml.
#   update-repo.sh add REPO DEB        a new release, for the pilot lab
#   update-repo.sh promote REPO        what the pilot lab runs, for every PC:
#                                      the same file, byte for byte
#   update-repo.sh show REPO           what each channel serves
# add and promote sign with the secret key in UPDATES_KEY, which must match
# the public key in UPDATES_PUBLIC_KEY (the one the PCs trust).
# A channel never goes down a version: PCs wouldn't follow. To undo a release,
# publish the earlier code under a higher version.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=config/build.conf
source "$here/config/build.conf"
die() { echo "update-repo: $*" >&2; exit 1; }

# The version a channel serves, '' for none
serves() {
  local list="$1/dists/$2/main/binary-amd64/Packages"
  [ ! -e "$list" ] || sed -n 's/^Version: //p' "$list" | head -n1
}

import_key() {
  [ -n "${UPDATES_KEY:-}" ] || die "UPDATES_KEY (the secret signing key) isn't set"
  [ -f "$UPDATES_PUBLIC_KEY" ] || die "no public key at $UPDATES_PUBLIC_KEY"
  GNUPGHOME=$(mktemp -d)
  export GNUPGHOME
  trap 'gpgconf --kill gpg-agent 2>/dev/null || true; rm -rf "$GNUPGHOME"' EXIT
  chmod 700 "$GNUPGHOME"
  gpg --batch --quiet --import <<< "$UPDATES_KEY" || die "UPDATES_KEY isn't a usable key"
  signer=$(gpg --batch --with-colons --list-secret-keys | awk -F: '/^fpr:/ {print $10; exit}')
  [ -n "$signer" ] || die "UPDATES_KEY holds no secret key"
  # Two keys in the public file while one replaces the other
  gpg --batch --with-colons --show-keys "$UPDATES_PUBLIC_KEY" | awk -F: '/^fpr:/ {print $10}' | grep -x "$signer" > /dev/null \
    || die "UPDATES_KEY isn't the key the PCs trust ($UPDATES_PUBLIC_KEY)"
}

# Serve one .deb of the pool in a channel, and sign it
publish() {
  local repo=$1 suite=$2 deb=$3 dist="$1/dists/$2" old new arch f
  new=$(dpkg-deb -f "$repo/$deb" Version)
  old=$(serves "$repo" "$suite")
  [ -z "$old" ] || dpkg --compare-versions "$new" gt "$old" \
    || die "$suite already serves $old; $new isn't higher"
  for arch in amd64 i386; do      # PCs also ask for i386 (Wine): the same list
    mkdir -p "$dist/main/binary-$arch/by-hash/SHA256"
    { dpkg-deb -f "$repo/$deb"
      echo "Filename: $deb"
      echo "Size: $(stat -c %s "$repo/$deb")"
      echo "SHA256: $(sha256sum "$repo/$deb" | cut -d' ' -f1)"
      echo; } > "$dist/main/binary-$arch/Packages"
    gzip -9nkf "$dist/main/binary-$arch/Packages"
    # Lists by their checksum, earlier ones too: a PC that reads the source
    # while it is being replaced still finds the list its Release file names
    for f in Packages Packages.gz; do
      cp "$dist/main/binary-$arch/$f" "$dist/main/binary-$arch/by-hash/SHA256/$(sha256sum "$dist/main/binary-$arch/$f" | cut -d' ' -f1)"
    done
  done
  { printf 'Origin: PRIMERS\nLabel: PRIMERS\nSuite: %s\nCodename: %s\n' "$suite" "$suite"
    printf 'Date: %s\nArchitectures: amd64 i386\nComponents: main\nAcquire-By-Hash: yes\n' "$(LC_ALL=C date -Ru)"
    printf 'Description: PRIMERS OS updates (%s)\nSHA256:\n' "$suite"
    (cd "$dist" && find main -type f ! -path '*/by-hash/*' | LC_ALL=C sort | while read -r f; do
      printf ' %s %s %s\n' "$(sha256sum "$f" | cut -d' ' -f1)" "$(stat -c %s "$f")" "$f"
    done); } > "$dist/Release"
  gpg --batch --yes --local-user "$signer" --clearsign -o "$dist/InRelease" "$dist/Release"
  gpg --batch --yes --local-user "$signer" --armor --detach-sign -o "$dist/Release.gpg" "$dist/Release"
  echo "$suite: ${old:-nothing} -> $new"
}

command=${1:-} repo=${2:-}
[ -n "$repo" ] || die "usage: update-repo.sh add REPO DEB | promote REPO | show REPO"
case "$command" in
  add)
    deb=${3:?the .deb}
    [ "$(dpkg-deb -f "$deb" Package)" = primers-os ] || die "$deb isn't the primers-os package"
    version=$(dpkg-deb -f "$deb" Version)
    # The key the PCs will have after this update: without it, or with
    # another one, they would never see the next
    inside=$(dpkg-deb --fsys-tarfile "$deb" | tar -xO ./usr/share/keyrings/primers-updates.asc 2>/dev/null) || inside=
    import_key
    [ "$inside" = "$(cat "$UPDATES_PUBLIC_KEY")" ] || die "$deb doesn't carry the key $UPDATES_PUBLIC_KEY"
    # '~' isn't safe in every web server's addresses
    file="pool/primers-os_${version//\~/-}_all.deb"
    mkdir -p "$repo/pool"
    if [ -e "$repo/$file" ] && ! cmp -s "$deb" "$repo/$file"; then
      die "version $version was published before with other contents"
    fi
    cp "$deb" "$repo/$file"
    publish "$repo" pilot "$file"
    ;;
  promote)
    [ -n "$(serves "$repo" pilot)" ] || die "the pilot channel serves nothing yet"
    file=$(sed -n 's/^Filename: //p' "$repo/dists/pilot/main/binary-amd64/Packages" | head -n1)
    want=$(sed -n 's/^SHA256: //p' "$repo/dists/pilot/main/binary-amd64/Packages" | head -n1)
    [ "$(sha256sum "$repo/$file" | cut -d' ' -f1)" = "$want" ] || die "$file isn't what the pilot lab got"
    import_key
    publish "$repo" stable "$file"
    ;;
  show) for suite in pilot stable; do echo "$suite: $(serves "$repo" $suite)"; done ;;
  *) die "unknown command '$command'" ;;
esac
