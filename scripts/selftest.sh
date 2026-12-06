#!/bin/bash
# Runs inside the test VM, reports on the serial console, then powers off.
# Every line reopens the serial port, so a tty hangup cannot swallow the output.
say() { echo "$*" > /dev/ttyS0 2>/dev/null || true; }
fail=0
t() { local name="$1"; shift; if "$@" >/dev/null 2>&1; then say "SELFTEST: PASS $name"; else say "SELFTEST: FAIL $name"; fail=1; fi; }
wait_active() { for _ in $(seq 60); do systemctl is-active --quiet "$1" && return 0; sleep 2; done; return 1; }

sleep 5
t "root on btrfs @"      sh -c 'findmnt -no SOURCE / | grep -q "cryptroot\[/@\]"'
t "subvolume mounts"     sh -c 'mountpoint -q /home && mountpoint -q /var/log && mountpoint -q /var/lib/flatpak && mountpoint -q /.snapshots'
t "no snapd"             sh -c '! command -v snap'
t "zram swap"            sh -c 'swapon --show=NAME --noheadings | grep -q zram'
t "gdm active"           wait_active gdm.service
t "earlyoom active"      wait_active earlyoom.service
t "no systemd-oomd"      sh -c '! systemctl cat systemd-oomd.service'
# the avoid/prefer regexes contain spaces: they must reach earlyoom as single arguments
t "earlyoom args intact" sh -c 'tr "\0" "\n" < /proc/$(systemctl show -p MainPID --value earlyoom.service)/cmdline | grep -qxF "^(brave|chrome|chromium|firefox|code|teams-for-linux|electron|Web Content|Isolated Web Co)$"'
t "NetworkManager"       wait_active NetworkManager.service
t "pcscd socket"         wait_active pcscd.socket
t "flatpak timer"        wait_active firstboot-flatpak.timer
t "apt snapshot"         sh -c 'before=$(ls /.snapshots); /usr/local/sbin/workstation-snapshot test && after=$(ls /.snapshots); [ "$before" != "$after" ] && printf "%s\n" "$after" | grep -q -- "-test$"'
t "no failed units"      sh -c '[ -z "$(systemctl --failed --no-legend --plain --no-pager)" ]'

# Expected Secure Boot state comes from the test harness (SMBIOS type 11), not from the disk.
expect="$(grep -ao 'workstation-test-secureboot=[a-z]*' /sys/firmware/dmi/entries/11-*/raw 2>/dev/null | head -n 1 | sed 's/.*=//')"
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
