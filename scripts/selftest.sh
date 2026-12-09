#!/bin/bash
# Runs inside the test VM, reports on the serial console, then powers off.
# Every line reopens the serial port, so a tty hangup cannot swallow the output.
say() { echo "$*" > /dev/ttyS0 2>/dev/null || true; }
fail=0
t() { local name="$1"; shift; if "$@" >/dev/null 2>&1; then say "SELFTEST: PASS $name"; else say "SELFTEST: FAIL $name"; fail=1; fi; }
wait_active() { for _ in $(seq 60); do systemctl is-active --quiet "$1" && return 0; sleep 2; done; return 1; }

# Values from the test harness come through SMBIOS type 11 (workstation-test-<key>=<value>), never from the disk.
smb() { grep -ao "workstation-test-$1=[^[:cntrl:]]*" /sys/firmware/dmi/entries/11-*/raw 2>/dev/null | head -n 1 | sed 's/^[^=]*=//'; }

sleep 5
# Test action: roll the system back to a snapshot with the real workstation-rollback, then power off.
rb="$(smb rollback)"
if [ -n "$rb" ]; then
  if /usr/local/sbin/workstation-rollback "$rb" --yes-boot >/tmp/rollback.log 2>&1; then
    say "SELFTEST: PASS rollback to $rb"; say "SELFTEST-RESULT: PASS"
  else
    say "SELFTEST: FAIL rollback to $rb"; while read -r l; do say "SELFTEST:   $l"; done < /tmp/rollback.log; say "SELFTEST-RESULT: FAIL"
  fi
  sleep 2; systemctl poweroff; exit 0
fi

t "root on btrfs @"      sh -c 'findmnt -no SOURCE / | grep -q "cryptroot\[/@\]"'
t "subvolume mounts"     sh -c 'mountpoint -q /home && mountpoint -q /var/log && mountpoint -q /var/lib/flatpak && mountpoint -q /.snapshots'
t "default locale link"  sh -c '[ "$(readlink /etc/default/locale)" = ../locale.conf ] && grep -q "^LANG=en_US.UTF-8" /etc/default/locale'
t "localectl locale"     sh -c 'timeout 20 localectl status | grep -q "LANG=en_US.UTF-8"'
t "no snapd"             sh -c '! command -v snap'
t "zram swap"            sh -c 'swapon --show=NAME --noheadings | grep -q zram'
t "zram size = RAM"      sh -c 'z=$(zramctl --bytes --noheadings -o DISKSIZE /dev/zram0); m=$(( $(awk "/MemTotal/ {print \$2}" /proc/meminfo) * 1024 )); [ "$z" -ge $(( m * 9 / 10 )) ]'
t "zram sysctl"          sh -c '[ "$(sysctl -n vm.swappiness)" = 180 ] && [ "$(sysctl -n vm.page-cluster)" = 0 ]'
t "gdm active"           wait_active gdm.service
t "earlyoom active"      wait_active earlyoom.service
t "no systemd-oomd"      sh -c '! systemctl cat systemd-oomd.service'
# the avoid/prefer regexes contain spaces: they must reach earlyoom as single arguments
t "earlyoom args intact" sh -c 'tr "\0" "\n" < /proc/$(systemctl show -p MainPID --value earlyoom.service)/cmdline | grep -qxF "^(brave|chrome|chromium|firefox|code|teams-for-linux|electron|Web Content|Isolated Web Co)$"'
t "NetworkManager"       wait_active NetworkManager.service
t "pcscd socket"         wait_active pcscd.socket
t "flatpak timer"        wait_active firstboot-flatpak.timer
t "flatpak update timer" wait_active flatpak-update.timer
t "podman.socket global" sh -c 'systemctl --global is-enabled podman.socket'
t "user cgroup delegation" sh -c 'systemctl cat user@.service | grep -qx "Delegate=cpu cpuset io memory pids"'
t "apt snapshot"         sh -c 'before=$(ls /.snapshots); /usr/local/sbin/workstation-snapshot test && after=$(ls /.snapshots); [ "$before" != "$after" ] && printf "%s\n" "$after" | grep -q -- "-test$"'
t "no failed units"      sh -c '[ -z "$(systemctl --failed --no-legend --plain --no-pager)" ]'

# Reinstall tests: which version of the root is running, and is /boot the one the test expects?
ver="$(smb expect-version)"
[ -z "$ver" ] || t "root version marker is $ver" sh -c "[ \"\$(cat /etc/ws-test-version 2>/dev/null)\" = '$ver' ]"
bm="$(smb boot-manifest)"
[ -z "$bm" ] || t "/boot matches the expected manifest" sh -c "[ \"\$(cd /boot && find . -path ./lost+found -prune -o -path ./efi -prune -o -type f -print0 | LC_ALL=C sort -z | xargs -0 -r sha256sum | sha256sum | cut -d' ' -f1)\" = '$bm' ]"

# Expected Secure Boot state comes from the test harness (SMBIOS type 11), not from the disk.
expect="$(smb secureboot)"
sb_state="$(mokutil --sb-state 2>&1 || true)"
say "SELFTEST: secure boot expected=${expect:-missing} reported=$(printf '%s' "$sb_state" | tr '\n' ' ')"
sb_on()  { printf '%s' "$sb_state" | grep -q 'SecureBoot enabled'; }
sb_off() { printf '%s' "$sb_state" | grep -qE "SecureBoot disabled|doesn't support Secure Boot|not supported"; }
case "$expect" in
  on)  t "secure boot enabled"  sb_on ;;
  off) t "secure boot disabled" sb_off ;;
  *)   say "SELFTEST: FAIL no secure boot expectation in SMBIOS"; fail=1 ;;
esac

say "SELFTEST: failed units:"
systemctl --failed --no-legend --no-pager | while read -r line; do say "SELFTEST:   $line"; done
if [ "$fail" -eq 0 ]; then say "SELFTEST-RESULT: PASS"; else say "SELFTEST-RESULT: FAIL"; fi
sleep 2
systemctl poweroff
