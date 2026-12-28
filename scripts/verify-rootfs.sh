#!/bin/bash
# Runs as the last step of the image build.
set -uo pipefail
fail=0
ok()  { echo "  ok    $1"; }
bad() { echo "  FAIL  $1"; fail=1; }
check() { local name="$1"; shift; if "$@" >/dev/null 2>&1; then ok "$name"; else bad "$name"; fi; }

installed() { [ "$(dpkg-query -W -f='${db:Status-Status}' "$1" 2>/dev/null)" = installed ]; }

if installed snapd; then bad "snapd is installed"; else ok "no snapd"; fi
if installed gnome-software; then bad "gnome-software is installed (flatpak-update.timer updates the Flatpaks)"; else ok "no gnome-software"; fi
for pkg in ghostty catatonit aardvark-dns zlib1g-dev libbrotli-dev; do
  installed "$pkg" && ok "package: $pkg" || bad "package missing: $pkg"
done
if installed systemd-oomd; then bad "systemd-oomd is installed (earlyoom is the only OOM daemon)"; else ok "no systemd-oomd"; fi

while read -r pkg; do
  installed "$pkg" || bad "package missing: $pkg"
done < <(grep -hvE '^\s*(#|$)' /usr/share/workstation/packages/*.list)

check "nosnap pin"           grep -q 'Pin-Priority: -10' /etc/apt/preferences.d/nosnap.pref
check "signed shim"          test -n "$(ls /usr/lib/shim/*.signed* 2>/dev/null)"
check "signed grub"          test -n "$(ls /usr/lib/grub/x86_64-efi-signed/* 2>/dev/null)"
check "update-grub restored" test ! -L /usr/sbin/update-grub
check "no ubuntu user"       sh -c '! id ubuntu'
check "root locked"          sh -c 'passwd -S root | grep -q " L "'
check "/etc is 0755"         sh -c '[ "$(stat -c %a /etc)" = 755 ]'
check "no group/world write" sh -c '! find /etc /usr/local -xdev \( -type f -o -type d \) -perm /022 | grep -q .'
check "zram config"          test -f /etc/systemd/zram-generator.conf
check "zram size = ram"      grep -qE '^zram-size = ram$' /etc/systemd/zram-generator.conf
check "zram sysctl"          sh -c "grep -qE '^vm.swappiness = 180$' /etc/sysctl.d/99-zram.conf && grep -qE '^vm.page-cluster = 0$' /etc/sysctl.d/99-zram.conf"
check "flatpak timer"        test -L /etc/systemd/system/timers.target.wants/firstboot-flatpak.timer
check "bitwarden in flatpak list" grep -qx 'com.bitwarden.desktop' /etc/workstation/flatpaks.list
check "bitwarden polkit action" grep -q 'com.bitwarden.Bitwarden.unlock' /usr/share/polkit-1/actions/com.bitwarden.Bitwarden.policy
check "bitwarden policy mode"   sh -c '[ "$(stat -c "%a %U:%G" /usr/share/polkit-1/actions/com.bitwarden.Bitwarden.policy)" = "644 root:root" ]'
check "flatpak update timer" test -L /etc/systemd/system/timers.target.wants/flatpak-update.timer
check "flatpak update gate"  grep -qx 'ConditionPathExists=/var/lib/workstation/flatpak.done' /etc/systemd/system/flatpak-update.service
check "cgroup delegation"    grep -qx 'Delegate=cpu cpuset io memory pids' /etc/systemd/system/user@.service.d/delegate.conf
check "podman.socket global" test -L /etc/systemd/user/sockets.target.wants/podman.socket
check "DOCKER_HOST"          grep -qx 'DOCKER_HOST=unix://${XDG_RUNTIME_DIR}/podman/podman.sock' /etc/environment.d/50-podman-docker.conf
check "zsh profile.d loader" grep -q 'for i in \$HOME/.profile.d/\*.sh' /etc/zsh/zprofile
check "gpg-setup brew drop-ins" sh -c "grep -q 'gpg-agent.service.d/brew.conf' /usr/local/bin/workstation-gpg-setup && grep -q 'dirmngr.service.d/brew.conf' /usr/local/bin/workstation-gpg-setup && ! grep -q 'gpg-agent-brew.service\$' /usr/local/bin/workstation-gpg-setup"
check "gpg-setup masks ssh agents" grep -q 'mask gcr-ssh-agent.socket gcr-ssh-agent.service ssh-agent.socket' /usr/local/bin/workstation-gpg-setup
check "gpg-setup finds ~/Brewfile" grep -q 'BREWFILE="\$HOME/Brewfile"' /usr/local/bin/workstation-gpg-setup
check "earlyoom enabled"     test -L /etc/systemd/system/multi-user.target.wants/earlyoom.service
check "earlyoom thresholds"  grep -qE '^EARLYOOM_ARGS=.* -m 5 -s 10 ' /etc/default/earlyoom
check "earlyoom no -n"       sh -c '! grep -E "^EARLYOOM_ARGS=" /etc/default/earlyoom | grep -qE " -n( |\"|$)"'
check "hu console keymap"    sh -c "zcat /etc/console-setup/cached_UTF-8_del.kmap.gz | grep -qE '^keycode +12 = \\+?U\\+00fc'"
check "locale.conf"          grep -qx 'LANG=en_US.UTF-8' /etc/locale.conf
check "default/locale link"  sh -c '[ "$(readlink /etc/default/locale)" = ../locale.conf ] && grep -qx "LANG=en_US.UTF-8" /etc/default/locale'

found=0
for initrd in /boot/initrd.img-*; do
  [ -f "$initrd" ] || continue
  found=1
  list="$(lsinitrd "$initrd")"
  for pattern in 'libfido2\.so' 'libcryptsetup-token-systemd-fido2' 'systemd-cryptsetup' 'btrfs' 'nvme'; do
    if grep -q -- "$pattern" <<<"$list"; then ok "initrd: $pattern"; else bad "initrd lacks: $pattern"; fi
  done
  # Hungarian layout: keycode 12 (US '-') is u-diaeresis. The keymap is the console-setup cache
  # (cached_UTF-8_del.kmap) or, when setupcon judges the cache stale (equal mtimes after an image
  # export or a tar extract), a freshly generated etc/console-setup/tmpkbd.*: both are the same keymap.
  hu=0
  while read -r kf; do
    kmap="$(lsinitrd -f "$kf" "$initrd")"
    if grep -qE '^keycode +12 = \+?U\+00fc' <<<"$kmap"; then hu=1; break; fi
  done < <(grep -oE 'etc/console-setup/(cached_UTF-8_del\.kmap|tmpkbd\.[A-Za-z0-9]+)' <<<"$list")
  if [ "$hu" -eq 1 ]; then
    ok "initrd: hu console keymap"
  else
    bad "initrd console keymap is not hu (LUKS prompt layout)"
  fi
done
[ "$found" -eq 1 ] || bad "no initrd in /boot"

[ "$fail" -eq 0 ] && echo "rootfs verification passed" || echo "rootfs verification FAILED"
exit "$fail"
