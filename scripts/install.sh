#!/bin/bash
# Install the exported root filesystem onto a whole disk. DESTROYS THE DISK.
#
#   sudo ./install.sh /dev/nvme0n1
#
# Reinstall: replace only the root subvolume (@) of an installed system, keep the LUKS container,
# the key enrollment and @home @log @flatpak @snapshots. Run --dry-run first (read-only).
#
#   sudo ./install.sh --reinstall --dry-run /dev/nvme0n1
#   sudo ./install.sh --reinstall           /dev/nvme0n1
#   sudo ./install.sh --reinstall --recover /dev/nvme0n1   # revert an interrupted run
#   sudo ./install.sh --reinstall --undo    /dev/nvme0n1   # go back to the pre-reinstall root
#
# Test mode (used by 'make test', loop devices only, no YubiKey):
#   install.sh --test --recovery-out FILE --rootfs FILE /dev/loopN
#   install.sh --test --reinstall --recovery-in FILE [--test-overlay FILE] --rootfs FILE /dev/loopN
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOTFS="$HERE/rootfs.tar.zst"
MODE=install            # install | reinstall | recover | undo
TEST=0
DRY=0
RECOVERY_OUT=""
RECOVERY_IN=""
TEST_OVERLAY=""
DISK=""
MAPPER=cryptroot
OPTS=noatime,compress=zstd:1
TARGET=""
WORK=""
TOP=""
OPENED=0
MOUNTS=()               # mount points to release, newest last (the top level is handled separately)
RO_RESTORE=()           # block devices whose read-only flag was set by --dry-run
PHASE_NOW=none          # none | A | B | done (reinstall)
STATE_FILE=""
SNAP=""
LUKS_FP_BEFORE=""

die() { echo "ERROR: $*" >&2; exit 1; }
say() { echo "$*"; }

# ---------------------------------------------------------------- mounts and cleanup
mnt() { mount "$@"; MOUNTS+=("${*: -1}"); }

release_mounts() {
  local i m
  for (( i=${#MOUNTS[@]}-1; i>=0; i-- )); do
    m="${MOUNTS[$i]}"
    mountpoint -q "$m" 2>/dev/null || continue
    umount -R "$m" 2>/dev/null || { sleep 1; umount -R "$m" 2>/dev/null; } || umount -R -l "$m" 2>/dev/null
  done
  MOUNTS=()
}

close_mapping() {
  local i
  command -v udevadm >/dev/null && udevadm settle 2>/dev/null
  for i in 1 2 3 4 5; do
    cryptsetup close "$MAPPER" 2>/dev/null && return 0
    sleep 1
  done
  echo "WARNING: could not close /dev/mapper/$MAPPER; run: sudo cryptsetup close $MAPPER" >&2
  return 1
}

cleanup() {
  local rc=$?
  set +e
  trap - EXIT
  release_mounts
  if [ "$rc" -ne 0 ] && [ "$MODE" = reinstall ] && [ "$DRY" -eq 0 ]; then reinstall_failure; fi
  if [ -n "$TOP" ] && mountpoint -q "$TOP"; then umount "$TOP" 2>/dev/null || umount -l "$TOP" 2>/dev/null; fi
  [ -n "$TOP" ] && rmdir "$TOP" 2>/dev/null
  local dev
  for dev in "${RO_RESTORE[@]}"; do blockdev --setrw "$dev" 2>/dev/null; done
  [ "$OPENED" -eq 1 ] && close_mapping
  [ -n "$WORK" ] && rm -rf "$WORK"
  [ -n "$TARGET" ] && rmdir "$TARGET" 2>/dev/null
  [ "$rc" -ne 0 ] && echo "Installation FAILED (exit $rc). Mounts and mappings were cleaned up." >&2
  exit "$rc"
}
trap cleanup EXIT
trap 'exit 130' INT TERM

usage() { sed -n '2,16p' "$0"; }

parse_args() {
  while [ $# -gt 0 ]; do
    case "$1" in
      --rootfs) ROOTFS="$2"; shift 2 ;;
      --test) TEST=1; shift ;;
      --recovery-out) RECOVERY_OUT="$2"; shift 2 ;;
      --recovery-in) RECOVERY_IN="$2"; shift 2 ;;
      --test-overlay) TEST_OVERLAY="$2"; shift 2 ;;
      --reinstall) MODE=reinstall; shift ;;
      --recover) RECOVER_FLAG=1; shift ;;
      --undo) UNDO_FLAG=1; shift ;;
      --dry-run) DRY=1; shift ;;
      -h|--help) usage; exit 0 ;;
      -*) die "unknown option $1" ;;
      *) [ -z "$DISK" ] || die "only one disk"; DISK="$1"; shift ;;
    esac
  done
  RECOVER_FLAG="${RECOVER_FLAG:-0}"; UNDO_FLAG="${UNDO_FLAG:-0}"
  if [ "$RECOVER_FLAG" -eq 1 ] || [ "$UNDO_FLAG" -eq 1 ]; then
    [ "$MODE" = reinstall ] || die "--recover and --undo need --reinstall"
    [ "$RECOVER_FLAG$UNDO_FLAG" != 11 ] || die "--recover and --undo exclude each other"
    [ "$DRY" -eq 0 ] || die "--dry-run does not combine with --recover or --undo"
    if [ "$RECOVER_FLAG" -eq 1 ]; then MODE=recover; else MODE=undo; fi
  fi
  if [ "$MODE" = install ]; then
    [ "$DRY" -eq 0 ] || die "--dry-run only exists for --reinstall"
    [ -z "$RECOVERY_IN" ] && [ -z "$TEST_OVERLAY" ] || die "--recovery-in/--test-overlay belong to --reinstall --test"
  fi
  [ -z "$TEST_OVERLAY" ] || [ "$TEST" -eq 1 ] || die "--test-overlay is only honored with --test"
}

# ---------------------------------------------------------------- shared checks
need_tools() {
  local t
  for t in "$@"; do command -v "$t" >/dev/null || die "missing tool: $t"; done
}

check_disk() {
  local type mounts
  [ "$(id -u)" -eq 0 ] || die "run as root"
  [ -n "$DISK" ] && [ -b "$DISK" ] || die "give a whole disk, e.g. /dev/nvme0n1"
  [ -f "$ROOTFS" ] || [ "$MODE" = recover ] || [ "$MODE" = undo ] || die "rootfs not found: $ROOTFS"
  type="$(lsblk -dno TYPE "$DISK")"
  if [ "$TEST" -eq 1 ]; then
    [ "$type" = loop ] || die "--test only works on loop devices"
    if [ "$MODE" = install ]; then [ -n "$RECOVERY_OUT" ] || die "--test needs --recovery-out"; fi
    if [ "$MODE" = reinstall ] || [ "$MODE" = recover ] || [ "$MODE" = undo ]; then
      [ -n "$RECOVERY_IN" ] || die "--test --reinstall needs --recovery-in (the test recovery key)"
    fi
  else
    [ "$type" = disk ] || die "$DISK is not a whole disk"
    [ -d /sys/firmware/efi ] || die "boot the Live USB in UEFI mode"
  fi
  mounts="$(lsblk -nro MOUNTPOINTS "$DISK")"
  [ -z "${mounts//[[:space:]]/}" ] || die "$DISK or one of its partitions is in use"
  [ ! -e "/dev/mapper/$MAPPER" ] || die "/dev/mapper/$MAPPER already exists"
  [ "$(blockdev --getsize64 "$DISK")" -ge $((20 * 1024 * 1024 * 1024)) ] || die "disk smaller than 20 GiB"
}

verify_rootfs_checksum() {
  if [ "$ROOTFS" = "$HERE/rootfs.tar.zst" ]; then
    [ -f "$HERE/SHA256SUMS" ] || [ "$TEST" -eq 1 ] || die "SHA256SUMS is missing next to install.sh; refusing to install an unverified rootfs"
    if [ -f "$HERE/SHA256SUMS" ]; then
      echo "Verifying checksum..."
      (cd "$HERE" && grep ' rootfs.tar.zst$' SHA256SUMS | sha256sum -c -) || die "checksum mismatch"
    fi
  fi
}

part() { if [[ "$DISK" =~ [0-9]$ ]]; then echo "${DISK}p$1"; else echo "${DISK}$1"; fi; }

wait_partitions() {
  local i _
  partprobe "$DISK" 2>/dev/null || true
  command -v udevadm >/dev/null && udevadm settle || true
  for i in 1 2 3; do
    for _ in $(seq 20); do [ -b "$(part $i)" ] && break; sleep 0.5; done
    [ -b "$(part $i)" ] || die "partition node $(part $i) did not appear"
  done
  ESP="$(part 1)"; BOOT="$(part 2)"; LUKS="$(part 3)"
}

# ---------------------------------------------------------------- shared installation steps
in_target() {
  if [ "$MODE" != install ]; then
    case "$*" in
      *cryptenroll*|*luksFormat*|*luksAddKey*|*luksKillSlot*|*luksRemoveKey*|*luksHeaderRestore*|*luksChangeKey*)
        die "refusing to touch the LUKS keys in $MODE mode: $*" ;;
    esac
  fi
  chroot "$TARGET" /usr/bin/env LANG=C.UTF-8 PATH=/usr/sbin:/usr/bin:/sbin:/bin "$@"
}

# Never allow key-slot or header changes outside a fresh install.
cryptsetup() {
  if [ "$MODE" != install ]; then
    case "${1:-}" in
      luksFormat|luksAddKey|luksKillSlot|luksRemoveKey|luksChangeKey|luksHeaderRestore|luksErase|reencrypt|convert|config|token|luksConvertKey|erase)
        die "refusing 'cryptsetup $1' in $MODE mode" ;;
    esac
  fi
  command cryptsetup "$@"
}

# The ESP is vfat: nothing from the image belongs there.
extract_rootfs() {
  tar --zstd -xpf "$ROOTFS" -C "$TARGET" --numeric-owner --xattrs --xattrs-include='*' \
    --exclude='boot/efi/*'
}

# sha256 of every file under /etc, taken right after the extraction (the "original" for later reports)
write_etc_baseline() {
  mkdir -p "$TARGET/var/lib/workstation"
  (cd "$TARGET/etc" && find . -type f -print0 | LC_ALL=C sort -z | xargs -0 -r sha256sum) > "$TARGET/var/lib/workstation/etc-baseline.sha256"
  chmod 0644 "$TARGET/var/lib/workstation/etc-baseline.sha256"
}

read_uuids() {
  ROOT_UUID="$(blkid -s UUID -o value "/dev/mapper/$MAPPER")"
  BOOT_UUID="$(blkid -s UUID -o value "$BOOT")"
  ESP_UUID="$(blkid -s UUID -o value "$ESP")"
  LUKS_UUID="$(cryptsetup luksUUID "$LUKS")"
}

# fstab, crypttab, kernel command line, hostname, hosts, resolv.conf, machine-id
write_system_config() {
  rm -f "$TARGET/.dockerenv" "$TARGET/usr/sbin/policy-rc.d"
  read_uuids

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

  local luks_args="rd.luks.name=$LUKS_UUID=$MAPPER rd.luks.options=$LUKS_UUID=fido2-device=auto,discard,token-timeout=10s"
  echo "GRUB_CMDLINE_LINUX=\"$luks_args\"" > "$TARGET/etc/default/grub.d/95-luks.cfg"

  echo "$HOSTNAME_NEW" > "$TARGET/etc/hostname"
  cat > "$TARGET/etc/hosts" <<EOF
127.0.0.1 localhost
127.0.1.1 $HOSTNAME_NEW
::1       localhost ip6-localhost ip6-loopback
EOF
  ln -sfn ../run/systemd/resolve/stub-resolv.conf "$TARGET/etc/resolv.conf"
  : > "$TARGET/etc/machine-id"
}

write_test_config() {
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
}

# only /dev /proc /sys /run: the data subvolumes are never mounted into a reinstall chroot
bind_mounts() {
  mount --rbind /dev "$TARGET/dev";  mount --make-rslave "$TARGET/dev";  MOUNTS+=("$TARGET/dev")
  mnt -t proc proc "$TARGET/proc"
  mount --rbind /sys "$TARGET/sys";  mount --make-rslave "$TARGET/sys";  MOUNTS+=("$TARGET/sys")
  mount --rbind /run "$TARGET/run";  mount --make-rslave "$TARGET/run";  MOUNTS+=("$TARGET/run")
}

enable_test_units() {
  in_target systemctl enable workstation-selftest.service
  # agetty vhangup()s ttyS0 and would cut off the self test's output
  in_target systemctl mask serial-getty@ttyS0.service
}

build_initrds() {
  local dir kver
  for dir in "$TARGET"/usr/lib/modules/*/; do
    kver="$(basename "$dir")"
    in_target dracut --force --no-hostonly --kver "$kver" "/boot/initrd.img-$kver"
  done
}

install_grub() {
  # GRUB 2.14 installs the removable path (EFI/BOOT) by default; checked in verify_boot_chain.
  local grub_args=(--target=x86_64-efi --efi-directory=/boot/efi --bootloader-id=ubuntu --uefi-secure-boot)
  if [ "$TEST" -eq 1 ]; then
    in_target grub-install "${grub_args[@]}" --no-nvram
  else
    in_target grub-install "${grub_args[@]}" \
      || { echo "NVRAM entry failed, relying on the removable path"; in_target grub-install "${grub_args[@]}" --no-nvram; }
  fi
  in_target update-grub
}

verify_boot_chain() {
  grep -q "rd.luks.name=$LUKS_UUID" "$TARGET/boot/grub/grub.cfg" || die "grub.cfg lacks the LUKS parameters"
  if grep -qE 'root=/dev/loop' "$TARGET/boot/grub/grub.cfg"; then die "grub.cfg points at a loop device"; fi
  [ -f "$TARGET/boot/efi/EFI/BOOT/BOOTX64.EFI" ] || die "removable boot path missing"
  [ -f "$TARGET/boot/efi/EFI/ubuntu/grub.cfg" ] || die "EFI/ubuntu/grub.cfg missing"
}

# path<TAB>sha256 of every regular file below $1 (lost+found excluded): the /boot and ESP fingerprints
manifest() { (cd "$1" && find . -path ./lost+found -prune -o -type f -print0 | LC_ALL=C sort -z | xargs -0 -r sha256sum); }

# ================================================================ fresh install
install_main() {
  need_tools sfdisk wipefs blkdiscard cryptsetup mkfs.vfat mkfs.ext4 mkfs.btrfs btrfs tar zstd blkid lsblk findmnt
  check_disk
  verify_rootfs_checksum

  # ---- questions
  if [ "$TEST" -eq 1 ]; then
    HOSTNAME_NEW=wstest; USERNAME=tester
  else
    echo; lsblk -o NAME,SIZE,MODEL,SERIAL,FSTYPE,LABEL "$DISK"; echo
    local serial confirm answer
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

  # ---- partitions
  echo "== partitioning"
  wipefs -a "$DISK" >/dev/null
  [ "$TEST" -eq 1 ] || blkdiscard -f "$DISK" 2>/dev/null || true
  sfdisk --wipe always --wipe-partitions always "$DISK" <<'EOF'
label: gpt
size=1GiB, type=C12A7328-F81F-11D2-BA4B-00A0C93EC93B, name=ESP
size=2GiB, type=0FC63DAF-8483-4772-8E79-3D69D8477DE4, name=boot
type=CA7D7CCB-63ED-4C53-861C-1742536059CC, name=cryptroot
EOF
  wait_partitions

  # ---- encryption
  echo "== encryption"
  mkdir -p /run/workstation-install
  WORK="$(mktemp -d /run/workstation-install/XXXXXX)"
  chmod 700 "$WORK"
  KEY="$WORK/temp.key"
  (umask 077; head -c 64 /dev/urandom > "$KEY")
  cryptsetup luksFormat --batch-mode --type luks2 --key-file "$KEY" "$LUKS"
  cryptsetup open --allow-discards --key-file "$KEY" "$LUKS" "$MAPPER"
  OPENED=1

  # ---- filesystems
  echo "== filesystems"
  mkfs.vfat -F 32 -n ESP "$ESP" >/dev/null
  mkfs.ext4 -q -F -L boot "$BOOT"
  mkfs.btrfs -q -f -L workstation "/dev/mapper/$MAPPER"

  TARGET="$(mktemp -d /tmp/ws-target.XXXXXX)"
  mount "/dev/mapper/$MAPPER" "$TARGET"
  local sv
  for sv in @ @home @log @flatpak @snapshots; do btrfs subvolume create "$TARGET/$sv" >/dev/null; done
  umount "$TARGET"

  mnt -o "$OPTS,subvol=@" "/dev/mapper/$MAPPER" "$TARGET"
  mkdir -p "$TARGET"/{home,var/log,var/lib/flatpak,.snapshots,boot}
  mnt -o "$OPTS,subvol=@home"      "/dev/mapper/$MAPPER" "$TARGET/home"
  mnt -o "$OPTS,subvol=@log"       "/dev/mapper/$MAPPER" "$TARGET/var/log"
  mnt -o "$OPTS,subvol=@flatpak"   "/dev/mapper/$MAPPER" "$TARGET/var/lib/flatpak"
  mnt -o "$OPTS,subvol=@snapshots" "/dev/mapper/$MAPPER" "$TARGET/.snapshots"
  mnt "$BOOT" "$TARGET/boot"
  mkdir -p "$TARGET/boot/efi"
  mnt -o umask=0077 "$ESP" "$TARGET/boot/efi"

  echo "== extracting root filesystem"
  extract_rootfs
  write_etc_baseline

  # ---- system config
  echo "== configuring"
  write_system_config
  [ "$TEST" -ne 1 ] || write_test_config
  bind_mounts
  [ "$TEST" -ne 1 ] || enable_test_units

  in_target useradd -m -s /usr/bin/zsh -G sudo "$USERNAME"
  if [ "$TEST" -eq 1 ]; then
    echo "$USERNAME:test-only-password" | in_target chpasswd
  else
    echo "Set the login password for $USERNAME (long; it is also the fallback without a YubiKey):"
    until in_target passwd "$USERNAME"; do echo "try again"; done
  fi

  # ---- LUKS tokens
  echo "== LUKS key slots"
  enroll() { in_target systemd-cryptenroll --unlock-key-file="$KEY" "$@" "$LUKS"; }

  if [ "$TEST" -eq 1 ]; then
    enroll --recovery-key > "$RECOVERY_OUT"
  else
    local n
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
  local rc=0
  cryptsetup open --test-passphrase --key-file "$KEY" "$LUKS" >/dev/null 2>&1 || rc=$?
  case "$rc" in
    0) die "temporary key is still active" ;;
    2) ;;
    *) die "could not verify that the temporary key was removed (cryptsetup exit $rc)" ;;
  esac
  rm -f "$KEY"

  # ---- initrd + bootloader
  echo "== initrd and bootloader"
  build_initrds
  install_grub
  verify_boot_chain

  if [ "$TEST" -ne 1 ]; then
    local hdr="$HERE/luks-header-$HOSTNAME_NEW.img"
    if cryptsetup luksHeaderBackup "$LUKS" --header-backup-file "$hdr"; then
      echo "LUKS header backup: $hdr  (move it to offline storage)"
    else
      echo "WARNING: could not write the LUKS header backup to $hdr" >&2
    fi
  fi

  sync
  echo "Installation finished."
}

# ================================================================ reinstall: helpers
fault() { [ "$TEST" -eq 1 ] && [ "${WS_TEST_FAULT:-}" = "$1" ] && die "injected fault at $1"; return 0; }

state_get() { [ -f "$1" ] && sed -n "s/^$2=//p" "$1" | head -n 1; return 0; }
state_set() {
  local k="$1" v="$2" tmp="$STATE_FILE.tmp"
  { [ ! -f "$STATE_FILE" ] || grep -v "^$k=" "$STATE_FILE" || true; echo "$k=$v"; } > "$tmp"
  mv "$tmp" "$STATE_FILE"
  sync -f "$STATE_FILE" 2>/dev/null || sync
}

on_battery() {
  local d any_bat=0
  for d in /sys/class/power_supply/*; do
    [ -r "$d/type" ] || continue
    case "$(cat "$d/type")" in
      Mains|USB_C|USB_PD) [ "$(cat "$d/online" 2>/dev/null)" = 1 ] && return 1 ;;
      Battery) any_bat=1 ;;
    esac
  done
  [ "$any_bat" -eq 1 ]
}

ro_partitions() {
  local i dev
  for i in 1 2 3; do
    dev="$(part $i)"
    if [ "$(blockdev --getro "$dev")" = 0 ]; then blockdev --setro "$dev"; RO_RESTORE+=("$dev"); fi
  done
}

# plain `cryptsetup open`: the FIDO2 token (PIN + touch) or the typed recovery key; the script never reads the key.
# --test: the recovery key from the test file, through stdin only.
unlock_existing() {
  local opts=() key
  [ "$DRY" -eq 0 ] || opts+=(--readonly)
  command cryptsetup isLuks --type luks2 "$LUKS" || die "$LUKS is not a LUKS2 container"
  if [ "$TEST" -eq 1 ]; then
    key="$(grep -oE '[cbdefghijklnrtuv]{8}(-[cbdefghijklnrtuv]{8}){7}' "$RECOVERY_IN" | head -n 1)"
    [ -n "$key" ] || die "no recovery key found in $RECOVERY_IN"
    printf '%s' "$key" | command cryptsetup open --key-file=- --disable-external-tokens "${opts[@]}" "$LUKS" "$MAPPER"
    key=""
  else
    echo "Unlock $LUKS: FIDO2 PIN and touch, or type the recovery key at the passphrase prompt."
    command cryptsetup open --allow-discards "${opts[@]}" "$LUKS" "$MAPPER"
  fi
  OPENED=1
}

# header area (everything before the data segment) and the metadata dump
luks_fingerprint() {
  local off
  off="$(command cryptsetup luksDump "$LUKS" | awk '/^Data segments:/{f=1} f && /offset:/{print $2; exit}')"
  [[ "$off" =~ ^[0-9]+$ ]] && [ "$off" -gt 0 ] || off=16777216
  { dd if="$LUKS" bs=4096 count=$(( off / 4096 )) status=none | sha256sum; command cryptsetup luksDump "$LUKS" | sha256sum; } | awk '{print $1}' | tr -d '\n'
}

check_luks_unchanged() {
  local after
  after="$(luks_fingerprint)"
  [ "$after" = "$LUKS_FP_BEFORE" ] || die "LUKS header changed during the run (before $LUKS_FP_BEFORE, after $after)"
  say "LUKS header unchanged (fingerprint ${after:0:16}...)."
}

mount_top() {
  TOP="$(mktemp -d /tmp/ws-top.XXXXXX)"
  if [ "$DRY" -eq 1 ]; then
    mount -o ro,rescue=nologreplay,subvolid=5 "/dev/mapper/$MAPPER" "$TOP"
  else
    mount -o "subvolid=5,$OPTS" "/dev/mapper/$MAPPER" "$TOP"
  fi
}

# The layout this installer creates; anything else is refused.
check_layout_disk() {
  local i
  [ "$(sfdisk --part-type "$DISK" 1)" = C12A7328-F81F-11D2-BA4B-00A0C93EC93B ] || die "layout: partition 1 is not an EFI system partition"
  [ "$(sfdisk --part-type "$DISK" 2)" = 0FC63DAF-8483-4772-8E79-3D69D8477DE4 ] || die "layout: partition 2 is not a Linux filesystem"
  [ "$(sfdisk --part-type "$DISK" 3)" = CA7D7CCB-63ED-4C53-861C-1742536059CC ] || die "layout: partition 3 is not the root partition type"
  [ "$(sfdisk --part-label "$DISK" 1)" = ESP ] && [ "$(sfdisk --part-label "$DISK" 2)" = boot ] && [ "$(sfdisk --part-label "$DISK" 3)" = cryptroot ] \
    || die "layout: partition names are not ESP/boot/cryptroot"
  [ -z "$(sfdisk --part-type "$DISK" 4 2>/dev/null)" ] || die "layout: more than three partitions"
  for i in 1 2 3; do wait_partitions_one "$i"; done
  [ "$(blkid -p -s TYPE -o value "$ESP")" = vfat ] && [ "$(blkid -p -s LABEL -o value "$ESP")" = ESP ] || die "layout: partition 1 is not vfat labelled ESP"
  [ "$(blkid -p -s TYPE -o value "$BOOT")" = ext4 ] && [ "$(blkid -p -s LABEL -o value "$BOOT")" = boot ] || die "layout: partition 2 is not ext4 labelled boot"
  [ "$(blkid -p -s TYPE -o value "$LUKS")" = crypto_LUKS ] || die "layout: partition 3 is not LUKS"
}
wait_partitions_one() { [ -b "$(part "$1")" ] || die "partition node $(part "$1") is missing"; }

check_layout_fs() {
  local sv
  [ "$(blkid -p -s TYPE -o value "/dev/mapper/$MAPPER")" = btrfs ] || die "layout: the LUKS container does not hold btrfs"
  [ "$(blkid -p -s LABEL -o value "/dev/mapper/$MAPPER")" = workstation ] || die "layout: btrfs label is not 'workstation'"
  for sv in @ @home @log @flatpak @snapshots; do
    [ -d "$TOP/$sv" ] || die "layout: subvolume $sv is missing"
    btrfs subvolume show "$TOP/$sv" >/dev/null 2>&1 || die "layout: $sv is not a btrfs subvolume"
  done
  [ -f "$TOP/@/etc/os-release" ] || [ -f "$TOP/@/usr/lib/os-release" ] || die "layout: @ does not look like a root filesystem"
}

os_version() { # $1 = os-release file
  [ -f "$1" ] && sed -n 's/^VERSION_ID="\{0,1\}\([^"]*\)"\{0,1\}$/\1/p' "$1" | head -n 1; return 0
}

free_bytes() {
  local f
  f="$(btrfs filesystem usage -b "$TOP" 2>/dev/null | awk '/Free \(estimated\)/{print $3; exit}')"
  [[ "$f" =~ ^[0-9]+$ ]] || f="$(df -B1 --output=avail "$TOP" | tail -n 1 | tr -d ' ')"
  echo "$f"
}

# facts from the new rootfs without extracting it: size, os-release, passwd/group/shells, /etc listing
scan_rootfs() {
  META="$WORK/meta"; mkdir -p "$META"
  tar --zstd -xf "$ROOTFS" -C "$META" --wildcards etc/passwd etc/group etc/shells usr/lib/os-release 2>/dev/null \
    || die "cannot read the metadata of $ROOTFS"
  [ -f "$META/etc/passwd" ] && [ -f "$META/usr/lib/os-release" ] || die "$ROOTFS lacks etc/passwd or usr/lib/os-release"
  NEW_VERSION="$(os_version "$META/usr/lib/os-release")"
  NEW_ETC_LIST="$WORK/new-etc.list"
  ROOTFS_BYTES="$(tar --zstd -tvf "$ROOTFS" | awk -v out="$NEW_ETC_LIST" '{ s += $3; if ($6 ~ /^etc\//) print $6 > out } END { print s + 0 }')"
  [ -f "$NEW_ETC_LIST" ] || : > "$NEW_ETC_LIST"
}

detect_user() {
  local old="$TOP/@" homes="$TOP/@home" name uid gid home shell line n=0
  while IFS=: read -r name _ uid gid _ home shell; do
    [[ "$uid" =~ ^[0-9]+$ ]] || continue
    [ "$uid" -ge 1000 ] && [ "$uid" -lt 60000 ] && [ "$name" != nobody ] || continue
    case "$home" in /home/*) ;; *) continue ;; esac
    [ -d "$homes/${home#/home/}" ] || continue
    U_NAME="$name"; U_UID="$uid"; U_GID="$gid"; U_HOME="$home"; U_SHELL="$shell"; n=$((n + 1))
  done < "$old/etc/passwd"
  [ "$n" -eq 1 ] || die "expected exactly one regular user with a home directory in the old root, found $n; reinstall refuses"
  [[ "$U_NAME" =~ ^[a-z_][a-z0-9_-]{0,30}$ ]] || die "unusual user name in the old root: refusing"
  [ "$(stat -c %u:%g "$homes/${U_HOME#/home/}")" = "$U_UID:$U_GID" ] \
    || die "the owner of $U_HOME does not match the UID/GID of $U_NAME in the old root: refusing"
  U_PGROUP="$(awk -F: -v g="$U_GID" '$3==g{print $1; exit}' "$old/etc/group")"
  [ -n "$U_PGROUP" ] || die "the primary group (GID $U_GID) of $U_NAME is not in the old /etc/group"
  U_GROUPS=(); U_SKIPPED=()
  while IFS= read -r line; do
    [ "$line" != "$U_PGROUP" ] || continue
    if grep -q "^$line:" "$META/etc/group"; then U_GROUPS+=("$line"); else U_SKIPPED+=("$line"); fi
  done < <(awk -F: -v u="$U_NAME" '{ n = split($4, a, ","); for (i = 1; i <= n; i++) if (a[i] == u) print $1 }' "$old/etc/group")
  U_HASH="$(awk -F: -v u="$U_NAME" '$1==u{print $2; exit}' "$old/etc/shadow")"
  [ -n "$U_HASH" ] || die "no password hash for $U_NAME in the old /etc/shadow"
  U_HASHKIND="$(printf '%s' "$U_HASH" | sed -n 's/^\(\$[^$]*\$\).*/\1/p')"
  # collisions with the new rootfs
  awk -F: -v u="$U_NAME" -v id="$U_UID" '$1==u || $3==id {f=1} END{exit !f}' "$META/etc/passwd" && die "the new rootfs already has an account named $U_NAME or UID $U_UID"
  awk -F: -v g="$U_PGROUP" -v id="$U_GID" '$1==g || $3==id {f=1} END{exit !f}' "$META/etc/group" && die "the new rootfs already has a group named $U_PGROUP or GID $U_GID"
  grep -qxF "$U_SHELL" "$META/etc/shells" || die "the shell $U_SHELL of $U_NAME is not listed in the new /etc/shells"
  return 0
}

detect_old_yubikey() {
  OLD_YK=0
  [ -s "$TOP/@/etc/u2f_mappings" ] || return 0
  grep -qs '# workstation-yubikey$' "$TOP/@/etc/pam.d/sudo" "$TOP/@/etc/pam.d/gdm-password" "$TOP/@/etc/pam.d/polkit-1" 2>/dev/null && OLD_YK=1
  return 0
}

# the whitelist; every entry is reported as carried or missing
carry_list() {
  printf '%s\n' etc/machine-id etc/hostname 'etc/ssh/ssh_host_*' 'etc/NetworkManager/system-connections/*' \
    var/lib/bluetooth "var/lib/AccountsService/users/$U_NAME" "var/lib/AccountsService/icons/$U_NAME" \
    etc/u2f_mappings "var/lib/systemd/linger/$U_NAME" var/lib/NetworkManager/secret_key
}

carry_one() { # relative path or glob below the old root; copies into $TARGET keeping owner and mode
  local rel="$1" src dst found=0
  # shellcheck disable=SC2086
  for src in $TOP/@/$rel; do
    [ -e "$src" ] || [ -L "$src" ] || continue
    found=1
    dst="$TARGET/${src#"$TOP/@/"}"
    mkdir -p "$(dirname "$dst")"
    if [ -d "$src" ] && [ ! -L "$src" ]; then
      mkdir -p "$dst"; cp -a "$src/." "$dst/"
      chown --reference="$src" "$dst"; chmod --reference="$src" "$dst"
    else
      cp -a "$src" "$dst"
    fi
    CARRIED+=("${src#"$TOP/@/"}")
  done
  [ "$found" -eq 1 ] || MISSING+=("$rel")
  return 0
}

report_carry_dry() { # existence only
  local rel src found
  while IFS= read -r rel; do
    found=0
    # shellcheck disable=SC2086
    for src in $TOP/@/$rel; do [ -e "$src" ] || [ -L "$src" ] || continue; found=1; say "    present  /${src#"$TOP/@/"}"; done
    [ "$found" -eq 1 ] || say "    missing  /$rel"
  done < <(carry_list)
}

# manual packages in the old root that the new image does not contain; /etc differences. Report only.
build_not_carried_report() { # $1 = output file, $2 = "new package list" file or empty
  local out="$1" newpk="$2" old="$TOP/@" oldpk
  {
    echo "# Not carried over (report only; nothing here was applied)"
    echo
    echo "## Manually installed packages in the old root that are not in the new image"
    oldpk="$WORK/old-manual.list"
    apt-mark -o Dir::State::status="$old/var/lib/dpkg/status" -o Dir::State::extended_states="$old/var/lib/apt/extended_states" showmanual 2>/dev/null \
      | sed 's/:.*//' | sort -u > "$oldpk" || : > "$oldpk"
    if [ -n "$newpk" ] && [ -s "$newpk" ]; then comm -23 "$oldpk" "$newpk" | sed 's/^/  /'; else echo "  (no package list of the new image available)"; fi
    echo
    echo "## /etc files of the old root that differ from the original image"
    if [ -f "$old/var/lib/workstation/etc-baseline.sha256" ]; then
      echo "  (compared with the baseline stored by the installer)"
      ( cd "$old/etc" && find . -type f -print0 | LC_ALL=C sort -z | xargs -0 -r sha256sum ) > "$WORK/old-etc.sha" 2>/dev/null || : > "$WORK/old-etc.sha"
      awk 'NR==FNR { base[$2] = $1; next } { if (!($2 in base)) print "  added     /etc/" substr($2, 3); else if (base[$2] != $1) print "  modified  /etc/" substr($2, 3) }' \
        "$old/var/lib/workstation/etc-baseline.sha256" "$WORK/old-etc.sha" | sort
    else
      echo "  (no baseline from the installer in the old root: modified package conffiles, then files that the new image does not have)"
      dpkg --root="$old" -V 2>/dev/null | awk '$NF ~ /^\/etc\// {print "  modified  " $NF}' | sort -u
      ( cd "$old" && find etc -type f -o -type l | sort ) | while IFS= read -r f; do
        grep -qxF "$f" "$NEW_ETC_LIST" || echo "  only-old  /$f"
      done
    fi
  } > "$out"
}

print_plan() {
  say
  say "================ reinstall plan ================"
  say "Disk:            $DISK"
  say "Partitions:      ESP $(part 1), /boot $(part 2), LUKS2 $(part 3)  (partition table kept)"
  say "LUKS UUID:       $LUKS_UUID_NOW  (header, key slots and tokens are not touched)"
  say "Filesystem:      btrfs 'workstation'"
  say "Subvolumes:"
  btrfs subvolume list "$TOP" | sed 's/^/    /'
  say "Free space:      $(( FREE_BYTES / 1048576 )) MiB; the new root needs about $(( ROOTFS_BYTES / 1048576 )) MiB unpacked (+ margin)"
  say "Old release:     ${OLD_VERSION:-unknown}    New release: ${NEW_VERSION:-unknown}"
  say "User:            $U_NAME  UID $U_UID  GID $U_GID ($U_PGROUP)  shell $U_SHELL"
  say "  groups kept:   ${U_GROUPS[*]:-(none)}"
  say "  groups skipped (missing in the new root): ${U_SKIPPED[*]:-(none)}"
  say "  password:      the old hash is carried over (${U_HASHKIND:-unknown} format), not printed"
  say "  home:          $U_HOME stays in @home, owner unchanged"
  say "YubiKey login:   $( [ "$OLD_YK" -eq 1 ] && echo 'enabled in the old root: PAM/polkit/udev are regenerated with --reapply (mapping kept)' || echo 'not enabled in the old root: not enabling it' )"
  if [ "${#NESTED[@]}" -gt 0 ]; then say "Nested subvolumes inside @:  ${NESTED[*]}   <-- reinstall refuses while they exist"; else say "Nested subvolumes inside @:  none"; fi
  say "Carry-over (whitelist):"
  report_carry_dry
  say "REPLACED:         @ (new root), /boot and the kernel/initrd/GRUB on the ESP"
  say "KEPT untouched:   @home @log @flatpak @snapshots, LUKS header/key slots/tokens, partition table"
  say "Safety copy:      the old root stays as snapshot @snapshots/<time>-pre-reinstall (read-only), with tar backups of /boot and the ESP."
  say "                  Extra disk use: the old root's data stays allocated while the snapshot exists (about $(( OLD_USED / 1048576 )) MiB)."
  say "                  Snapshots made before the reinstall will not match /boot afterwards (workstation-rollback restores /boot for the pre-reinstall one)."
  say "Not carried over report:"
  sed 's/^/    /' "$WORK/not-carried-over.txt"
  say "================================================"
  say
}

# ---- tars of the real /boot and ESP (read-only mounts; nothing on those partitions is written)
make_boot_backups() { # $1 = directory inside the snapshot
  local d="$1"
  mkdir -p "$WORK/bootro" "$WORK/espro"
  mnt -o ro,noload "$BOOT" "$WORK/bootro"
  mnt -o ro "$ESP" "$WORK/espro"
  tar --zstd -cpf "$d/boot.tar.zst" -C "$WORK/bootro" --numeric-owner --exclude=./lost+found .
  tar --zstd -cf "$d/esp.tar.zst" -C "$WORK/espro" .
  manifest "$WORK/bootro" > "$d/boot.sha256"
  manifest "$WORK/espro" > "$d/esp.sha256"
  tar --zstd -tf "$d/boot.tar.zst" >/dev/null && tar --zstd -tf "$d/esp.tar.zst" >/dev/null || die "the /boot or ESP backup is not readable"
  umount "$WORK/bootro" "$WORK/espro"
}

# wipe and restore /boot and the ESP from the tars in $1; verified against the stored manifests
restore_boot_from_tars() {
  local d="$1" b="$WORK/bootrw" e="$WORK/esprw"
  [ -f "$d/boot.tar.zst" ] && [ -f "$d/esp.tar.zst" ] && [ -f "$d/boot.sha256" ] && [ -f "$d/esp.sha256" ] || { echo "ERROR: backups missing in $d" >&2; return 1; }
  mkdir -p "$b" "$e"
  mnt "$BOOT" "$b"
  mnt -o umask=0077 "$ESP" "$e"
  find "$b" -mindepth 1 -maxdepth 1 ! -name lost+found -exec rm -rf {} + || return 1
  tar --zstd -xpf "$d/boot.tar.zst" -C "$b" --numeric-owner || return 1
  find "$e" -mindepth 1 -maxdepth 1 -exec rm -rf {} + || return 1
  tar --zstd -xf "$d/esp.tar.zst" -C "$e" --no-same-owner --no-same-permissions || return 1
  sync
  [ "$(manifest "$b")" = "$(cat "$d/boot.sha256")" ] || { echo "ERROR: /boot does not match its backup after the restore" >&2; return 1; }
  [ "$(manifest "$e")" = "$(cat "$d/esp.sha256")" ] || { echo "ERROR: the ESP does not match its backup after the restore" >&2; return 1; }
  umount "$b" "$e"
  say "/boot and the ESP were restored from $d and verified."
}

find_state() { # $1 = phase regex; prints the newest matching state file
  local f p files
  mapfile -t files < <(printf '%s\n' "$TOP"/@snapshots/*-pre-reinstall.state | sort -r)
  for f in "${files[@]}"; do
    [ -f "$f" ] || continue
    p="$(state_get "$f" PHASE)"
    if [[ "$p" =~ $1 ]]; then echo "$f"; return 0; fi
  done
  return 1
}

discard_attempt() { # delete what an unfinished attempt created: @.new, the snapshot, the state file
  [ -d "$TOP/@.new" ] && { btrfs subvolume delete "$TOP/@.new" >/dev/null; }
  [ -n "$SNAP" ] && [ -d "$TOP/@snapshots/$SNAP" ] && { btrfs subvolume delete "$TOP/@snapshots/$SNAP" >/dev/null; }
  [ -n "$STATE_FILE" ] && rm -f "$STATE_FILE" "$STATE_FILE.tmp"
  return 0
}

# Shared by the automatic revert, --recover and (for the root swap) --undo.
revert_attempt() { # uses STATE_FILE and SNAP; needs TOP mounted rw and the mapping open
  local step
  step="$(state_get "$STATE_FILE" STEP)"
  case "$step" in
    boot-replacing|boot-replaced)
      restore_boot_from_tars "$TOP/@snapshots/$SNAP/var/lib/workstation/pre-reinstall" || return 1 ;;
  esac
  if [ -d "$TOP/@.old" ]; then
    if [ -d "$TOP/@" ]; then mv "$TOP/@" "$TOP/@.new" || return 1; fi
    mv "$TOP/@.old" "$TOP/@" || return 1
    say "Root subvolume restored: @.old -> @."
  fi
  discard_attempt
  say "The system is unchanged."
}

reinstall_failure() {
  set +e
  [ "$PHASE_NOW" != none ] && echo "ERROR: the reinstall failed in phase $PHASE_NOW." >&2
  case "$PHASE_NOW" in
    A)
      if [ -n "$TOP" ] && mountpoint -q "$TOP"; then discard_attempt; echo "Nothing was changed on the system (phase A is discardable)." >&2; fi ;;
    B)
      echo "Trying to revert the swap automatically..." >&2
      if [ "$TEST" -eq 1 ] && [ "${WS_TEST_NO_AUTOREVERT:-}" = 1 ]; then   # test only: exercise --recover
        print_recovery_help
      elif [ -n "$TOP" ] && mountpoint -q "$TOP" && revert_attempt; then
        echo "Reverted: the old system is in place again." >&2
      else
        print_recovery_help
      fi ;;
  esac
}

print_recovery_help() {
  cat >&2 <<EOF

AUTOMATIC REVERT FAILED. The old root is intact as @.old (or in the snapshot $SNAP). From the Live USB:
  sudo ./install.sh --reinstall --recover $DISK       # reverts from the state file
or by hand (replace <time> as needed):
  sudo cryptsetup open $LUKS $MAPPER
  sudo mount -o subvolid=5 /dev/mapper/$MAPPER /mnt
  sudo mv /mnt/@ /mnt/@.new ; sudo mv /mnt/@.old /mnt/@          # only if @.old exists
  # if /boot was already replaced, restore it from the backups next to the snapshot:
  #   /mnt/@snapshots/$SNAP/var/lib/workstation/pre-reinstall/{boot,esp}.tar.zst
EOF
}

# ================================================================ reinstall: dry-run and real run
reinstall_main() {
  need_tools sfdisk cryptsetup btrfs tar zstd blkid lsblk findmnt blockdev sha256sum awk sort comm apt-mark dpkg dd
  check_disk
  verify_rootfs_checksum
  wait_partitions
  mkdir -p /run/workstation-install
  WORK="$(mktemp -d /run/workstation-install/XXXXXX)"; chmod 700 "$WORK"

  check_layout_disk
  [ "$DRY" -eq 0 ] || ro_partitions
  unlock_existing
  LUKS_FP_BEFORE="$(luks_fingerprint)"
  mount_top
  check_layout_fs

  # leftovers of an earlier run
  if [ -e "$TOP/@.new" ] || [ -e "$TOP/@.old" ] || find_state 'staged|swapping' >/dev/null; then
    die "an earlier reinstall left @.new, @.old or a state file behind. Run: sudo ./install.sh --reinstall --recover $DISK"
  fi

  # ---- facts
  LUKS_UUID_NOW="$(command cryptsetup luksUUID "$LUKS")"
  scan_rootfs
  OLD_VERSION="$(os_version "$TOP/@/usr/lib/os-release")"; [ -n "$OLD_VERSION" ] || OLD_VERSION="$(os_version "$TOP/@/etc/os-release")"
  detect_user
  detect_old_yubikey
  mapfile -t NESTED < <(btrfs subvolume list -o "$TOP/@" 2>/dev/null | awk '{print $NF}')
  FREE_BYTES="$(free_bytes)"
  OLD_USED="$(btrfs filesystem du -s --raw "$TOP/@" 2>/dev/null | awk 'END{print $1+0}')"
  HOSTNAME_NEW="$(head -n 1 "$TOP/@/etc/hostname" 2>/dev/null || true)"
  [[ "$HOSTNAME_NEW" =~ ^[a-z0-9][a-z0-9-]{0,62}$ ]] || die "the old /etc/hostname is missing or invalid"
  local newpk=""
  if [ -s "$HERE/packages.manifest" ] && [ "$ROOTFS" = "$HERE/rootfs.tar.zst" ]; then
    newpk="$WORK/new-packages.list"; awk '{print $1}' "$HERE/packages.manifest" | sed 's/:.*//' | sort -u > "$newpk"
  fi
  build_not_carried_report "$WORK/not-carried-over.txt" "$newpk"
  print_plan

  # ---- blockers
  local blockers=0
  if [ "${#NESTED[@]}" -gt 0 ]; then echo "BLOCKER: nested subvolumes inside @ are not snapshotted with it; move or remove them first." >&2; blockers=1; fi
  local need=$(( ROOTFS_BYTES + 2 * 1024 * 1024 * 1024 ))
  if [ "$FREE_BYTES" -lt "$need" ]; then echo "BLOCKER: not enough free space ($(( FREE_BYTES / 1048576 )) MiB free, $(( need / 1048576 )) MiB needed while the old root still exists)." >&2; blockers=1; fi
  if [ "$DRY" -eq 1 ]; then
    check_luks_unchanged
    say "Dry run finished: nothing was written."
    [ "$blockers" -eq 0 ] || exit 1
    return 0
  fi
  [ "$blockers" -eq 0 ] || die "preflight failed (see above); nothing was changed"

  # ---- confirmations
  if [ "$TEST" -ne 1 ]; then
    local serial confirm answer
    serial="$(lsblk -dno SERIAL "$DISK" | tr -d ' ')"; confirm="${serial:-$DISK}"
    if on_battery; then
      echo "WARNING: the machine runs on battery. A power loss during the swap can leave /boot and the root out of step."
      read -rp "Type 'battery' to continue anyway: " answer; [ "$answer" = battery ] || die "not confirmed"
    fi
    if [ -n "$OLD_VERSION" ] && [ -n "$NEW_VERSION" ] && dpkg --compare-versions "$NEW_VERSION" lt "$OLD_VERSION"; then
      echo "WARNING: the new release ($NEW_VERSION) is OLDER than the installed one ($OLD_VERSION). Your home data and settings may have been written by a newer release and may not work with an older one."
      read -rp "Type 'downgrade' to continue anyway: " answer; [ "$answer" = downgrade ] || die "not confirmed"
    fi
    echo "The root of $DISK (@) will be replaced. Data subvolumes and the LUKS keys are kept."
    read -rp "Type the device path ($DISK) to continue: " answer; [ "$answer" = "$DISK" ] || die "not confirmed"
    read -rp "Type the user name ($U_NAME) to continue: " answer; [ "$answer" = "$U_NAME" ] || die "not confirmed"
  fi

  reinstall_phase_a
  reinstall_phase_b
  check_luks_unchanged
  sync
  PHASE_NOW="done"
  say "Reinstall finished. Reboot, then run the first-boot checklist (docs/INSTALL.md)."
  say "The old root is kept as snapshot $SNAP. Undo from the Live USB: sudo ./install.sh --reinstall --undo $DISK"
  say "Delete it when you are happy: sudo btrfs subvolume delete /.snapshots/$SNAP && sudo rm -f /.snapshots/$SNAP.state"
}

reinstall_phase_a() {
  local stamp pre
  PHASE_NOW=A
  stamp="$(date +%Y%m%d-%H%M%S)"; SNAP="$stamp-pre-reinstall"
  STATE_FILE="$TOP/@snapshots/$SNAP.state"
  state_set PHASE staged; state_set SNAP "$SNAP"; state_set STEP none

  say "== pre-reinstall snapshot and /boot + ESP backups"
  btrfs subvolume snapshot "$TOP/@" "$TOP/@snapshots/$SNAP" >/dev/null
  pre="$TOP/@snapshots/$SNAP/var/lib/workstation/pre-reinstall"
  mkdir -p "$pre"; chmod 700 "$pre"
  read_uuids
  make_boot_backups "$pre"
  fault after-snapshot

  say "== new root (@.new)"
  btrfs subvolume create "$TOP/@.new" >/dev/null
  TARGET="$(mktemp -d /tmp/ws-target.XXXXXX)"
  # only @.new is mounted: no data subvolume, not /boot, not the ESP
  mnt -o "subvol=@.new,$OPTS" "/dev/mapper/$MAPPER" "$TARGET"
  extract_rootfs
  [ -z "$TEST_OVERLAY" ] || tar --zstd -xpf "$TEST_OVERLAY" -C "$TARGET" --numeric-owner
  mkdir -p "$TARGET"/{home,var/log,var/lib/flatpak,.snapshots,boot/efi}
  write_etc_baseline
  fault after-extract

  say "== configuring"
  write_system_config
  [ "$TEST" -ne 1 ] || write_test_config
  CARRIED=(); MISSING=()
  local rel
  while IFS= read -r rel; do carry_one "$rel"; done < <(carry_list)
  bind_mounts
  [ "$TEST" -ne 1 ] || enable_test_units
  recreate_user
  if [ "$OLD_YK" -eq 1 ]; then
    in_target /usr/local/sbin/workstation-yubikey-setup --reapply
  fi

  say "== initrd (staged in @.new/boot) and verification"
  build_initrds
  in_target bash /usr/local/lib/workstation/verify-rootfs
  fault before-swap
  umount -R "$TARGET"; MOUNTS=()
  rmdir "$TARGET"; TARGET=""

  {
    echo "reinstall of $stamp: $OLD_VERSION -> $NEW_VERSION, user $U_NAME ($U_UID:$U_GID)"
    echo "carried:"; printf '  /%s\n' "${CARRIED[@]}"
    echo "missing in the old root (not carried):"; printf '  /%s\n' "${MISSING[@]}"
  } > "$pre/plan.txt"
  cp "$WORK/not-carried-over.txt" "$pre/not-carried-over.txt"
  chmod 600 "$pre"/*
  btrfs property set -ts "$TOP/@snapshots/$SNAP" ro true
}

recreate_user() {
  local groups_csv args f
  groups_csv="$(IFS=,; echo "${U_GROUPS[*]:-}")"
  in_target groupadd -g "$U_GID" "$U_PGROUP"
  args=(-M -u "$U_UID" -g "$U_GID" -s "$U_SHELL")
  [ -z "$groups_csv" ] || args+=(-G "$groups_csv")
  in_target useradd "${args[@]}" "$U_NAME"
  printf '%s:%s\n' "$U_NAME" "$U_HASH" | in_target chpasswd -e
  # keep the old sub-ID ranges: rootless podman storage in @home is owned by them
  for f in subuid subgid; do
    if grep -q "^$U_NAME:" "$TOP/@/etc/$f" 2>/dev/null; then
      sed -i "/^$U_NAME:/d" "$TARGET/etc/$f"
      grep "^$U_NAME:" "$TOP/@/etc/$f" >> "$TARGET/etc/$f"
    fi
  done
  if in_target sh -c 'command -v getsubids >/dev/null'; then
    local want got
    want="$(grep "^$U_NAME:" "$TOP/@/etc/subuid" 2>/dev/null | awk -F: '{print $2 ":" $3}' | sort || true)"
    if [ -n "$want" ]; then
      got="$(in_target getsubids "$U_NAME" | awk '{print $3 ":" $4}' | sort)"
      [ "$want" = "$got" ] || die "subuid ranges of $U_NAME do not match the old ones"
    fi
    want="$(grep "^$U_NAME:" "$TOP/@/etc/subgid" 2>/dev/null | awk -F: '{print $2 ":" $3}' | sort || true)"
    if [ -n "$want" ]; then
      got="$(in_target getsubids -g "$U_NAME" | awk '{print $3 ":" $4}' | sort)"
      [ "$want" = "$got" ] || die "subgid ranges of $U_NAME do not match the old ones"
    fi
  fi
}

reinstall_phase_b() {
  local staged
  PHASE_NOW=B
  state_set PHASE swapping
  say "== swapping the root (critical section)"
  mv "$TOP/@" "$TOP/@.old"
  mv "$TOP/@.new" "$TOP/@"
  fault after-rename

  state_set STEP boot-replacing
  staged="$TOP/@/boot"
  mkdir -p "$WORK/bootrw"
  mnt "$BOOT" "$WORK/bootrw"
  find "$WORK/bootrw" -mindepth 1 -maxdepth 1 ! -name lost+found -exec rm -rf {} +
  cp -a "$staged/." "$WORK/bootrw/"
  sync
  [ "$(manifest "$staged")" = "$(manifest "$WORK/bootrw")" ] || die "the copy of the staged /boot is not identical"
  umount "$WORK/bootrw"
  state_set STEP boot-replaced
  find "$staged" -mindepth 1 -delete
  fault after-boot-copy

  TARGET="$(mktemp -d /tmp/ws-target.XXXXXX)"
  mnt -o "subvol=@,$OPTS" "/dev/mapper/$MAPPER" "$TARGET"
  mnt "$BOOT" "$TARGET/boot"
  mkdir -p "$TARGET/boot/efi"
  mnt -o umask=0077 "$ESP" "$TARGET/boot/efi"
  bind_mounts
  say "== bootloader"
  install_grub
  verify_boot_chain
  fault after-grub
  umount -R "$TARGET"; MOUNTS=()

  btrfs subvolume delete "$TOP/@.old" >/dev/null
  state_set PHASE "done"; state_set STEP none; state_set UNDO available
}

# ================================================================ recover and undo
reinstall_recover_main() {
  need_tools sfdisk cryptsetup btrfs tar zstd blkid lsblk findmnt blockdev sha256sum awk sort
  check_disk
  wait_partitions
  mkdir -p /run/workstation-install; WORK="$(mktemp -d /run/workstation-install/XXXXXX)"; chmod 700 "$WORK"
  check_layout_disk
  unlock_existing
  LUKS_FP_BEFORE="$(luks_fingerprint)"
  mount_top
  check_layout_fs
  read_uuids
  STATE_FILE="$(find_state 'staged|swapping')" || die "no interrupted reinstall found (no state file in 'staged' or 'swapping')"
  SNAP="$(state_get "$STATE_FILE" SNAP)"
  say "Interrupted reinstall found: snapshot $SNAP, phase $(state_get "$STATE_FILE" PHASE), step $(state_get "$STATE_FILE" STEP)."
  say "Will: restore /boot and the ESP from the backups if they were replaced, rename @.old back to @, delete @.new and the snapshot."
  confirm_device_and_nothing_else
  revert_attempt || { print_recovery_help; die "recover failed"; }
  check_luks_unchanged
}

confirm_device_and_nothing_else() {
  [ "$TEST" -eq 1 ] && return 0
  local answer
  read -rp "Type the device path ($DISK) to continue: " answer; [ "$answer" = "$DISK" ] || die "not confirmed"
}

reinstall_undo_main() {
  need_tools sfdisk cryptsetup btrfs tar zstd blkid lsblk findmnt blockdev sha256sum awk sort
  check_disk
  wait_partitions
  mkdir -p /run/workstation-install; WORK="$(mktemp -d /run/workstation-install/XXXXXX)"; chmod 700 "$WORK"
  check_layout_disk
  unlock_existing
  LUKS_FP_BEFORE="$(luks_fingerprint)"
  mount_top
  check_layout_fs
  read_uuids
  STATE_FILE="$(find_state '^done$')" || die "no finished reinstall with an undo marker found"
  [ "$(state_get "$STATE_FILE" UNDO)" = available ] || die "undo is not available (state: $(state_get "$STATE_FILE" UNDO))"
  SNAP="$(state_get "$STATE_FILE" SNAP)"
  [ -d "$TOP/@snapshots/$SNAP" ] || die "the pre-reinstall snapshot $SNAP is gone; undo is impossible"
  local pre="$TOP/@snapshots/$SNAP/var/lib/workstation/pre-reinstall" uname_old
  [ -f "$pre/boot.tar.zst" ] && [ -f "$pre/esp.tar.zst" ] || die "the /boot and ESP backups are missing in the snapshot"
  uname_old="$(awk -F: '$3>=1000 && $3<60000 && $1!="nobody"{print $1; exit}' "$TOP/@snapshots/$SNAP/etc/passwd")"
  local broken
  broken="@broken-$(date +%Y%m%d-%H%M%S)"
  say
  say "================ undo plan ================"
  say "Restore the pre-reinstall root $SNAP as @ (the current @ is kept as $broken)."
  say "Restore /boot and the ESP from the backups taken before the reinstall."
  say "KEPT as they are now: @home @log @flatpak @snapshots, LUKS keys. Files changed in @home since the reinstall stay changed."
  say "==========================================="
  if [ "$TEST" -ne 1 ]; then
    local answer
    read -rp "Type the device path ($DISK) to continue: " answer; [ "$answer" = "$DISK" ] || die "not confirmed"
    read -rp "Type the user name (${uname_old:-?}) to continue: " answer; [ "$answer" = "${uname_old:-?}" ] || die "not confirmed"
  fi
  mv "$TOP/@" "$TOP/$broken"
  if ! btrfs subvolume snapshot "$TOP/@snapshots/$SNAP" "$TOP/@" >/dev/null; then
    mv "$TOP/$broken" "$TOP/@"; die "could not restore the snapshot; nothing changed"
  fi
  restore_boot_from_tars "$pre" || die "restoring /boot failed; the root is already the old one. Restore by hand from $pre"
  rm -rf "$TOP/@/var/lib/workstation/pre-reinstall"
  TARGET="$(mktemp -d /tmp/ws-target.XXXXXX)"
  mnt -o "subvol=@,$OPTS" "/dev/mapper/$MAPPER" "$TARGET"
  mnt "$BOOT" "$TARGET/boot"
  mnt -o umask=0077 "$ESP" "$TARGET/boot/efi"
  verify_boot_chain
  umount -R "$TARGET"; MOUNTS=()
  state_set UNDO used; state_set PHASE undone
  check_luks_unchanged
  say "Undone. Reboot into the old system. The reinstalled root is kept as $broken at the top level of the btrfs."
  say "Delete it later with: sudo mount -o subvolid=5 /dev/mapper/$MAPPER /mnt && sudo btrfs subvolume delete /mnt/$broken; sudo umount /mnt  (after unlocking, e.g. from the running system: use its own mapper name)"
}

# ================================================================ main
if [ "${WS_LIB_ONLY:-0}" = 1 ]; then return 0 2>/dev/null || exit 0; fi
parse_args "$@"
case "$MODE" in
  install) install_main ;;
  reinstall) reinstall_main ;;
  recover) reinstall_recover_main ;;
  undo) reinstall_undo_main ;;
esac
