#!/bin/bash
# Install the exported root filesystem onto a whole disk. DESTROYS THE DISK.
#
#   sudo ./install.sh /dev/nvme0n1
#
# Test mode (used by 'make test', loop devices only, no YubiKey):
#   install.sh --test --recovery-out FILE --rootfs FILE /dev/loopN
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOTFS="$HERE/rootfs.tar.zst"
TEST=0
RECOVERY_OUT=""
DISK=""
MAPPER=cryptroot
TARGET=""
WORK=""
OPENED=0

die() { echo "ERROR: $*" >&2; exit 1; }

cleanup() {
  local rc=$?
  set +e
  if [ -n "$TARGET" ] && mountpoint -q "$TARGET"; then umount -R "$TARGET" || umount -R -l "$TARGET"; fi
  [ "$OPENED" -eq 1 ] && cryptsetup close "$MAPPER"
  [ -n "$WORK" ] && rm -rf "$WORK"
  [ -n "$TARGET" ] && rmdir "$TARGET" 2>/dev/null
  [ "$rc" -ne 0 ] && echo "Installation FAILED (exit $rc). Mounts and mappings were cleaned up." >&2
  exit "$rc"
}
trap cleanup EXIT
trap 'exit 130' INT TERM

while [ $# -gt 0 ]; do
  case "$1" in
    --rootfs) ROOTFS="$2"; shift 2 ;;
    --test) TEST=1; shift ;;
    --recovery-out) RECOVERY_OUT="$2"; shift 2 ;;
    -h|--help) sed -n '2,8p' "$0"; exit 0 ;;
    -*) die "unknown option $1" ;;
    *) [ -z "$DISK" ] || die "only one disk"; DISK="$1"; shift ;;
  esac
done

# ---------------------------------------------------------------- checks
[ "$(id -u)" -eq 0 ] || die "run as root"
[ -n "$DISK" ] && [ -b "$DISK" ] || die "give a whole disk, e.g. /dev/nvme0n1"
[ -f "$ROOTFS" ] || die "rootfs not found: $ROOTFS"
for t in sfdisk wipefs blkdiscard cryptsetup mkfs.vfat mkfs.ext4 mkfs.btrfs btrfs tar zstd blkid lsblk findmnt; do
  command -v "$t" >/dev/null || die "missing tool: $t"
done
type="$(lsblk -dno TYPE "$DISK")"
if [ "$TEST" -eq 1 ]; then
  [ "$type" = loop ] || die "--test only works on loop devices"
  [ -n "$RECOVERY_OUT" ] || die "--test needs --recovery-out"
else
  [ "$type" = disk ] || die "$DISK is not a whole disk"
  [ -d /sys/firmware/efi ] || die "boot the Live USB in UEFI mode"
fi
mounts="$(lsblk -nro MOUNTPOINTS "$DISK")"
[ -z "${mounts//[[:space:]]/}" ] || die "$DISK or one of its partitions is in use"
[ ! -e "/dev/mapper/$MAPPER" ] || die "/dev/mapper/$MAPPER already exists"
[ "$(blockdev --getsize64 "$DISK")" -ge $((20 * 1024 * 1024 * 1024)) ] || die "disk smaller than 20 GiB"
if [ "$ROOTFS" = "$HERE/rootfs.tar.zst" ]; then
  [ -f "$HERE/SHA256SUMS" ] || [ "$TEST" -eq 1 ] || die "SHA256SUMS is missing next to install.sh; refusing to install an unverified rootfs"
  if [ -f "$HERE/SHA256SUMS" ]; then
    echo "Verifying checksum..."
    (cd "$HERE" && grep ' rootfs.tar.zst$' SHA256SUMS | sha256sum -c -) || die "checksum mismatch"
  fi
fi

# ---------------------------------------------------------------- questions
if [ "$TEST" -eq 1 ]; then
  HOSTNAME_NEW=wstest; USERNAME=tester
else
  echo; lsblk -o NAME,SIZE,MODEL,SERIAL,FSTYPE,LABEL "$DISK"; echo
  serial="$(lsblk -dno SERIAL "$DISK" | tr -d ' ')"
  confirm="${serial:-$DISK}"
  echo "EVERYTHING ON $DISK WILL BE ERASED."
  read -rp "Type '$confirm' to continue: " answer
  [ "$answer" = "$confirm" ] || die "not confirmed"
  read -rp "Hostname: " HOSTNAME_NEW
  read -rp "Username: " USERNAME
fi
[[ "$HOSTNAME_NEW" =~ ^[a-z0-9][a-z0-9-]{0,62}$ ]] || die "invalid hostname"
[[ "$USERNAME" =~ ^[a-z_][a-z0-9_-]{0,30}$ ]] && [ "$USERNAME" != root ] || die "invalid username"

# ---------------------------------------------------------------- partitions
part() { if [[ "$DISK" =~ [0-9]$ ]]; then echo "${DISK}p$1"; else echo "${DISK}$1"; fi; }

echo "== partitioning"
wipefs -a "$DISK" >/dev/null
[ "$TEST" -eq 1 ] || blkdiscard -f "$DISK" 2>/dev/null || true
sfdisk --wipe always --wipe-partitions always "$DISK" <<'EOF'
label: gpt
size=1GiB, type=C12A7328-F81F-11D2-BA4B-00A0C93EC93B, name=ESP
size=2GiB, type=0FC63DAF-8483-4772-8E79-3D69D8477DE4, name=boot
type=CA7D7CCB-63ED-4C53-861C-1742536059CC, name=cryptroot
EOF
partprobe "$DISK" 2>/dev/null || true
command -v udevadm >/dev/null && udevadm settle || true
for i in 1 2 3; do
  for _ in $(seq 20); do [ -b "$(part $i)" ] && break; sleep 0.5; done
  [ -b "$(part $i)" ] || die "partition node $(part $i) did not appear"
done
ESP="$(part 1)"; BOOT="$(part 2)"; LUKS="$(part 3)"

# ---------------------------------------------------------------- encryption
echo "== encryption"
mkdir -p /run/workstation-install
WORK="$(mktemp -d /run/workstation-install/XXXXXX)"
chmod 700 "$WORK"
KEY="$WORK/temp.key"
(umask 077; head -c 64 /dev/urandom > "$KEY")
cryptsetup luksFormat --batch-mode --type luks2 --key-file "$KEY" "$LUKS"
cryptsetup open --allow-discards --key-file "$KEY" "$LUKS" "$MAPPER"
OPENED=1

# ---------------------------------------------------------------- filesystems
echo "== filesystems"
mkfs.vfat -F 32 -n ESP "$ESP" >/dev/null
mkfs.ext4 -q -F -L boot "$BOOT"
mkfs.btrfs -q -f -L workstation "/dev/mapper/$MAPPER"

TARGET="$(mktemp -d /tmp/ws-target.XXXXXX)"
mount "/dev/mapper/$MAPPER" "$TARGET"
for sv in @ @home @log @flatpak @snapshots; do btrfs subvolume create "$TARGET/$sv" >/dev/null; done
umount "$TARGET"

OPTS=noatime,compress=zstd:1
mount -o "$OPTS,subvol=@" "/dev/mapper/$MAPPER" "$TARGET"
mkdir -p "$TARGET"/{home,var/log,var/lib/flatpak,.snapshots,boot}
mount -o "$OPTS,subvol=@home"      "/dev/mapper/$MAPPER" "$TARGET/home"
mount -o "$OPTS,subvol=@log"       "/dev/mapper/$MAPPER" "$TARGET/var/log"
mount -o "$OPTS,subvol=@flatpak"   "/dev/mapper/$MAPPER" "$TARGET/var/lib/flatpak"
mount -o "$OPTS,subvol=@snapshots" "/dev/mapper/$MAPPER" "$TARGET/.snapshots"
mount "$BOOT" "$TARGET/boot"
mkdir -p "$TARGET/boot/efi"
mount -o umask=0077 "$ESP" "$TARGET/boot/efi"

echo "== extracting root filesystem"
# the ESP is vfat: nothing from the image belongs there
tar --zstd -xpf "$ROOTFS" -C "$TARGET" --numeric-owner --xattrs --xattrs-include='*' \
  --exclude='boot/efi/*'

# ---------------------------------------------------------------- system config
echo "== configuring"
rm -f "$TARGET/.dockerenv" "$TARGET/usr/sbin/policy-rc.d"
ROOT_UUID="$(blkid -s UUID -o value "/dev/mapper/$MAPPER")"
BOOT_UUID="$(blkid -s UUID -o value "$BOOT")"
ESP_UUID="$(blkid -s UUID -o value "$ESP")"
LUKS_UUID="$(cryptsetup luksUUID "$LUKS")"

cat > "$TARGET/etc/fstab" <<EOF
UUID=$ROOT_UUID /                 btrfs $OPTS,subvol=@          0 0
UUID=$ROOT_UUID /home             btrfs $OPTS,subvol=@home      0 0
UUID=$ROOT_UUID /var/log          btrfs $OPTS,subvol=@log       0 0
UUID=$ROOT_UUID /var/lib/flatpak  btrfs $OPTS,subvol=@flatpak   0 0
UUID=$ROOT_UUID /.snapshots       btrfs $OPTS,subvol=@snapshots 0 0
UUID=$BOOT_UUID /boot             ext4  noatime                 0 2
UUID=$ESP_UUID  /boot/efi         vfat  umask=0077              0 1
EOF
echo "$MAPPER UUID=$LUKS_UUID none luks,discard,x-initrd.attach,fido2-device=auto" > "$TARGET/etc/crypttab"

LUKS_ARGS="rd.luks.name=$LUKS_UUID=$MAPPER rd.luks.options=$LUKS_UUID=fido2-device=auto,discard,token-timeout=10s"
echo "GRUB_CMDLINE_LINUX=\"$LUKS_ARGS\"" > "$TARGET/etc/default/grub.d/95-luks.cfg"

echo "$HOSTNAME_NEW" > "$TARGET/etc/hostname"
cat > "$TARGET/etc/hosts" <<EOF
127.0.0.1 localhost
127.0.1.1 $HOSTNAME_NEW
::1       localhost ip6-localhost ip6-loopback
EOF
ln -sfn ../run/systemd/resolve/stub-resolv.conf "$TARGET/etc/resolv.conf"
: > "$TARGET/etc/machine-id"

if [ "$TEST" -eq 1 ]; then
  cat > "$TARGET/etc/default/grub.d/99-test.cfg" <<'EOF'
GRUB_CMDLINE_LINUX_DEFAULT="console=tty0 console=ttyS0,115200 plymouth.enable=0"
EOF
  install -m 0755 "$HERE/selftest.sh" "$TARGET/usr/local/sbin/workstation-selftest"
  cat > "$TARGET/etc/systemd/system/workstation-selftest.service" <<'EOF'
[Unit]
Description=Image self test
After=multi-user.target gdm.service

[Service]
Type=idle
ExecStart=/usr/local/sbin/workstation-selftest

[Install]
WantedBy=graphical.target
EOF
fi

mount --rbind /dev "$TARGET/dev";  mount --make-rslave "$TARGET/dev"
mount -t proc proc "$TARGET/proc"
mount --rbind /sys "$TARGET/sys";  mount --make-rslave "$TARGET/sys"
mount --rbind /run "$TARGET/run";  mount --make-rslave "$TARGET/run"
in_target() { chroot "$TARGET" /usr/bin/env LANG=C.UTF-8 PATH=/usr/sbin:/usr/bin:/sbin:/bin "$@"; }

if [ "$TEST" -eq 1 ]; then
  in_target systemctl enable workstation-selftest.service
  # agetty vhangup()s ttyS0 and would cut off the self test's output
  in_target systemctl mask serial-getty@ttyS0.service
fi

in_target useradd -m -s /usr/bin/zsh -G sudo "$USERNAME"
if [ "$TEST" -eq 1 ]; then
  echo "$USERNAME:test-only-password" | in_target chpasswd
else
  echo "Set the login password for $USERNAME (long; it is also the fallback without a YubiKey):"
  until in_target passwd "$USERNAME"; do echo "try again"; done
fi

# ---------------------------------------------------------------- LUKS tokens
echo "== LUKS key slots"
enroll() { in_target systemd-cryptenroll --unlock-key-file="$KEY" "$@" "$LUKS"; }

if [ "$TEST" -eq 1 ]; then
  enroll --recovery-key > "$RECOVERY_OUT"
else
  for n in 1 2; do
    read -rp "Plug in ONLY YubiKey #$n and press Enter. "
    until enroll --fido2-device=auto --fido2-with-client-pin=yes --fido2-with-user-presence=yes; do
      read -rp "Enrollment failed. Check the key and its FIDO2 PIN, then press Enter to retry. "
    done
  done
  echo "RECOVERY KEY: write it down and keep it away from the laptop."
  enroll --recovery-key
  # Keys must be unplugged, otherwise a FIDO2 token could unlock the disk and hide a wrong typed key.
  # --disable-external-tokens restricts the check to the typed passphrase.
  echo "Now type the recovery key back to prove your copy is correct."
  read -rp "UNPLUG EVERY YUBIKEY, then press Enter. "
  until cryptsetup open --test-passphrase --disable-external-tokens "$LUKS"; do
    echo "that did not unlock the disk (check that every YubiKey is still unplugged)"
  done
fi
enroll --wipe-slot=password
# exit codes: 0 = key still works, 2 = wrong passphrase (wanted), anything else = unknown
rc=0
cryptsetup open --test-passphrase --key-file "$KEY" "$LUKS" >/dev/null 2>&1 || rc=$?
case "$rc" in
  0) die "temporary key is still active" ;;
  2) ;;
  *) die "could not verify that the temporary key was removed (cryptsetup exit $rc)" ;;
esac
rm -f "$KEY"

# ---------------------------------------------------------------- initrd + bootloader
echo "== initrd and bootloader"
for dir in "$TARGET"/usr/lib/modules/*/; do
  kver="$(basename "$dir")"
  in_target dracut --force --no-hostonly --kver "$kver" "/boot/initrd.img-$kver"
done

# GRUB 2.14 installs the removable path (EFI/BOOT) by default; checked below.
grub_args=(--target=x86_64-efi --efi-directory=/boot/efi --bootloader-id=ubuntu --uefi-secure-boot)
if [ "$TEST" -eq 1 ]; then
  in_target grub-install "${grub_args[@]}" --no-nvram
else
  in_target grub-install "${grub_args[@]}" \
    || { echo "NVRAM entry failed, relying on the removable path"; in_target grub-install "${grub_args[@]}" --no-nvram; }
fi
in_target update-grub

grep -q "rd.luks.name=$LUKS_UUID" "$TARGET/boot/grub/grub.cfg" || die "grub.cfg lacks the LUKS parameters"
if grep -qE 'root=/dev/loop' "$TARGET/boot/grub/grub.cfg"; then die "grub.cfg points at a loop device"; fi
[ -f "$TARGET/boot/efi/EFI/BOOT/BOOTX64.EFI" ] || die "removable boot path missing"
[ -f "$TARGET/boot/efi/EFI/ubuntu/grub.cfg" ] || die "EFI/ubuntu/grub.cfg missing"

if [ "$TEST" -ne 1 ]; then
  hdr="$HERE/luks-header-$HOSTNAME_NEW.img"
  if cryptsetup luksHeaderBackup "$LUKS" --header-backup-file "$hdr"; then
    echo "LUKS header backup: $hdr  (move it to offline storage)"
  else
    echo "WARNING: could not write the LUKS header backup to $hdr" >&2
  fi
fi

sync
echo "Installation finished."
