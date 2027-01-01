#!/bin/bash
# The signed update source (tools/update-repo.sh, make-update-key.sh) with a
# real apt as the PC: what it accepts and what it refuses. Needs no root:
# apt works in a folder of its own.
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
work=$(mktemp -d)
server=
trap '[ -z "$server" ] || kill "$server"; rm -rf "$work"' EXIT
fails=0
check() {   # check NAME COMMAND...
  local name=$1; shift
  if "$@" > "$work/out" 2>&1; then echo "PASS  $name"; else
    echo "FAIL  $name"; sed 's/^/      /' "$work/out" | tail -12; fails=$((fails + 1)); fi
}
refused() {   # refused NAME MESSAGE COMMAND...
  local name=$1 message=$2; shift 2
  if "$@" > "$work/out" 2>&1 || ! grep -qi -- "$message" "$work/out"; then
    echo "FAIL  $name"; sed 's/^/      /' "$work/out" | tail -12; fails=$((fails + 1)); else echo "PASS  $name"; fi
}
is() { [ "$1" = "$2" ] || { echo "got '$1', want '$2'"; return 1; }; }
tool() { "$here/tools/update-repo.sh" "$@"; }

"$here/tools/make-update-key.sh" "$work/keys" > "$work/key.log" 2>&1 || { cat "$work/key.log"; exit 1; }
"$here/tools/make-update-key.sh" "$work/other" > /dev/null 2>&1
export UPDATES_PUBLIC_KEY="$work/keys/primers-updates.asc"
secret() { cat "$work/$1/primers-updates-PRIVATE.asc"; }
UPDATES_KEY=$(secret keys); export UPDATES_KEY
check "the secret key is for its owner only" is "$(stat -c %a "$work/keys/primers-updates-PRIVATE.asc")" 600
check "the public file holds no secret" bash -c "! grep -q PRIVATE '$UPDATES_PUBLIC_KEY'"
refused "a key is never replaced" "already exists" "$here/tools/make-update-key.sh" "$work/keys"

export SOURCE_DATE_EPOCH=1700000000
for v in 1.0~rc4 1.0~rc5 1.0~rc6; do "$here/tools/build-deb.sh" --version $v "$work/debs" > /dev/null || exit 1; done
UPDATES_PUBLIC_KEY=/nonexistent "$here/tools/build-deb.sh" --version 9 "$work/nokey" > /dev/null 2>&1
deb() { echo "$work/debs/primers-os_$1_all.deb"; }
repo="$work/site"

echo "== Publishing"
refused "nothing to promote yet" "serves nothing yet" tool promote "$repo"
check "a release goes to the pilot lab" tool add "$repo" "$(deb 1.0~rc4)"
check "and only there" is "$(tool show "$repo" | tr '\n' ' ')" "pilot: 1.0~rc4 stable:  "
check "promoted, every PC gets it" tool promote "$repo"
check "both channels" is "$(tool show "$repo" | tr '\n' ' ')" "pilot: 1.0~rc4 stable: 1.0~rc4 "
check "the next release" tool add "$repo" "$(deb 1.0~rc5)"
check "stable stays until it is promoted" is "$(tool show "$repo" | tr '\n' ' ')" "pilot: 1.0~rc5 stable: 1.0~rc4 "
refused "a channel never goes down" "isn't higher" tool add "$repo" "$(deb 1.0~rc4)"
refused "a build without the key isn't published" "doesn't carry the key" tool add "$repo" "$work/nokey/primers-os_9_all.deb"
refused "nor one signed with another key" "isn't the key the PCs trust" env UPDATES_KEY="$(secret other)" "$here/tools/update-repo.sh" add "$repo" "$(deb 1.0~rc6)"
refused "nor one without the secret key" "UPDATES_KEY" env -u UPDATES_KEY "$here/tools/update-repo.sh" add "$repo" "$(deb 1.0~rc6)"
check "refusals changed nothing" is "$(tool show "$repo" | tr '\n' ' ')" "pilot: 1.0~rc5 stable: 1.0~rc4 "

echo "== What a PC accepts"
port=$(python3 -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')
python3 -m http.server "$port" --bind 127.0.0.1 --directory "$work" > /dev/null 2>&1 &
server=$!
for _ in $(seq 50); do curl -s -o /dev/null "http://127.0.0.1:$port/" && break; sleep 0.1; done
pc() {   # pc FOLDER CHANNEL COMMAND...: apt on a PC that trusts our key
  local site=$1 channel=$2; shift 2
  rm -rf "$work/pc"
  mkdir -p "$work"/pc/{etc/apt/apt.conf.d,etc/apt/preferences.d,etc/apt/sources.list.d,state/lists/partial,cache/archives/partial}
  touch "$work/pc/status"
  cp "$here/overlays/etc/apt/preferences.d/primers" "$work/pc/etc/apt/preferences.d/"
  echo "deb [signed-by=$UPDATES_PUBLIC_KEY] http://127.0.0.1:$port/$site $channel main" > "$work/pc/etc/apt/sources.list"
  echo "Dir::Etc \"$work/pc/etc/apt\"; Dir::State \"$work/pc/state\"; Dir::State::status \"$work/pc/status\";
        Dir::Cache \"$work/pc/cache\"; APT::Architecture \"amd64\"; APT::Architectures { \"amd64\"; \"i386\"; };
        APT::Sandbox::User \"$(id -un)\"; Acquire::http::Proxy \"DIRECT\"; Acquire::Languages \"none\"; APT::Update::Error-Mode \"any\";" > "$work/pc.conf"
  APT_CONFIG="$work/pc.conf" apt-get update -q 2>&1 && APT_CONFIG="$work/pc.conf" "$@"
}
candidate() { pc "$1" "$2" apt-cache policy primers-os | sed -n 's/^ *Candidate: //p'; }
download() { (cd "$work" && pc "$1" "$2" apt-get download primers-os && cmp "$work"/primers-os_*_all.deb "$3"; rc=$?; rm -f "$work"/primers-os_*_all.deb; exit $rc); }
check "a pilot PC sees the new release" is "$(candidate site pilot)" "1.0~rc5"
check "every other PC the promoted one" is "$(candidate site stable)" "1.0~rc4"
check "it downloads exactly what was built" download site stable "$(deb 1.0~rc4)"

cp -r "$repo" "$work/tampered"
sed -i 's/^Version: .*/Version: 99/' "$work/tampered/dists/stable/main/binary-amd64/Packages"
gzip -9nkf "$work/tampered/dists/stable/main/binary-amd64/Packages"
rm -r "$work"/tampered/dists/stable/main/binary-*/by-hash
refused "a changed list is refused" "Hash Sum mismatch\|unexpected size" pc tampered stable true
cp -r "$repo" "$work/release"
sed -i 's/^Suite: .*/Suite: evil/' "$work/release/dists/stable/InRelease"
refused "a changed Release file is refused" "invalid signature\|BADSIG\|not signed\|couldn't be verified" pc release stable true
cp -r "$repo" "$work/wrongkey"
(UPDATES_KEY=$(secret other) UPDATES_PUBLIC_KEY="$work/other/primers-updates.asc"
 export UPDATES_KEY UPDATES_PUBLIC_KEY
 "$here/tools/build-deb.sh" --version 66 "$work/evil" && tool add "$work/wrongkey" "$work/evil/primers-os_66_all.deb") > /dev/null 2>&1
check "(someone else's release was made for the next test)" is "$(tool show "$work/wrongkey" | head -n1)" "pilot: 66"
refused "someone else's signature is refused" "NO_PUBKEY\|not signed\|couldn't be verified" pc wrongkey pilot true
cp -r "$repo" "$work/unsigned"
rm "$work"/unsigned/dists/stable/{InRelease,Release.gpg}
refused "an unsigned source is refused" "not signed" pc unsigned stable true
cp -r "$repo" "$work/swapped"
cp "$(deb 1.0~rc6)" "$work/swapped/pool/primers-os_1.0-rc4_all.deb"
refused "a swapped package is refused" "Hash Sum mismatch\|unexpected size" download swapped stable "$(deb 1.0~rc6)"

echo "== A PRIMERS source that can't be read doesn't stop the kits (primers-install)"
# As on a PC installed before the first update is published: Ubuntu's source
# works, ours answers 404. apt only simulates, and a stand-in "id" says root.
mkdir -p "$work/kit/DEBIAN" "$work/ubuntu" "$work/bin"
printf 'Package: kit-demo\nVersion: 1\nArchitecture: all\nMaintainer: x <x@example.invalid>\nDescription: x\n' > "$work/kit/DEBIAN/control"
dpkg-deb --root-owner-group -b "$work/kit" "$work/ubuntu/kit-demo.deb" > /dev/null
(cd "$work/ubuntu" && dpkg-deb -f kit-demo.deb && echo "Filename: ./kit-demo.deb" && echo "Size: $(stat -c %s kit-demo.deb)" \
  && echo "SHA256: $(sha256sum kit-demo.deb | cut -d' ' -f1)") > "$work/Packages" && mv "$work/Packages" "$work/ubuntu/"
printf '#!/bin/sh\necho 0\n' > "$work/bin/id"; chmod +x "$work/bin/id"
echo '{"modules": [{"name": "demo", "description": "x", "packages": ["kit-demo"]},
                   {"name": "gone", "description": "x", "packages": ["no-such-package"]}]}' > "$work/kits.json"
kit() {
  pc not-published stable true > /dev/null 2>&1      # a PC whose only source is ours
  echo "deb [trusted=yes] http://127.0.0.1:$port/ubuntu ./" > "$work/pc/etc/apt/sources.list.d/ubuntu.list"
  sed 's/APT::Update::Error-Mode "any";/APT::Get::Simulate "true";/' "$work/pc.conf" > "$work/kit.conf"
  APT_CONFIG="$work/kit.conf" PATH="$work/bin:$PATH" PRIMERS_MODULE_REGISTRY="$work/kits.json" \
    bash "$here/overlays/usr/bin/primers-install" "$1"
}
check "a kit installs from Ubuntu" bash -c 'grep -q "^Inst kit-demo" <<< "$1" && grep -q "installed\.$" <<< "$1" || { echo "$1"; exit 1; }' _ "$(kit demo 2>&1)"
refused "a kit that can't be installed says so" "Unable to locate package" kit gone

echo "== Changing the key (docs/updates.md)"
cat "$work/keys/primers-updates.asc" "$work/other/primers-updates.asc" > "$work/both.asc"
old_key=$UPDATES_PUBLIC_KEY
export UPDATES_PUBLIC_KEY="$work/both.asc"
"$here/tools/build-deb.sh" --version 1.0~rc7 "$work/debs" > /dev/null
cp -r "$repo" "$work/rotate"
check "an update with both keys, signed with the old one" tool add "$work/rotate" "$(deb 1.0~rc7)"
UPDATES_PUBLIC_KEY=$old_key
check "reaches a PC that knows only the old key" is "$(candidate rotate pilot)" "1.0~rc7"
UPDATES_PUBLIC_KEY="$work/both.asc"
"$here/tools/build-deb.sh" --version 1.0~rc8 "$work/debs" > /dev/null
check "the next one, signed with the new key" env UPDATES_KEY="$(secret other)" "$here/tools/update-repo.sh" add "$work/rotate" "$(deb 1.0~rc8)"
check "reaches a PC that has both" is "$(candidate rotate pilot)" "1.0~rc8"
UPDATES_PUBLIC_KEY=$old_key

echo "== The source supplies PRIMERS OS and nothing else"
cp -r "$repo" "$work/greedy"
(printf 'Package: bash\nVersion: 99:1\nArchitecture: amd64\nMaintainer: x\nFilename: x.deb\nSize: 1\nSHA256: %064d\n\n' 0) > "$work/greedy-extra"
(d="$work/greedy/dists/stable"
 rm -r "$d"/main/binary-*/by-hash "$d"/main/binary-*/Packages.gz
 cat "$work/greedy-extra" >> "$d/main/binary-amd64/Packages"
 { sed -n '1,/^SHA256:/p' "$d/Release" | grep -v '^Acquire'; cd "$d" || exit; for f in main/binary-*/Packages; do echo " $(sha256sum "$f" | cut -d' ' -f1) $(stat -c %s "$f") $f"; done; } > "$d/Release.new"
 mv "$d/Release.new" "$d/Release"; rm "$d"/{InRelease,Release.gpg}
 GNUPGHOME=$(mktemp -d); export GNUPGHOME; chmod 700 "$GNUPGHOME"; secret keys | gpg --batch --quiet --import
 gpg --batch --clearsign -o "$d/InRelease" "$d/Release"; gpgconf --kill gpg-agent; rm -rf "$GNUPGHOME")
check "even signed, a 'bash' from it is never installed" bash -c "[ \"\$1\" = '(none)' ]" _ \
  "$(pc greedy stable apt-cache policy bash | sed -n 's/^ *Candidate: //p')"
check "while PRIMERS OS still is" is "$(candidate greedy stable)" "1.0~rc4"

if [ $fails = 0 ]; then echo "All passed"; else echo "$fails failed"; exit 1; fi
