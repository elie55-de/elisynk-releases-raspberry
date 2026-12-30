#!/bin/bash
# Construit l'image « Terminal ELISYNK » pour Raspberry Pi 4 et 5, à partir de
# Raspberry Pi OS Lite 64 bits officiel + le paquet ELISYNK + le mode terminal.
#
#   sudo raspberry/image/build-image.sh <paquet .deb> [dossier de sortie]
#
# Nécessite : émulation arm64 (binfmt qemu), parted, e2fsprogs, xz-utils, curl.
set -euo pipefail

DEB="$(readlink -f "$1")"
OUT="$(readlink -f "${2:-dist}")"
VERSION="$(dpkg-deb -f "$DEB" Version)"
BASE_URL="${RPI_IMAGE_URL:-https://downloads.raspberrypi.com/raspios_lite_arm64_latest}"
WORK="$(mktemp -d)"
MNT="$WORK/root"
LOOP=""

cleanup() {
  set +e
  for m in dev/pts dev proc sys boot/firmware ""; do
    mountpoint -q "$MNT/$m" && umount -l "$MNT/$m"
  done
  [ -n "$LOOP" ] && losetup -d "$LOOP"
}
trap cleanup EXIT

mkdir -p "$OUT" "$MNT"
echo "== Téléchargement de Raspberry Pi OS Lite (64 bits)"
curl -fsSL -o "$WORK/base.img.xz" "$BASE_URL"
xz -d -T0 "$WORK/base.img.xz"
IMG="$WORK/base.img"

echo "== Agrandissement de l'image (+2 Go pour l'interface et FreeRDP)"
truncate -s +2G "$IMG"
parted -s "$IMG" resizepart 2 100%
LOOP="$(losetup -fP --show "$IMG")"
e2fsck -fy "${LOOP}p2" || true
resize2fs "${LOOP}p2"

mount "${LOOP}p2" "$MNT"
mkdir -p "$MNT/boot/firmware"
mount "${LOOP}p1" "$MNT/boot/firmware"
mount --bind /dev "$MNT/dev"
mount --bind /dev/pts "$MNT/dev/pts"
mount -t proc proc "$MNT/proc"
mount -t sysfs sys "$MNT/sys"
mv "$MNT/etc/resolv.conf" "$MNT/etc/resolv.conf.orig" 2>/dev/null || true
cp /etc/resolv.conf "$MNT/etc/resolv.conf"
cp "$DEB" "$MNT/tmp/elisynk.deb"

# Pas de démarrage de services pendant la construction
printf '#!/bin/sh\nexit 101\n' > "$MNT/usr/sbin/policy-rc.d"
chmod +x "$MNT/usr/sbin/policy-rc.d"

echo "== Installation d'ELISYNK et du mode terminal"
chroot "$MNT" /bin/bash -euxc '
export DEBIAN_FRONTEND=noninteractive LC_ALL=C
apt-get update
apt-get install -y --no-install-recommends /tmp/elisynk.deb fonts-dejavu-core
apt-get upgrade -y
elisynk-kiosk enable --no-update

# Pas d’assistant de premier démarrage : l’utilisateur « elisynk » est déjà prêt.
if command -v cancel-rename >/dev/null; then cancel-rename elisynk || true; fi
systemctl disable userconfig.service 2>/dev/null || true
systemctl enable getty@tty1.service 2>/dev/null || true
rm -f /etc/ssh/sshd_config.d/rename_user.conf
# L’utilisateur par défaut éventuel « pi » est verrouillé ; SSH reste désactivé.
id pi >/dev/null 2>&1 && passwd -l pi || true
systemctl disable ssh.service 2>/dev/null || true

# Réglages par défaut : clavier français, nom de l’appareil, langue de l’application
sed -i "s/^XKBLAYOUT=.*/XKBLAYOUT=\"fr\"/" /etc/default/keyboard
ln -sf /usr/share/zoneinfo/Europe/Paris /etc/localtime && echo Europe/Paris > /etc/timezone
echo elisynk-terminal > /etc/hostname
sed -i "s/127.0.1.1.*/127.0.1.1\telisynk-terminal/" /etc/hosts
install -d -o elisynk -g elisynk /home/elisynk/.config /home/elisynk/.config/elisynk
echo "{\"language\": \"fr\"}" > /home/elisynk/.config/elisynk/settings.json
chown elisynk:elisynk /home/elisynk/.config/elisynk/settings.json

# Vérifications
for k in /lib/modules/*; do find "$k" -name "snd-dummy.ko*" | grep -q . || { echo "snd-dummy absent de $k"; exit 1; }; done
command -v aplay
systemctl is-enabled elisynk-kiosk.service
cat /etc/systemd/system/elisynk-kiosk.service
ls /etc/cloud/cloud.cfg.d/ 2>/dev/null || true
command -v xfreerdp3 || command -v xfreerdp
python3 -c "import gi; gi.require_version(\"Gtk\", \"3.0\"); gi.require_version(\"WebKit2\", \"4.1\"); from gi.repository import Gtk, WebKit2"
PYTHONPATH=/usr/lib/elisynk python3 -c "import elisynk_pi.api, elisynk_pi.rdp, elisynk_pi.i18n"

apt-get clean
rm -f /tmp/elisynk.deb
'

# Wi-Fi : pays par défaut France (modifiable ensuite)
CMDLINE="$MNT/boot/firmware/cmdline.txt"
grep -q "cfg80211.ieee80211_regdom" "$CMDLINE" || sed -i '1 s/$/ cfg80211.ieee80211_regdom=FR/' "$CMDLINE"
# Écran toujours considéré comme branché sur les deux prises HDMI (certains écrans ne
# signalent pas leur présence et restent noirs sinon)
grep -q "vc4.force_hotplug" "$CMDLINE" || sed -i '1 s/$/ vc4.force_hotplug=3/' "$CMDLINE"
# Démarrage discret
grep -q " quiet" "$CMDLINE" || sed -i '1 s/$/ quiet loglevel=3/' "$CMDLINE"

rm -f "$MNT/usr/sbin/policy-rc.d"
mv -f "$MNT/etc/resolv.conf.orig" "$MNT/etc/resolv.conf" 2>/dev/null || rm -f "$MNT/etc/resolv.conf"
sync
cleanup
LOOP=""
trap - EXIT

NAME="ELISYNK-Terminal-Raspberry-${VERSION}.img"
mv "$IMG" "$OUT/$NAME"
echo "== Compression"
xz -T0 -6 -f "$OUT/$NAME"
sha256sum "$OUT/$NAME.xz" > "$OUT/$NAME.xz.sha256"
ls -lh "$OUT"
