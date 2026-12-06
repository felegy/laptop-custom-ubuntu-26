#!/bin/bash
# Build ONE installer stick: the unmodified Ubuntu 26.04 desktop Live ISO plus an ext4
# partition labelled WSPAYLOAD that holds the installer payload (rootfs.tar.zst, install.sh, ...).
#
#   scripts/make-usb.sh --device /dev/sdX            # full write: ISO + partition + payload (needs root)
#   scripts/make-usb.sh --update-payload --device /dev/sdX
#   scripts/make-usb.sh --image usb.img [--size BYTES]   # same layout in a file (no root needed)
#   scripts/make-usb.sh --check --device /dev/sdX|--image FILE   # verify a stick or image
#
# Options:
#   --from DIR     payload source (default: output/); treated as data, never executed
#   --cache DIR    ISO cache (default: cache/, git-ignored)
#   --size BYTES   image size for --image (default 15000000000, a typical "16 GB" stick)
#
# --device ERASES the whole stick. There is no --yes flag: you type the device path to confirm.
set -euo pipefail

# ---------------------------------------------------------------- pinned ISO
ISO_VERSION=26.04.1
ISO_NAME="ubuntu-$ISO_VERSION-desktop-amd64.iso"
ISO_URL_BASE="https://releases.ubuntu.com/26.04"
ISO_SHA256=601e30fbf5d97759367c632e2c33630665039b7e2158fd068403da3ccf1bda1f
ISO_BYTES=6482409472
# Ubuntu CD Image Automatic Signing Key (2012)
KEY_FPR=843938DF228D22F7B3742BC0D94AA3F0EFE21092
KEY_URL="https://keyserver.ubuntu.com/pks/lookup?op=get&search=0xD94AA3F0EFE21092"
# the hybrid ISO's own GPT: p1 ISO9660, p2 appended EFI image, p3 gap; the payload becomes p4
ISO_P1_START=64
ISO_P1_SIZE=12649932
ISO_P3_END=12660891
PAYLOAD_LABEL=WSPAYLOAD
PAYLOAD_PART=4
PAYLOAD_FILES=(rootfs.tar.zst install.sh selftest.sh packages.manifest SHA256SUMS)
MARGIN=$((512 * 1024 * 1024))
ALIGN=2048   # sectors (1 MiB)

SELF_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO="$(dirname "$SELF_DIR")"

DEVICE="" IMAGE="" FROM="$REPO/output" CACHE="$REPO/cache" SIZE=15000000000
MODE=full TARGET="" TARGET_KIND=""
STAGE="" GNUPGHOME_TMP="" SUMS_TMP=""

die() { echo "ERROR: $*" >&2; exit 1; }
info() { echo "== $*"; }

cleanup() {
  local rc=$?
  set +e
  [ -n "$GNUPGHOME_TMP" ] && rm -rf "$GNUPGHOME_TMP"
  [ -n "$STAGE" ] && rm -rf "$STAGE"
  [ -n "$SUMS_TMP" ] && rm -rf "$SUMS_TMP"
  if [ "$(id -u)" -eq 0 ] && [ -n "${SUDO_UID:-}" ] && [ -d "$CACHE" ]; then
    chown -R "$SUDO_UID:${SUDO_GID:-$SUDO_UID}" "$CACHE" 2>/dev/null
  fi
  [ "$rc" -ne 0 ] && echo "make-usb FAILED (exit $rc)." >&2
  exit "$rc"
}
trap cleanup EXIT
trap 'exit 130' INT TERM

usage() { sed -n '2,16p' "$0"; }

while [ $# -gt 0 ]; do
  case "$1" in
    --device) DEVICE="${2:-}"; shift 2 ;;
    --image) IMAGE="${2:-}"; shift 2 ;;
    --size) SIZE="${2:-}"; shift 2 ;;
    --from) FROM="${2:-}"; shift 2 ;;
    --cache) CACHE="${2:-}"; shift 2 ;;
    --update-payload) MODE=update; shift ;;
    --check) MODE=check; shift ;;
    -h|--help) usage; exit 0 ;;
    *) die "unknown option: $1 (see --help)" ;;
  esac
done

[ -n "$DEVICE" ] || [ -n "$IMAGE" ] || { usage >&2; die "give --device or --image"; }
[ -z "$DEVICE" ] || [ -z "$IMAGE" ] || die "give only one of --device and --image"
[[ "$SIZE" =~ ^[0-9]+$ ]] || die "--size must be a number of bytes"
if [ -n "$DEVICE" ]; then TARGET="$DEVICE"; TARGET_KIND=device; else TARGET="$IMAGE"; TARGET_KIND=image; fi

# ---------------------------------------------------------------- tools
need=(curl gpg sha256sum sfdisk mkfs.ext4 debugfs e2fsck dd lsblk findmnt cmp stat truncate awk sort od)
[ "$TARGET_KIND" = device ] && need+=(blockdev)
missing=()
for t in "${need[@]}"; do command -v "$t" >/dev/null || missing+=("$t"); done
if [ "${#missing[@]}" -gt 0 ]; then
  echo "Required tools: ${need[*]}" >&2
  die "missing tools: ${missing[*]} (packages: curl gnupg coreutils fdisk e2fsprogs util-linux)"
fi
[ -d "$CACHE" ] || mkdir -p "$CACHE"
CACHE="$(cd "$CACHE" && pwd)"

part_start_sector() { echo $(( (ISO_P3_END + 1 + ALIGN - 1) / ALIGN * ALIGN )); }

# ---------------------------------------------------------------- ISO download + verification
fetch_and_verify_iso() {
  info "Ubuntu $ISO_VERSION ISO: download and verification"
  ISO="$CACHE/$ISO_NAME"
  GNUPGHOME_TMP="$(mktemp -d "$CACHE/gnupg.XXXXXX")"; chmod 700 "$GNUPGHOME_TMP"
  SUMS_TMP="$(mktemp -d "$CACHE/sums.XXXXXX")"
  export GNUPGHOME="$GNUPGHOME_TMP"

  curl -fsSL --retry 3 -o "$SUMS_TMP/SHA256SUMS" "$ISO_URL_BASE/SHA256SUMS" || die "cannot download SHA256SUMS"
  curl -fsSL --retry 3 -o "$SUMS_TMP/SHA256SUMS.gpg" "$ISO_URL_BASE/SHA256SUMS.gpg" || die "cannot download SHA256SUMS.gpg"
  curl -fsSL --retry 3 -o "$SUMS_TMP/key.asc" "$KEY_URL" || die "cannot download the Ubuntu signing key"
  gpg --batch --quiet --import "$SUMS_TMP/key.asc" 2>/dev/null || die "key import failed"
  local fprs
  fprs="$(gpg --batch --with-colons --fingerprint 2>/dev/null | awk -F: '$1=="fpr"{print $10}')"
  grep -qx "$KEY_FPR" <<<"$fprs" \
    || die "the downloaded key does not have the pinned fingerprint"
  local status
  status="$(gpg --batch --status-fd 1 --verify "$SUMS_TMP/SHA256SUMS.gpg" "$SUMS_TMP/SHA256SUMS" 2>/dev/null)" \
    || die "SHA256SUMS signature is NOT valid"
  # VALIDSIG <fpr> ... <primary-key-fpr>: the last field is the primary key fingerprint
  local sigs
  sigs="$(grep -E "^\[GNUPG:\] VALIDSIG " <<<"$status" | awk '{print $3, $NF}')"
  grep -qE "(^| )$KEY_FPR( |$)" <<<"$sigs" \
    || die "SHA256SUMS is signed by an unexpected key"
  echo "SHA256SUMS signature OK (key $KEY_FPR)"

  local signed
  signed="$(awk -v n="*$ISO_NAME" '$2==n || $2==substr(n,2){print $1}' "$SUMS_TMP/SHA256SUMS")"
  [ -n "$signed" ] || die "$ISO_NAME is not listed in the signed SHA256SUMS any more: the pin in make-usb.sh is outdated"
  [ "$signed" = "$ISO_SHA256" ] || die "signed SHA256SUMS ($signed) differs from the pinned checksum ($ISO_SHA256)"

  if [ ! -f "$ISO" ] || [ "$(stat -c %s "$ISO")" -lt "$ISO_BYTES" ]; then
    echo "Downloading $ISO_NAME (resumable) ..."
    curl -fL -C - --retry 5 -o "$ISO" "$ISO_URL_BASE/$ISO_NAME" || die "ISO download failed"
  fi
  [ "$(stat -c %s "$ISO")" -eq "$ISO_BYTES" ] || die "ISO has the wrong size; delete $ISO and retry"
  echo "Checking the ISO checksum (always, before every use) ..."
  echo "$ISO_SHA256  $ISO" | sha256sum -c - >/dev/null || die "ISO checksum MISMATCH: delete $ISO and retry"
  echo "ISO checksum OK"
  unset GNUPGHOME
}

# ---------------------------------------------------------------- payload staging
stage_payload() {
  info "payload from $FROM"
  [ -d "$FROM" ] || die "payload directory not found: $FROM"
  local f extra
  for f in "${PAYLOAD_FILES[@]}"; do
    [ -f "$FROM/$f" ] && [ ! -L "$FROM/$f" ] || die "missing or not a regular file: $FROM/$f"
  done
  extra=""
  for f in "$FROM"/* "$FROM"/.[!.]*; do
    [ -e "$f" ] || [ -L "$f" ] || continue
    case " ${PAYLOAD_FILES[*]} " in *" $(basename "$f") "*) ;; *) extra+="$(basename "$f")"$'\n' ;; esac
  done
  extra="${extra%$'\n'}"
  [ -z "$extra" ] || echo "ignored (never copied): $(echo "$extra" | tr '\n' ' ')"
  STAGE="$(mktemp -d "$CACHE/stage.XXXXXX")"
  for f in "${PAYLOAD_FILES[@]}"; do cp --no-preserve=mode,ownership "$FROM/$f" "$STAGE/$f"; done
  chmod 0644 "$STAGE"/*; chmod 0755 "$STAGE/install.sh" "$STAGE/selftest.sh"
  # SHA256SUMS must cover exactly the four other files
  [ "$(awk '{print $2}' "$STAGE/SHA256SUMS" | sort | tr '\n' ' ')" = "install.sh packages.manifest rootfs.tar.zst selftest.sh " ] \
    || die "SHA256SUMS must list exactly install.sh packages.manifest rootfs.tar.zst selftest.sh"
  (cd "$STAGE" && sha256sum -c SHA256SUMS >/dev/null) || die "payload checksum mismatch in $FROM"
  PAYLOAD_BYTES="$(du -sb "$STAGE" | awk '{print $1}')"
  echo "payload checksums OK ($(( PAYLOAD_BYTES / 1024 / 1024 )) MiB)"
}

# ---------------------------------------------------------------- helpers on the target
target_bytes() {
  if [ "$TARGET_KIND" = device ]; then lsblk -bdno SIZE "$TARGET"; else stat -c %s "$TARGET"; fi
}

# debugfs on the payload filesystem (read-only unless -w given)
fs_spec() { echo "$TARGET?offset=$(( $(part_start_sector) * 512 ))"; }
fs_cat() { debugfs -R "cat /$1" "$(fs_spec)" 2>/dev/null; }
fs_ls() { debugfs -R "ls -p /" "$(fs_spec)" 2>/dev/null | awk -F/ 'NF>5 && $6!="." && $6!=".." {print $6}'; }

flush_target() {
  sync
  if [ "$TARGET_KIND" = device ]; then blockdev --flushbufs "$TARGET" || true; fi
}

# Read the ext4 label directly (superblock at +1024, magic at +0x38, label at +0x78)
fs_label() {
  local off=$(( $(part_start_sector) * 512 + 1024 )) magic
  magic="$(dd if="$TARGET" bs=1 skip=$((off + 56)) count=2 2>/dev/null | od -An -tx1 | tr -d ' \n')"
  [ "$magic" = 53ef ] || { echo ""; return; }
  dd if="$TARGET" bs=1 skip=$((off + 120)) count=16 2>/dev/null | tr -d '\0'
}

table_dump() { sfdisk -d "$TARGET" 2>/dev/null; }

check_layout() {
  local d n
  d="$(table_dump)" || die "cannot read the partition table of $TARGET"
  grep -q '^label: gpt' <<<"$d" || die "$TARGET has no GPT"
  n="$(grep -c "^${TARGET}p\?[0-9]* *:" <<<"$d" || true)"
  [ "$n" -eq 4 ] || die "expected 4 partitions (ISO, EFI, gap, $PAYLOAD_LABEL), found $n: not a stick made by this script"
  grep -qE "start= *$ISO_P1_START, size= *$ISO_P1_SIZE," <<<"$d" || die "partition 1 does not match the pinned ISO layout"
  grep -qE "start= *$(part_start_sector), .*name=\"$PAYLOAD_LABEL\"" <<<"$d" || die "partition $PAYLOAD_PART is not $PAYLOAD_LABEL at the expected place"
  [ "$(fs_label)" = "$PAYLOAD_LABEL" ] || die "the filesystem label of partition $PAYLOAD_PART is not $PAYLOAD_LABEL"
  # the ISO's volume descriptor must be the pinned ISO's
  local a b
  a="$(dd if="$TARGET" bs=2048 skip=16 count=1 2>/dev/null | sha256sum)"
  b="$(dd if="$ISO" bs=2048 skip=16 count=1 2>/dev/null | sha256sum)"
  [ "$a" = "$b" ] || die "the ISO on $TARGET is not Ubuntu $ISO_VERSION from this script"
  # backup GPT must be at the end
  grep -q "GPT PMBR size mismatch\|backup GPT table is not on the end" < <(sfdisk -l "$TARGET" 2>&1) \
    && die "the backup GPT is not at the end of $TARGET"
  echo "layout OK: ISO + EFI + gap + $PAYLOAD_LABEL, backup GPT at the end"
}

verify_payload() {
  info "verifying the payload by reading it back from $TARGET"
  flush_target
  local f sums_in_fs want got
  fs_cat SHA256SUMS > "$STAGE.sums" 2>/dev/null || true
  sums_in_fs="$(cat "$STAGE.sums" 2>/dev/null || true)"; rm -f "$STAGE.sums"
  [ -n "$sums_in_fs" ] || die "cannot read SHA256SUMS back from the stick"
  [ "$sums_in_fs" = "$(cat "$STAGE/SHA256SUMS")" ] || die "SHA256SUMS on the stick differs from the source"
  for f in "${PAYLOAD_FILES[@]}"; do
    got="$(fs_cat "$f" | sha256sum | awk '{print $1}')"
    want="$(sha256sum "$STAGE/$f" | awk '{print $1}')"
    [ "$got" = "$want" ] || die "$f on the stick does not match the source (read back $got)"
    echo "  ok  $f"
  done
  e2fsck -fn "$(fs_spec)" >/dev/null 2>&1 && echo "  ok  e2fsck" || echo "  note: e2fsck could not check via offset (skipped)"
}

verify_iso_region() {
  info "comparing the ISO region of $TARGET with the verified ISO"
  flush_target
  local bad
  # only the protective MBR sizes and the primary GPT (sectors 0..63) may differ
  bad="$(cmp -l -n "$ISO_BYTES" "$ISO" "$TARGET" | awk '{ if (int(($1-1)/512) >= 64) print }' | head -1 || true)"
  [ -z "$bad" ] || die "ISO data on $TARGET differs outside the partition table (first difference: $bad)"
  echo "ISO data identical apart from the partition table sectors"
}

# ---------------------------------------------------------------- device safety
dev_id() { lsblk -dno MAJ:MIN,SERIAL,SIZE,MODEL,TRAN,RM "$TARGET" | tr -s ' '; }

root_disks() {
  local src
  for m in / /boot /boot/efi /home /run/live/medium /cdrom; do
    src="$(findmnt -no SOURCE "$m" 2>/dev/null || true)"
    [ -n "$src" ] && [ -b "${src%%[*}" ] && lsblk -nso NAME,TYPE "${src%%[*}" 2>/dev/null | awk '$2=="disk"{print $1}'
  done | sed 's/^[^a-zA-Z0-9]*//' | sort -u
}

check_device_safe() {
  [[ "$TARGET" =~ ^/dev/[a-zA-Z0-9]+$ ]] || die "give a whole-disk path like /dev/sdb"
  [ -b "$TARGET" ] || die "$TARGET is not a block device"
  [ "$(lsblk -dno TYPE "$TARGET")" = disk ] || die "$TARGET is not a whole disk (a partition?)"
  local name tran rm
  name="$(basename "$TARGET")"
  tran="$(lsblk -dno TRAN "$TARGET" | tr -d ' ')"
  rm="$(cat "/sys/block/$name/removable" 2>/dev/null || echo 0)"
  [ "$tran" = usb ] || die "$TARGET is not a USB device (transport: '${tran:-none}')"
  [ "$rm" = 1 ] || die "$TARGET is not flagged removable by the kernel; refusing (internal and fixed disks are never touched)"
  local rdisks
  rdisks="$(root_disks)"
  if grep -qx "$name" <<<"$rdisks"; then die "$TARGET holds the running system"; fi
  [ -z "$(lsblk -nro MOUNTPOINTS "$TARGET" | tr -d '[:space:]')" ] || die "$TARGET or one of its partitions is mounted"
  if compgen -G "/sys/block/$name/holders/*" >/dev/null || compgen -G "/sys/block/$name/$name*/holders/*" >/dev/null; then
    die "$TARGET is in use by another device (dm/md/loop holders)"
  fi
  grep -q "^$TARGET" /proc/swaps 2>/dev/null && die "$TARGET is used as swap"
  [ "$(lsblk -dno SIZE -b "$TARGET")" -gt 0 ] || die "$TARGET reports no medium"
  return 0
}

confirm_device() {
  echo
  echo "Target stick:"
  lsblk -o NAME,SIZE,MODEL,SERIAL,TRAN,RM,FSTYPE,LABEL "$TARGET"
  echo
  [ "$MODE" = full ] && echo "EVERYTHING ON $TARGET WILL BE ERASED." || echo "The payload on $TARGET will be replaced."
  local answer
  read -rp "Type the full device path ($TARGET) to continue: " answer
  [ "$answer" = "$TARGET" ] || die "not confirmed"
}

# ---------------------------------------------------------------- build
write_payload_fs() {
  local start_b size_b
  start_b=$(( $(part_start_sector) * 512 ))
  size_b=$(( $(sfdisk -d "$TARGET" | awk -v t="$(part_start_sector)" -F'[=,]' '$0 ~ "start= *"t"," {gsub(/ /,"",$4); print $4*512}') ))
  [ "$size_b" -gt 0 ] || die "cannot read the size of partition $PAYLOAD_PART"
  [ "$PAYLOAD_BYTES" -lt $(( size_b - MARGIN / 4 )) ] || die "payload does not fit in $PAYLOAD_LABEL"
  info "creating the $PAYLOAD_LABEL ext4 filesystem"
  mkfs.ext4 -q -F -L "$PAYLOAD_LABEL" -m 0 -E "offset=$start_b,root_owner=0:0" -d "$STAGE" "$TARGET" "$(( size_b / 1024 ))k"
  # files were copied by the build user: make root the owner, as it would be on a stick written by root
  local f cmds=""
  for f in "${PAYLOAD_FILES[@]}"; do cmds+="sif /$f uid 0
sif /$f gid 0
"; done
  printf '%s' "$cmds" | debugfs -w -f - "$(fs_spec)" >/dev/null 2>&1 || die "could not set file ownership"
}

full_write() {
  local total ph
  if [ "$TARGET_KIND" = image ]; then total="$SIZE"; else total=$(target_bytes); fi
  [ "$total" -ge $(( ISO_BYTES + PAYLOAD_BYTES + MARGIN )) ] \
    || die "$TARGET is too small: need $(( (ISO_BYTES + PAYLOAD_BYTES + MARGIN) / 1000000 )) MB (ISO + payload + margin), has $(( total / 1000000 )) MB"

  if [ "$TARGET_KIND" = device ]; then
    [ "$(dev_id)" = "$DEV_ID_AT_CONFIRM" ] || die "the device changed since it was confirmed"
    check_device_safe
    echo "Writing the ISO to $TARGET ..."
    # old backup GPT at the end of the disk and stale signatures after the ISO must not survive
    dd if=/dev/zero of="$TARGET" bs=1M seek=$(( total / 1048576 - 2 )) count=2 conv=fsync 2>/dev/null || true
    dd if=/dev/zero of="$TARGET" bs=1M seek=$(( ISO_BYTES / 1048576 )) count=8 conv=fsync 2>/dev/null
    dd if="$ISO" of="$TARGET" bs=4M conv=fsync status=progress
  else
    [ ! -e "$TARGET" ] || die "$TARGET exists; remove it first"
    truncate -s "$total" "$TARGET"
    dd if="$ISO" of="$TARGET" bs=4M conv=notrunc status=none
  fi

  info "partition table: relocating the backup GPT, adding $PAYLOAD_LABEL"
  sfdisk --relocate gpt-bak-std "$TARGET" >/dev/null 2>&1 || die "could not relocate the backup GPT"
  echo "start=$(part_start_sector), type=0FC63DAF-8483-4772-8E79-3D69D8477DE4, name=$PAYLOAD_LABEL" \
    | sfdisk --append --no-reread --no-tell-kernel "$TARGET" >/dev/null 2>&1 || die "could not add the payload partition"
  write_payload_fs
  [ "$TARGET_KIND" = device ] && { blockdev --rereadpt "$TARGET" 2>/dev/null || true; command -v udevadm >/dev/null && udevadm settle || true; }
  ph=1; : "$ph"
}

update_write() {
  [ "$TARGET_KIND" = image ] || { [ "$(dev_id)" = "$DEV_ID_AT_CONFIRM" ] || die "the device changed since it was confirmed"; check_device_safe; }
  check_layout
  local found
  found="$(fs_ls)"
  if grep -q '^luks-header' <<<"$found"; then
    die "$PAYLOAD_LABEL contains a LUKS header backup ($(grep '^luks-header' <<<"$found" | tr '\n' ' ')). Move it to offline storage yourself, delete it from the stick, then run again. Nothing was changed."
  fi
  local unexpected
  unexpected="$(grep -vxF "$(printf '%s\n' "${PAYLOAD_FILES[@]}" lost+found)" <<<"$found" || true)"
  [ -z "$unexpected" ] || die "unexpected files on $PAYLOAD_LABEL: $(tr '\n' ' ' <<<"$unexpected"). Nothing was changed; remove them yourself if they are not needed."
  write_payload_fs
}

# ---------------------------------------------------------------- main
if [ "$TARGET_KIND" = device ]; then
  [ "$MODE" = check ] || [ "$(id -u)" -eq 0 ] || die "writing to a device needs root: sudo bash $0 --device $TARGET ..."
  check_device_safe
fi
[ "$MODE" = check ] && [ "$TARGET_KIND" = image ] && { [ -f "$TARGET" ] || die "no such image: $TARGET"; }
[ "$MODE" != update ] || [ "$TARGET_KIND" = device ] || [ -f "$TARGET" ] || die "no such image: $TARGET"

fetch_and_verify_iso
if [ "$MODE" = check ]; then
  # use the payload dir only if present: verify against the SHA256SUMS stored on the stick
  check_layout
  STAGE="$(mktemp -d "$CACHE/stage.XXXXXX")"
  for f in "${PAYLOAD_FILES[@]}"; do fs_cat "$f" > "$STAGE/$f" || die "cannot read $f"; done
  (cd "$STAGE" && sha256sum -c SHA256SUMS) || die "payload on the stick fails its own SHA256SUMS"
  verify_iso_region
  echo "stick OK"
  exit 0
fi
stage_payload
if [ "$TARGET_KIND" = device ]; then
  DEV_ID_AT_CONFIRM="$(dev_id)"
  confirm_device
fi
if [ "$MODE" = full ]; then full_write; else update_write; fi
verify_payload
check_layout
[ "$MODE" = full ] && verify_iso_region
flush_target
echo
echo "Done: $TARGET ($MODE). Boot it in UEFI mode; the payload is on the partition labelled $PAYLOAD_LABEL."
