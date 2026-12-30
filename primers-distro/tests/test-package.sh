#!/bin/bash
# The primers-os package on a clean Ubuntu 22.04: installing, updating and
# repairing it (docs/decisions/0009-updates.md). Run as root on a machine or
# container made for it, because it installs the package for real:
#   docker run --rm -v "$PWD:/src:ro" ubuntu:22.04 bash /src/primers-distro/tests/test-package.sh
# The big desktop packages it depends on are stand-ins here; the ISO build
# installs it with the real ones.
set -uo pipefail
src="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
[ "$(id -u)" = 0 ] || { echo "run as root" >&2; exit 2; }
. /etc/os-release
[ "$VERSION_CODENAME" = jammy ] || { echo "needs Ubuntu 22.04" >&2; exit 2; }
[ ! -e /usr/share/primers ] || { echo "PRIMERS OS is already installed here" >&2; exit 2; }

export DEBIAN_FRONTEND=noninteractive
export PRIMERS_DATA_DIR=/tmp/primers-data
work=$(mktemp -d)
fails=0
check() {   # check NAME COMMAND...
  local name=$1; shift
  if "$@" > "$work/out" 2>&1; then echo "PASS  $name"; else
    echo "FAIL  $name"; sed 's/^/      /' "$work/out" | tail -15; fails=$((fails + 1)); fi
}
not() { ! "$@"; }
is() { [ "$1" = "$2" ] || { echo "got '$1', want '$2'"; return 1; }; }
status() { dpkg-query -W -f='${Status} ${Version}' primers-os; }

{ apt-get update -q && apt-get install -y -q --no-install-recommends python3 python3-pil python3-psutil \
    python3-cryptography unattended-upgrades systemd plymouth plymouth-theme-spinner grub-common \
    fonts-noto-core desktop-file-utils initramfs-tools lsb-release; } > "$work/apt.log" 2>&1 \
  || { tail -5 "$work/apt.log"; exit 1; }
# Ubuntu's containers leave documentation out; PCs don't
rm -f /etc/dpkg/dpkg.cfg.d/excludes
mkdir -p "$work/stub/DEBIAN" /etc/lightdm
printf 'Package: desktop-stand-ins\nVersion: 1\nArchitecture: all\nMaintainer: test <test@example.invalid>\nDescription: test\nProvides: %s\n' \
  "python3-gi, gir1.2-gtk-3.0, gir1.2-webkit2-4.0, gir1.2-nm-1.0, lightdm, lightdm-gtk-greeter, openbox, tint2, network-manager, nftables, policykit-1, zenity, xsel, x11-xkb-utils, xterm, grub2-common" \
  > "$work/stub/DEBIAN/control"
dpkg-deb --root-owner-group --build "$work/stub" "$work/stub.deb" > /dev/null && dpkg -i "$work/stub.deb" > /dev/null || exit 1

# Releases to install, from a copy of the checkout that the tests can change
tree="$work/tree"
mkdir "$tree"
(cd "$src" && cp -r branding docs primers-distro primers-lite-bee primers-os "$tree/")
printf -- '-----BEGIN PGP PUBLIC KEY BLOCK-----\ntest\n-----END PGP PUBLIC KEY BLOCK-----\n' > "$work/key.asc"
export UPDATES_PUBLIC_KEY="$work/key.asc" SOURCE_DATE_EPOCH=1700000000
build() { "$tree/primers-distro/tools/build-deb.sh" --version "$1" "$work/debs" > "$work/build.log" 2>&1 || cat "$work/build.log"; }
deb() { echo "$work/debs/primers-os_$1_all.deb"; }
install_deb() { apt-get install -y -q "$(deb "$1")" < /dev/null; }     # apt, with the package's own settings
everything() { find /etc /usr/share /usr/bin /usr/lib/primers /usr/lib/os-release /var/lib/primers -type f -print0 \
  | grep -zv '__pycache__\|icon-theme.cache\|mimeinfo.cache' | LC_ALL=C sort -z | xargs -0 sha256sum
  find /etc/systemd /etc/alternatives -type l -printf '%p %l\n' | sort; }

echo "== First install"
build 1.0
check "it installs" dpkg --force-confnew -i "$(deb 1.0)"
check "it is set up" is "$(status)" "install ok installed 1.0"
check "nothing is left unfinished" not test -e /var/lib/primers/updating
check "the system is named PRIMERS OS" grep -q '^ID=primers$' /etc/os-release
check "the login banner says so" grep -q 'PRIMERS OS' /etc/issue
for unit in primers-exam-log.service primers-exam-firewall.service primers-exam-refresh.timer \
            primers-fleet-agent.service primers-privacy-retention.timer primers-updates-recover.service; do
  check "$unit is on" is "$(systemctl is-enabled $unit)" enabled
done
check "Lab Mode is off" is "$(systemctl is-enabled primers-lab-reset.service)" disabled
check "the exam log's folder" is "$(stat -c '%a %U %G' /var/log/primers)" "2750 root adm"
check "the lab account's exam shell is registered" grep -qx /usr/lib/primers/exam-shell /etc/shells
check "the artwork is drawn" test -s /usr/share/primers/wallpaper.png -a -s /usr/share/plymouth/themes/primers/throbber-0032.png
check "the moving boot splash" is "$(readlink /etc/alternatives/default.plymouth)" /usr/share/plymouth/themes/primers/primers.plymouth
check "the update source, stable" grep -qx 'deb \[signed-by=/usr/share/keyrings/primers-updates.asc\] https://jothankato05.github.io/primers-os stable main' /etc/apt/sources.list.d/primers.list
check "every file is as packaged" is "$(dpkg --verify primers-os)" ""
check "the Brain answers" bash -c 'python3 /usr/share/primers/brain/main.py -c "math 2^10" | grep -q 1,024'
check "primers-updates status" bash -c 'primers-updates status | tee /dev/stderr | grep -q "PRIMERS OS 1.0$"'
check "it can't be removed by accident" not apt-get remove -y primers-os

echo "== Running the setup again changes nothing"
everything > "$work/before"
check "it runs" /usr/lib/primers/setup
everything > "$work/after"
check "nothing changed" diff "$work/before" "$work/after"

echo "== An update keeps what staff changed"
sed -i 's/^name =.*/name = Veritas University/' /etc/primers/privacy.conf
systemctl disable --quiet primers-perf.service
echo "Veritas computer lab" > /etc/issue
update-alternatives --quiet --set default.plymouth /usr/share/plymouth/themes/primers-still/primers-still.plymouth
echo "LAB_USER=lab" > /etc/primers/lab.conf
mkdir -p /etc/primers/fleet/controllers && echo paired > /etc/primers/fleet/controllers/inv.pem
systemctl enable --quiet primers-lab-reset.service
primers-updates channel pilot > /dev/null
primers-updates pause 5 > /dev/null
cp /var/lib/primers/updates-paused "$work/paused"
# The new release: a new default in a file staff changed, a fix with the same
# size and time as the code it replaces, a file gone, a new one
sed -i 's/^exam_log_days = .*/exam_log_days = 60/' "$tree/primers-distro/overlays/etc/primers/privacy.conf"
echo 'print("old")' > "$tree/primers-os/probe.py"
build 1.1
check "an update installs" install_deb 1.1
python3 -c 'import sys; sys.path.insert(0, "/usr/share/primers/brain"); import probe' > /dev/null
echo 'print("new")' > "$tree/primers-os/probe.py"
rm "$tree/primers-distro/overlays/usr/bin/primers-terminal"
build 1.2
check "the next one installs" install_deb 1.2
check "its version" is "$(status)" "install ok installed 1.2"
check "Python runs the new code (same size and time as the old)" \
  is "$(python3 -c 'import sys; sys.path.insert(0, "/usr/share/primers/brain"); import probe')" new
check "a file it dropped is gone" not test -e /usr/bin/primers-terminal
check "the school's name is kept" grep -qx 'name = Veritas University' /etc/primers/privacy.conf
check "a service switched off stays off" is "$(systemctl is-enabled primers-perf.service)" disabled
check "the school's login banner is kept" grep -qx "Veritas computer lab" /etc/issue
check "reduced motion is kept" is "$(readlink /etc/alternatives/default.plymouth)" /usr/share/plymouth/themes/primers-still/primers-still.plymouth
check "Lab Mode stays on" is "$(systemctl is-enabled primers-lab-reset.service) $(cat /etc/primers/lab.conf)" "enabled LAB_USER=lab"
check "Fleet pairing is kept" grep -q paired /etc/primers/fleet/controllers/inv.pem
check "the pilot channel is kept" grep -q ' pilot main$' /etc/apt/sources.list.d/primers.list
check "the pause is kept" cmp /var/lib/primers/updates-paused "$work/paused"

echo "== During an exam nothing is installed"
build 1.3
touch /etc/primers/exam.conf
check "apt refuses" not install_deb 1.3
check "dpkg refuses" not dpkg -i "$(deb 1.3)"
check "the old version still works" is "$(status)" "install ok installed 1.2"
check "nothing is left unfinished" not test -e /var/lib/primers/updating
rm /etc/primers/exam.conf
check "after the exam it installs" install_deb 1.3

echo "== A broken release, then its fix"
cp "$tree/primers-distro/overlays/usr/lib/primers/setup" "$work/setup"
sed -i '2i exit 1' "$tree/primers-distro/overlays/usr/lib/primers/setup"
build 1.4
check "the broken one reports it" not install_deb 1.4
check "it is remembered as unfinished" test -e /var/lib/primers/updating
cp "$work/setup" "$tree/primers-distro/overlays/usr/lib/primers/setup"
build 1.5
check "its fix installs over it" install_deb 1.5
check "all is well again" is "$(status)" "install ok installed 1.5"
check "nothing is left unfinished" not test -e /var/lib/primers/updating

echo "== A power cut"
build 1.6
dpkg --unpack "$(deb 1.6)" > /dev/null
check "cut before the setup: it is unfinished" test -e /var/lib/primers/updating
check "the next start finishes it" /usr/lib/primers/updates-recover
check "finished" is "$(status)$(ls /var/lib/primers/updating 2>/dev/null)" "install ok installed 1.6"
build 1.7
# Cut while files were being replaced: some new, some old, dpkg's record half done
dpkg --unpack "$(deb 1.7)" > /dev/null
cp "$(deb 1.6)" "$(deb 1.7)" /var/cache/apt/archives/
rm /usr/share/primers/brain/core/exam_mode.py
sed -i '/^Package: primers-os$/,/^$/s/^Status: .*/Status: install reinstreq half-installed/' /var/lib/dpkg/status
check "the next start puts the downloaded package in again" /usr/lib/primers/updates-recover
check "finished" is "$(status)$(ls /var/lib/primers/updating 2>/dev/null)" "install ok installed 1.7"
check "every program file is whole" is "$(dpkg --verify primers-os | grep -v ' c ')" ""

echo "== A build without the key"
UPDATES_PUBLIC_KEY=/nonexistent build 1.8
check "it installs" install_deb 1.8
check "and trusts no update source" not test -e /etc/apt/sources.list.d/primers.list

if [ $fails = 0 ]; then echo "All passed"; else echo "$fails failed"; exit 1; fi
