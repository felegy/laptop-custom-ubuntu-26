#!/bin/bash
# Runs inside a privileged container of the workstation image:
# installs onto a sparse file through the same install.sh used on real hardware.
set -euo pipefail
cd /work
export DM_DISABLE_UDEV="${DM_DISABLE_UDEV:-0}"
loop=""
cleanup() { [ -n "$loop" ] && losetup -d "$loop" || true; }
trap cleanup EXIT

rm -f test.img recovery.key
truncate -s 28G test.img
loop="$(losetup --find --show --partscan test.img)"
bash ./install.sh --test --rootfs /work/rootfs.tar.zst --recovery-out /work/recovery.key "$loop"
