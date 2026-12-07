#!/bin/bash
# Runs inside a privileged container of the workstation image (make test-reinstall).
# Everything happens on loop-mounted sparse files in /work (= output/); no real disk is touched.
# It installs v1, puts markers into every subvolume, then exercises install.sh --reinstall:
# dry-run, refusals, injected faults, --recover, a real reinstall, --undo.
# The images it leaves behind are booted afterwards by the Makefile (QEMU/OVMF); the parameters for
# those boots are written to /work/ri-params.env.
set -uo pipefail
cd /work || exit 1
export DM_DISABLE_UDEV="${DM_DISABLE_UDEV:-0}"
export LC_ALL=C

SIZE=28G
KEY=/work/ri-recovery.key
MP=/tmp/ri-top
L=""
FAILED=0

ok()  { echo "RI-TEST: PASS $*"; }
bad() { echo "RI-TEST: FAIL $*"; FAILED=1; }
check() { local n="$1"; shift; if "$@"; then ok "$n"; else bad "$n"; fi; }
note() { echo "RI-TEST: ---- $*"; }
die() { echo "RI-TEST: ABORT $*" >&2; exit 2; }

cleanup() {
  set +e
  mountpoint -q "$MP" && umount "$MP"
  [ -e /dev/mapper/cryptroot ] && cryptsetup close cryptroot
  [ -n "$L" ] && losetup -d "$L"
}
trap cleanup EXIT

attach() { # $1 = image
  L="$(losetup --find --show --partscan "$1")"; export L
  local _; for _ in $(seq 30); do [ -b "${L}p3" ] && return 0; partprobe "$L" 2>/dev/null; sleep 1; done
  die "partitions of $1 did not appear"
}
detach() { [ -n "$L" ] && losetup -d "$L"; L=""; }

recovery_key() { grep -oE '[cbdefghijklnrtuv]{8}(-[cbdefghijklnrtuv]{8}){7}' "$KEY" | head -n 1; }

open_top() { # $1 = ro | rw ; needs $L
  local o=() m="subvolid=5"
  [ "$1" = ro ] && { o=(--readonly); m="subvolid=5,ro,rescue=nologreplay"; }
  recovery_key | tr -d '\n' | cryptsetup open --key-file=- --disable-external-tokens "${o[@]}" "${L}p3" cryptroot || die "cannot open the LUKS container"
  mkdir -p "$MP"
  mount -o "$m" /dev/mapper/cryptroot "$MP" || die "cannot mount the btrfs top level"
}
close_top() { umount "$MP"; cryptsetup close cryptroot; }

# ---- fingerprints (taken without install.sh, from outside)
luks_state() { # needs $L, mapping closed
  { dd if="${L}p3" bs=1M count=16 status=none | sha256sum
    cryptsetup luksDump "${L}p3"
    blkid -o export "${L}p1" "${L}p2" "${L}p3" | grep -E '^(UUID|PARTUUID|LABEL|TYPE)='
    sfdisk -d "$L" | grep -v '^device:' | sed "s#$L#DISK#g"
  }
}
part_raw_hash() { { sha256sum < "${L}p1"; sha256sum < "${L}p2"; }; }
data_manifest() { # needs the top level mounted
  local v
  for v in @home @log @flatpak; do
    echo "== $v"
    (cd "$MP/$v" && find . -printf '%p %U:%G %m %y\n' | sort; find . -type f -print0 | sort -z | xargs -0 -r sha256sum)
  done
}
boot_manifest() { # content manifest of /boot (ext4) or the ESP; $1 = p1|p2
  local m; m="$(mktemp -d)"
  mount -o ro,noload "${L}${1}" "$m" 2>/dev/null || mount -o ro "${L}${1}" "$m"
  (cd "$m" && find . -path ./lost+found -prune -o -type f -print0 | sort -z | xargs -0 -r sha256sum)
  umount "$m"; rmdir "$m"
}
subvol_list() { btrfs subvolume list "$MP" | awk '{print $NF}' | sort; }
export MP
export -f subvol_list boot_manifest   # used inside 'bash -c' checks

fresh_copy() { # $1 = source image, $2 = copy
  rm -f "$2"; cp --sparse=always "$1" "$2"
}
run_install() { # $1 = loop device, rest = options; --test and the key are added
  local dev="$1"; shift
  bash ./install.sh --test --recovery-in "$KEY" --rootfs /work/rootfs.tar.zst "$@" "$dev"
}
reinstall() { run_install "$L" --reinstall --test-overlay /work/ri-overlay.tar.zst; }

# ================================================================ 0. inputs
[ -f /work/rootfs.tar.zst ] && [ -f /work/install.sh ] && [ -f /work/selftest.sh ] || die "run 'make rootfs' first (rootfs.tar.zst, install.sh, selftest.sh in output/)"
rm -f ri-*.img ri-params.env "$KEY" ri-overlay.tar.zst

# ================================================================ 1. fresh v1 install
note "1. fresh install (v1)"
truncate -s "$SIZE" ri-v1.img
L="$(losetup --find --show --partscan ri-v1.img)"
bash ./install.sh --test --rootfs /work/rootfs.tar.zst --recovery-out "$KEY" "$L" || die "fresh install failed"
detach
attach ri-v1.img

# ---- markers in every subvolume, and things the reinstall must carry
note "2. markers"
open_top rw
uid="$(awk -F: '$1=="tester"{print $3}' "$MP/@/etc/passwd")"; gid="$(awk -F: '$1=="tester"{print $4}' "$MP/@/etc/passwd")"
[ -n "$uid" ] || die "user tester not found in v1"
mkdir -p "$MP/@home/tester/docs"
echo "home marker" > "$MP/@home/tester/docs/marker-home"; chown -R "$uid:$gid" "$MP/@home/tester"; chmod 640 "$MP/@home/tester/docs/marker-home"
ln -s docs/marker-home "$MP/@home/tester/link-to-marker"
echo "log marker" > "$MP/@log/ws-marker-log"
mkdir -p "$MP/@flatpak/repo"; echo "flatpak marker" > "$MP/@flatpak/repo/ws-marker-flatpak"
echo v1 > "$MP/@/etc/ws-test-version"
echo 0123456789abcdef0123456789abcdef > "$MP/@/etc/machine-id"
mkdir -p "$MP/@/etc/NetworkManager/system-connections"
printf '[connection]\nid=ws-test\ntype=wifi\n[wifi-security]\npsk=not-a-real-secret\n' > "$MP/@/etc/NetworkManager/system-connections/ws-test.nmconnection"
chmod 600 "$MP/@/etc/NetworkManager/system-connections/ws-test.nmconnection"
echo "tester:Zm9v,YmFy,es256,+presence" > "$MP/@/etc/u2f_mappings"; chmod 644 "$MP/@/etc/u2f_mappings"
echo "fake host key" > "$MP/@/etc/ssh/ssh_host_ed25519_key"; chmod 600 "$MP/@/etc/ssh/ssh_host_ed25519_key"
# mimic "workstation-yubikey-setup was run": the marker line in the PAM file makes the reinstall re-apply it
sed -i '0,/^@include common-auth/s//auth sufficient pam_u2f.so authfile=\/etc\/u2f_mappings cue # workstation-yubikey\n@include common-auth/' "$MP/@/etc/pam.d/sudo"
grep -q '# workstation-yubikey$' "$MP/@/etc/pam.d/sudo" || die "could not plant the PAM marker"
# baseline facts of the account
grep '^tester:' "$MP/@/etc/passwd" > ri-v1.passwd
awk -F: '$1=="tester"{print $2}' "$MP/@/etc/shadow" > ri-v1.hash
awk -F: '{n=split($4,a,","); for(i=1;i<=n;i++) if(a[i]=="tester") print $1}' "$MP/@/etc/group" | sort > ri-v1.groups
grep '^tester:' "$MP/@/etc/subuid" > ri-v1.subuid || true
data_manifest > ri-v1.data
close_top
luks_state > ri-v1.luks
part_raw_hash > ri-v1.parts
boot_manifest p2 > ri-v1.bootm
boot_manifest p1 > ri-v1.espm
V1_BOOT_HASH="$(sha256sum < ri-v1.bootm | cut -d' ' -f1)"
detach

# ---- the "v2" rootfs: the same tarball plus a test overlay (marker + files under data paths)
ov="$(mktemp -d)"
mkdir -p "$ov/etc" "$ov/home" "$ov/var/log" "$ov/var/lib/flatpak"
echo v2 > "$ov/etc/ws-test-version"
echo "must stay inside @, never reach @home" > "$ov/home/ws-overlay-home"
echo "must stay inside @, never reach @log" > "$ov/var/log/ws-overlay-log"
echo "must stay inside @, never reach @flatpak" > "$ov/var/lib/flatpak/ws-overlay-flatpak"
chmod 755 "$ov" "$ov"/etc "$ov"/home "$ov"/var "$ov"/var/log "$ov"/var/lib "$ov"/var/lib/flatpak
tar --zstd -cf /work/ri-overlay.tar.zst --owner=0 --group=0 --numeric-owner -C "$ov" .
rm -rf "$ov"

# ================================================================ 3. negative tests (each on its own copy)
note "3a. dry-run is strictly read-only (whole-image hash)"
fresh_copy ri-v1.img ri-dry.img
before="$(sha256sum < ri-dry.img)"
attach ri-dry.img
run_install "$L" --reinstall --dry-run --test-overlay /work/ri-overlay.tar.zst > ri-dry.out 2>&1; rc=$?
detach
after="$(sha256sum < ri-dry.img)"
check "dry-run exits 0" [ "$rc" -eq 0 ]
check "dry-run: whole image sha256 identical" [ "$before" = "$after" ]
for w in "tester" "LUKS" "not carried" "Dry run finished"; do
  check "dry-run output mentions: $w" grep -qi "$w" ri-dry.out
done
check "dry-run prints no recovery key" bash -c "! grep -qE '[cbdefghijklnrtuv]{8}(-[cbdefghijklnrtuv]{8}){7}' ri-dry.out"
rm -f ri-dry.img

note "3b. wrong layout is refused"
fresh_copy ri-v1.img ri-layout.img
attach ri-layout.img
open_top rw; mv "$MP/@flatpak" "$MP/@flatpak-renamed"; close_top
subvols_before="$(open_top ro; subvol_list; close_top)"
reinstall > ri-layout.out 2>&1; rc=$?
check "layout mismatch: refused" [ "$rc" -ne 0 ]
check "layout mismatch: says why" grep -qi 'layout' ri-layout.out
subvols_after="$(open_top ro; subvol_list; close_top)"
check "layout mismatch: no subvolume created" [ "$subvols_before" = "$subvols_after" ]
detach; rm -f ri-layout.img

note "3c. too little free space is refused"
fresh_copy ri-v1.img ri-space.img
attach ri-space.img
open_top rw
avail="$(df -B1 --output=avail "$MP" | tail -n 1 | tr -d ' ')"
fallocate -l $(( avail - 300 * 1024 * 1024 )) "$MP/@home/ws-filler" || truncate -s $(( avail - 300 * 1024 * 1024 )) "$MP/@home/ws-filler"
sync; close_top
reinstall > ri-space.out 2>&1; rc=$?
check "low space: refused" [ "$rc" -ne 0 ]
check "low space: says why" grep -qi 'free space' ri-space.out
open_top ro
check "low space: no @.new, no snapshot" bash -c "! subvol_list | grep -qE '^(@.new|@snapshots/.*pre-reinstall)'"
close_top
detach; rm -f ri-space.img

note "3d. --test on a non-loop device is refused"
nonloop=""
for d in /dev/ram0 /dev/zram0 /dev/nbd0; do [ -b "$d" ] && nonloop="$d" && break; done
if [ -n "$nonloop" ]; then
  bash ./install.sh --test --reinstall --recovery-in "$KEY" --rootfs /work/rootfs.tar.zst "$nonloop" > ri-nonloop.out 2>&1; rc=$?
  check "non-loop device in --test: refused" [ "$rc" -ne 0 ]
  check "non-loop device in --test: says why" grep -q 'loop' ri-nonloop.out
else
  echo "RI-TEST: SKIPPED non-loop refusal (no non-loop block device in the container)"
fi
check "--test-overlay without --test is refused" bash -c "! bash ./install.sh --reinstall --test-overlay /work/ri-overlay.tar.zst /dev/null >/dev/null 2>&1"

# ---- injected faults
fault_case() { # $1 = fault point, $2 = image name; leaves the image attached to $L
  local f="$1" img="$2"
  fresh_copy ri-v1.img "$img"
  attach "$img"
  part_raw_hash > "$img.parts0"
  WS_TEST_FAULT="$f" reinstall > "$img.out" 2>&1; rc=$?
  check "fault $f: the run fails" [ "$rc" -ne 0 ]
  check "fault $f: it failed AT the injected fault, not earlier" grep -q "injected fault at $f" "$img.out"
}
assert_still_v1() { # $1 = label ; image attached, mapping closed
  open_top ro
  check "$1: @ is v1" [ "$(cat "$MP/@/etc/ws-test-version")" = v1 ]
  check "$1: no @.new / @.old / pre-reinstall snapshot left" bash -c "! subvol_list | grep -qE '^(@\.new|@\.old|@snapshots/.*pre-reinstall)'"
  check "$1: no state file left" bash -c "! ls $MP/@snapshots/*.state >/dev/null 2>&1"
  data_manifest > ri-now.data
  check "$1: @home/@log/@flatpak identical" cmp -s ri-v1.data ri-now.data
  close_top
  luks_state > ri-now.luks
  check "$1: LUKS header, UUIDs and partition table identical" cmp -s ri-v1.luks ri-now.luks
}

note "3e. fault in phase A (after-snapshot): /boot and ESP partitions untouched"
fault_case after-snapshot ri-f1.img
part_raw_hash > ri-now.parts
check "after-snapshot: /boot and ESP partition hashes identical" cmp -s ri-v1.parts ri-now.parts
assert_still_v1 "after-snapshot"
detach; rm -f ri-f1.img ri-f1.img.*

note "3f. fault in phase A (before-swap): the v1 image stays bootable"
fault_case before-swap ri-fault.img
part_raw_hash > ri-now.parts
check "before-swap: /boot and ESP partition hashes identical" cmp -s ri-v1.parts ri-now.parts
assert_still_v1 "before-swap"
detach

note "3g. fault inside the critical section (after-rename): automatic revert"
fault_case after-rename ri-f3.img
grep -qi 'reverted\|unchanged' ri-f3.img.out && ok "after-rename: reverted automatically" || bad "after-rename: no revert message"
assert_still_v1 "after-rename"
check "after-rename: /boot content identical" bash -c "[ \"\$(boot_manifest p2)\" = \"\$(cat ri-v1.bootm)\" ]"
detach; rm -f ri-f3.img ri-f3.img.*

note "3h. fault after /boot was replaced (after-boot-copy): revert restores /boot and the ESP"
fault_case after-boot-copy ri-f4.img
assert_still_v1 "after-boot-copy"
boot_manifest p2 > ri-now.bootm; boot_manifest p1 > ri-now.espm
check "after-boot-copy: /boot content identical to before" cmp -s ri-v1.bootm ri-now.bootm
check "after-boot-copy: ESP content identical to before" cmp -s ri-v1.espm ri-now.espm
detach; rm -f ri-f4.img ri-f4.img.*

note "3i. --recover after a failed automatic revert"
fresh_copy ri-v1.img ri-f5.img
attach ri-f5.img
WS_TEST_FAULT=after-boot-copy WS_TEST_NO_AUTOREVERT=1 reinstall > ri-f5.out 2>&1; rc=$?
check "recover case: the run fails and the revert is skipped" [ "$rc" -ne 0 ]
check "recover case: it failed at the injected fault" grep -q "injected fault at after-boot-copy" ri-f5.out
open_top ro
check "recover case: the interrupted state is really there (@.old exists)" bash -c "subvol_list | grep -qx '@.old'"
close_top
reinstall_out="$(run_install "$L" --reinstall --recover 2>&1)"; rc=$?
echo "$reinstall_out" > ri-f5.recover.out
check "--recover succeeds" [ "$rc" -eq 0 ]
assert_still_v1 "after --recover"
boot_manifest p2 > ri-now.bootm
check "after --recover: /boot content identical to before" cmp -s ri-v1.bootm ri-now.bootm
detach; rm -f ri-f5.img

# ================================================================ 4. the real reinstall (v1 -> v2)
note "4. real reinstall v1 -> v2"
fresh_copy ri-v1.img ri-main.img
attach ri-main.img
reinstall > ri-main.out 2>&1; rc=$?
check "reinstall succeeds" [ "$rc" -eq 0 ]
tail -n 5 ri-main.out
check "output never shows the recovery key" bash -c "! grep -qE '[cbdefghijklnrtuv]{8}(-[cbdefghijklnrtuv]{8}){7}' ri-main.out"
luks_state > ri-now.luks
check "LUKS header, UUIDs and partition table identical" cmp -s ri-v1.luks ri-now.luks
open_top ro
data_manifest > ri-now.data
check "@home/@log/@flatpak identical (manifest of paths, owners, modes, content)" cmp -s ri-v1.data ri-now.data
check "overlay files under /home, /var/log, /var/lib/flatpak did not reach the data subvolumes" bash -c "[ ! -e $MP/@home/ws-overlay-home ] && [ ! -e $MP/@log/ws-overlay-log ] && [ ! -e $MP/@flatpak/ws-overlay-flatpak ]"
check "v2 marker in the new @" [ "$(cat "$MP/@/etc/ws-test-version")" = v2 ]
check "no @.new / @.old left" bash -c "! subvol_list | grep -qE '^(@\.new|@\.old)\$'"
snap=""; for d in "$MP"/@snapshots/*-pre-reinstall; do [ -d "$d" ] && snap="${d##*/}"; done
check "pre-reinstall snapshot exists" [ -n "$snap" ]
check "snapshot name is <YYYYmmdd-HHMMSS>-pre-reinstall" bash -c "[[ '$snap' =~ ^[0-9]{8}-[0-9]{6}-pre-reinstall\$ ]]"
check "snapshot holds the v1 marker" [ "$(cat "$MP/@snapshots/$snap/etc/ws-test-version")" = v1 ]
check "snapshot is read-only" [ "$(btrfs property get -ts "$MP/@snapshots/$snap" ro)" = "ro=true" ]
pre="$MP/@snapshots/$snap/var/lib/workstation/pre-reinstall"
check "snapshot holds the /boot and ESP backups" bash -c "[ -s $pre/boot.tar.zst ] && [ -s $pre/esp.tar.zst ] && [ -s $pre/boot.sha256 ]"
check "'not carried over' report exists" [ -s "$pre/not-carried-over.txt" ]
check "undo marker in the state file" grep -q '^UNDO=available$' "$MP/@snapshots/$snap.state"
# the account
check "user: passwd entry identical (name, UID, GID, home, shell)" bash -c "[ \"\$(grep '^tester:' $MP/@/etc/passwd)\" = \"\$(cat ri-v1.passwd)\" ]"
check "user: password hash carried" bash -c "[ \"\$(awk -F: '\$1==\"tester\"{print \$2}' $MP/@/etc/shadow)\" = \"\$(cat ri-v1.hash)\" ]"
awk -F: '{n=split($4,a,","); for(i=1;i<=n;i++) if(a[i]=="tester") print $1}' "$MP/@/etc/group" | sort > ri-now.groups
check "user: supplementary groups identical" cmp -s ri-v1.groups ri-now.groups
check "user: subuid line identical" bash -c "[ \"\$(grep '^tester:' $MP/@/etc/subuid)\" = \"\$(cat ri-v1.subuid)\" ] || [ ! -s ri-v1.subuid ]"
# carry-over
check "carried: machine-id" [ "$(cat "$MP/@/etc/machine-id")" = 0123456789abcdef0123456789abcdef ]
check "carried: NetworkManager connection, mode 600" bash -c "[ \"\$(stat -c %a $MP/@/etc/NetworkManager/system-connections/ws-test.nmconnection)\" = 600 ]"
check "carried: u2f_mappings" bash -c "grep -q '^tester:Zm9v' $MP/@/etc/u2f_mappings"
check "carried: ssh host key, mode 600" bash -c "[ \"\$(stat -c %a $MP/@/etc/ssh/ssh_host_ed25519_key)\" = 600 ]"
check "yubikey PAM lines re-applied in sudo, polkit-1, gdm-password" bash -c "for f in sudo polkit-1 gdm-password; do grep -q '# workstation-yubikey\$' $MP/@/etc/pam.d/\$f || exit 1; done"
check "yubikey polkit drop-in re-applied" [ -f "$MP/@/etc/systemd/system/polkit-agent-helper@.service.d/u2f.conf" ]
check "no .orig file of the old release came back (the re-apply made its own from the new PAM files)" bash -c "! grep -rq 'workstation-yubikey' $MP/@/var/lib/workstation/yubikey/ 2>/dev/null"
check "the new root has no pre-reinstall backups inside" [ ! -e "$MP/@/var/lib/workstation/pre-reinstall" ]
check "the staged /boot is gone from the new root" bash -c "[ -z \"\$(ls -A $MP/@/boot)\" ]"
check "snapshot's boot backup manifest is the original /boot (hash matches)" bash -c "[ \"\$(sha256sum < $pre/boot.sha256 | cut -d' ' -f1)\" = \"$V1_BOOT_HASH\" ]"
close_top
V2_BOOT_HASH="$(boot_manifest p2 | sha256sum | cut -d' ' -f1)"
detach
# the boot test needs the snapshot name and both manifests
cp --sparse=always ri-main.img ri-rb.img
cat > ri-params.env <<EOF
SNAP=$snap
V1_BOOT_HASH=$V1_BOOT_HASH
V2_BOOT_HASH=$V2_BOOT_HASH
EOF

note "4b. --undo (own copy: v1 -> v2 -> undo)"
fresh_copy ri-main.img ri-undo.img
attach ri-undo.img
run_install "$L" --reinstall --undo > ri-undo.out 2>&1; rc=$?
check "undo succeeds" [ "$rc" -eq 0 ]
tail -n 3 ri-undo.out
open_top ro
check "undo: @ is v1 again" [ "$(cat "$MP/@/etc/ws-test-version")" = v1 ]
check "undo: the reinstalled root is kept as @broken-*" bash -c "subvol_list | grep -q '^@broken-'"
check "undo: pre-reinstall dir removed from the restored @" [ ! -e "$MP/@/var/lib/workstation/pre-reinstall" ]
data_manifest > ri-now.data
check "undo: data subvolumes unchanged" cmp -s ri-v1.data ri-now.data
check "undo: the state file no longer offers undo" bash -c "! grep -q '^UNDO=available\$' $MP/@snapshots/*.state"
close_top
boot_manifest p2 > ri-now.bootm; boot_manifest p1 > ri-now.espm
check "undo: /boot content equals the pre-reinstall tar manifest" cmp -s ri-v1.bootm ri-now.bootm
check "undo: ESP content equals the pre-reinstall tar manifest" cmp -s ri-v1.espm ri-now.espm
luks_state > ri-now.luks
check "undo: LUKS header identical" cmp -s ri-v1.luks ri-now.luks
run_install "$L" --reinstall --undo > ri-undo2.out 2>&1; rc=$?
check "a second undo is refused" [ "$rc" -ne 0 ]
detach

rm -f ri-now.* ri-v1.passwd ri-v1.hash ri-v1.groups ri-v1.subuid
if [ "$FAILED" -eq 0 ]; then echo "RI-TEST-RESULT: PASS"; else echo "RI-TEST-RESULT: FAIL"; exit 1; fi
