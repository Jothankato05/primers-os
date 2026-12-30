#!/bin/bash
# Build the primers-os package: the whole PRIMERS layer as one .deb
# (docs/decisions/0009-updates.md). The image installs it, and so do updates.
#   tools/build-deb.sh [--version VERSION] OUT-DIR      prints the .deb's path
# Needs only dpkg-deb, tar and Python; no root. The same commit gives the same
# file. UPDATES_URL and UPDATES_PUBLIC_KEY override where updates come from
# (config/build.conf); without the key file the package has no update source.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
repo="$(cd "$here/.." && pwd)"
# shellcheck source=config/build.conf
source "$here/config/build.conf"

version=$(cat "$here/package/VERSION")
if [ "${1:-}" = "--version" ]; then version=$2; shift 2; fi
[ $# -eq 1 ] || { echo "usage: $0 [--version VERSION] OUT-DIR" >&2; exit 2; }
out=$1
dpkg --validate-version "$version"
mkdir -p "$out"
root=$(mktemp -d)
trap 'rm -rf "$root"' EXIT

# put SRC DEST [tar options]: a tree from the checkout, whatever its owner and umask
put() {
  local src=$1 dest="$root/$2"
  shift 2
  mkdir -p "$dest"
  tar -C "$src" --exclude='__pycache__' --exclude='*.pyc' "$@" -cf - . | tar -C "$dest" --no-same-owner -xf -
}

put "$here/overlays" . --exclude-from=<(sed 's|^|./|' "$here/package/image-only")
put "$repo/primers-os" usr/share/primers/brain \
  --exclude='./logs' --exclude='./tests' --exclude='./.pytest_cache' --exclude='./CHANGELOG.md'
# The project's documentation, offline on every PC (pilot guide, benchmarks,
# decisions); systemd units link to it
put "$repo/docs" usr/share/doc/primers --exclude='./superpowers'
# The knowledge base (Ask Primers): one source in the repository, installed
# where the brain loads it
install -D "$repo/docs/knowledge/PRIMERS_KNOWLEDGE.md" "$root/usr/share/primers/knowledge/PRIMERS_KNOWLEDGE.md"
put "$repo/branding/primers-os-logo/png" usr/share/primers/branding/png
put "$repo/branding/primers-os-logo/svg" usr/share/primers/branding/svg
put "$repo/primers-lite-bee/litebee" usr/share/primers/lite-bee/litebee
install -D "$repo/primers-lite-bee/lite-bee" "$root/usr/bin/lite-bee"
for size in 16 24 32 48 64 128 256; do
  install -D "$repo/primers-lite-bee/litebee/assets/lite-bee-$size.png" \
    "$root/usr/share/icons/hicolor/${size}x${size}/apps/lite-bee.png"
done

# Where updates come from: the address, and the key that must sign them
echo "$UPDATES_URL" > "$root/usr/share/primers/updates-url"
if [ -f "$UPDATES_PUBLIC_KEY" ]; then
  if grep -q 'PRIVATE KEY' "$UPDATES_PUBLIC_KEY"; then echo "$UPDATES_PUBLIC_KEY holds a private key" >&2; exit 1; fi
  install -D "$UPDATES_PUBLIC_KEY" "$root/usr/share/keyrings/primers-updates.asc"
else
  echo "W: no update key ($UPDATES_PUBLIC_KEY): PCs with this build get no PRIMERS updates" >&2
fi

# Modes don't depend on the checkout: programs run, everything else is read
find "$root" -type d -exec chmod 0755 {} +
find "$root" -type f -exec chmod 0644 {} +
find "$root/usr/bin" "$root/usr/lib/primers" "$root/etc/initramfs-tools/hooks" -type f ! -name '*.json' -exec chmod 0755 {} +
chmod 0755 "$root/etc/skel/.config/openbox/autostart"

size=$(du -sk --apparent-size "$root" | cut -f1)
mkdir -p "$root/DEBIAN"
install -m 0755 "$here"/package/{preinst,postinst,prerm} "$root/DEBIAN/"
sed -e "s/@VERSION@/$version/" -e "s/@SIZE@/$size/" "$here/package/control" > "$root/DEBIAN/control"
# Settings people may change are kept by updates (conffiles). Not the program
# files that have to live in /etc: units, the exam's X session script and the
# initramfs hook always match the rest of the package.
(cd "$root" && find etc -type f ! -path 'etc/systemd/system/*' ! -path 'etc/X11/Xsession.d/*' \
  ! -path 'etc/initramfs-tools/*' | LC_ALL=C sort | sed 's|^|/|') > "$root/DEBIAN/conffiles"
(cd "$root" && find etc usr -type f -print0 | LC_ALL=C sort -z | xargs -0 md5sum) > "$root/DEBIAN/md5sums"
chmod 0644 "$root"/DEBIAN/{control,conffiles,md5sums}

SOURCE_DATE_EPOCH=${SOURCE_DATE_EPOCH:-$(git -C "$repo" log -1 --format=%ct 2>/dev/null || date +%s)}
export SOURCE_DATE_EPOCH
find "$root" -exec touch -h -d "@$SOURCE_DATE_EPOCH" {} +
deb="$out/primers-os_${version}_all.deb"
dpkg-deb --root-owner-group -Zxz --build "$root" "$deb" >/dev/null
echo "$deb"
