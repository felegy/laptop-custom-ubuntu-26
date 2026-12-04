#!/bin/bash
# Runs inside the test VM, reports on the serial console, then powers off.
exec > /dev/ttyS0 2>&1
fail=0
t() { local name="$1"; shift; if "$@" >/dev/null 2>&1; then echo "SELFTEST: PASS $name"; else echo "SELFTEST: FAIL $name"; fail=1; fi; }
wait_active() { for _ in $(seq 60); do systemctl is-active --quiet "$1" && return 0; sleep 2; done; return 1; }

sleep 5
t "root on btrfs @"      sh -c 'findmnt -no SOURCE / | grep -q "cryptroot\[/@\]"'
t "subvolume mounts"     sh -c 'mountpoint -q /home && mountpoint -q /var/log && mountpoint -q /var/lib/flatpak && mountpoint -q /.snapshots'
t "no snapd"             sh -c '! command -v snap'
t "zram swap"            sh -c 'swapon --show=NAME --noheadings | grep -q zram'
t "gdm active"           wait_active gdm.service
t "NetworkManager"       wait_active NetworkManager.service
t "pcscd socket"         wait_active pcscd.socket
t "flatpak timer"        wait_active firstboot-flatpak.timer
t "apt snapshot"         sh -c '/usr/local/sbin/workstation-snapshot test && ls /.snapshots | grep -q -- -test'
echo "SELFTEST: secure boot: $(mokutil --sb-state 2>/dev/null || echo unknown)"
echo "SELFTEST: failed units:"; systemctl --failed --no-legend --no-pager
if [ "$fail" -eq 0 ]; then echo "SELFTEST-RESULT: PASS"; else echo "SELFTEST-RESULT: FAIL"; fi
sleep 2
systemctl poweroff
