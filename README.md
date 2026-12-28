# Snap-free Ubuntu 26.04 GNOME workstation (ThinkPad X1 Carbon Gen 7)

A reproducible minimal base image (Dockerfile + [yip](https://github.com/mudler/yip)) with
LUKS2 + btrfs, and YubiKey 5 for disk unlock, login, sudo, GPG and SSH.

> **Status:** the image builds, and the installer runs and boots in QEMU (with and without
> Secure Boot) in CI, on a loop device. Hardware-specific parts are not verified yet: YubiKey/FIDO2
> unlock and login, the Hungarian keymap on the plymouth prompt, PAM/GDM/sudo/polkit with a
> YubiKey, and GPG/SSH. The interactive installer branch (serial prompts, hostname, user, passwords,
> YubiKey enrollment loops, header backup) is not run by CI, which uses `--test` mode. See [docs/INSTALL.md](docs/INSTALL.md) for the checklist.

Hungarian version: [docs/HUN/README.md](docs/HUN/README.md).

## Design decisions

| Topic | Choice |
|---|---|
| System | Mutable Ubuntu 26.04, no snapd |
| Disk | ESP 1 GiB, `/boot` 2 GiB ext4, LUKS2 → btrfs (`@ @home @log @flatpak @snapshots`) |
| LUKS | 2 × YubiKey FIDO2 (PIN + touch) + recovery key |
| Login / screen lock | YubiKey PIN + touch; password without a key |
| sudo / polkit | Touch; password without a key |
| Unplug | Screen lock |
| Keyring | Empty password; LUKS protects the disk |
| Apps | Flatpak (system-wide), CLI tools from Homebrew |
| Passwords | Bitwarden (Flatpak) for the desktop and the browsers, against a self-hosted vault (no vendor cloud); `gopass` stays for the command line |
| Containers | Rootless podman |
| Secure Boot | Disabled on the target machine and cannot be changed there; the signed shim/GRUB chain is installed anyway |
| Updates | Automatic, security only; btrfs snapshot before each apt run |
| Out of memory | `earlyoom` (kills at ≤ 5% free RAM and ≤ 10% free swap; zram swap alone leaves the desktop frozen for minutes); no `systemd-oomd`, no desktop notifications |

## Build (Linux + Docker)

```bash
make check            # shell syntax (shellcheck, if installed)
make check-packages   # check that every package name exists in 26.04
make image            # image + verify-rootfs
make rootfs           # output/: rootfs.tar.zst, SHA256SUMS, packages.manifest, install.sh, selftest.sh
make test             # install onto a virtual disk + QEMU boot (sudo, KVM recommended)
make test-secureboot  # run after make test
make test-reinstall   # reinstall / undo / fault injection + QEMU boots (sudo, long)
```

`make test` runs a privileged container with loop and device-mapper devices. It uses the same
`install.sh` as the real installation, in `--test` mode (no YubiKey).

Build host notes:
- Run `umask 022` before `make image` or `make rootfs`. The Dockerfile removes group/other write
  bits from the copied trees, and `verify-rootfs` fails if they come back, but a group-writable
  umask in the build shell still produces files that differ from the CI build.
- `rootfs.tar.zst` is about 1.6 GB. Keep it out of `/tmp` if `/tmp` is a small tmpfs.
- The CI artifact is the reference for the installable output; a local build is not byte-identical
  (timestamps, caches, logs and the initrd differ), but the configuration files and binaries are the same.

Reproducibility: the base image is pinned by digest in the `Makefile` (`BASE_IMAGE`). The yip version and
checksum are pinned in the `Dockerfile`. apt package versions depend on the build date (see
`output/packages.manifest`).

### Updating the base image

```bash
docker pull ubuntu:26.04
docker image inspect --format '{{index .RepoDigests 0}}' ubuntu:26.04
```

Put the printed `ubuntu@sha256:...` value into `BASE_IMAGE` in the `Makefile`, then run `make check-packages image`
and the CI workflow. Each CI run records the digest it used in `base-image-digest.txt` (artifact `metadata`).
A pinned base does not get updates by itself: update the digest on purpose, and test before you merge.

## CI

`.github/workflows/build-test.yml` runs the full pipeline on a GitHub-hosted runner. It is started
manually (`workflow_dispatch`). It runs `check`, `check-packages`, `image`, `rootfs`, `test` and
`test-secureboot`. Metadata is uploaded only when the run succeeds. The installable output is uploaded only when the
`upload_rootfs` input is set. `test.img` and `recovery.key` are never uploaded.

## Installation

Detailed step-by-step guide: [docs/INSTALL.md](docs/INSTALL.md).

Preparation:
- Set a **FIDO2 PIN** on both YubiKeys (`ykman fido access change-pin`; never run `fido reset`).
- Remove any disk you want to keep; the target is the internal NVMe.
- Update BIOS/firmware if possible (`fwupdmgr` can also be run later).

1. Copy `rootfs.tar.zst`, `install.sh`, `selftest.sh`, `packages.manifest` and `SHA256SUMS` from `output/` to a second USB stick formatted as **ext4 or exFAT**. Do not copy `test.img`, `recovery.key` or `test-install.sh`.
2. Boot the Ubuntu 26.04 Live USB (UEFI, F12). A network connection is optional.
3. Identify the target disk with `lsblk -o NAME,SIZE,MODEL,SERIAL`.
4. Run `sudo bash ./install.sh /dev/nvme0n1`.

The installer asks for the disk serial number as confirmation, then the hostname, the user name and the
password. It enrolls both YubiKeys, prints the recovery key and asks you to type it back. The
`luks-header-<host>.img` file is written to the USB stick: move it to offline storage together with the
recovery key, but not to the same place.

`dd`, `bmaptool` and manual partition resizing are not needed: the installer partitions the whole disk.

### One stick instead of two

`scripts/make-usb.sh` builds one 16 GB stick: the verified, unmodified Ubuntu 26.04.1 Live ISO plus an ext4 partition `WSPAYLOAD`
with the installer files (`make usb-image` builds the same layout as a disk image for testing, without root):

```bash
sudo bash scripts/make-usb.sh --device /dev/sdX                    # erases the stick; payload from output/ or --from DIR
sudo bash scripts/make-usb.sh --update-payload --device /dev/sdX   # replace only the payload
```

Boot the stick (UEFI, F12), choose **Try Ubuntu**, mount `WSPAYLOAD` and run `install.sh` from there. Details, safety checks, test status and
what is not verified on real hardware: [docs/INSTALL.md](docs/INSTALL.md#one-stick-method-single-16-gb-stick).

### Migrating your home to a new machine

`workstation-migrate-home` pulls your home from a read-only btrfs snapshot on the old machine over SSH (rsync, dry run by default, nothing deleted, overwritten files backed up).
Procedure, exclude list and what is not in the home: [docs/MIGRATION.md](docs/MIGRATION.md). Test: `make test-migrate`.

### Reinstall, keeping your data

`install.sh --reinstall` replaces only the root subvolume (`@`); the LUKS keys, partition table, `@home`, `@flatpak`, `@log` and `@snapshots` stay.
Always start with `--dry-run` (writes nothing). The real run asks you to type the device path and the user name, takes a `…-pre-reinstall` snapshot with `/boot` and ESP backups first,
reverts itself on failure (`--recover` if that fails), and `--undo` goes back after a finished but bad reinstall. Details, first-boot checklist, cleanup and test status:
[docs/INSTALL.md](docs/INSTALL.md#10-reinstall-keeping-your-data-installsh---reinstall).

```bash
sudo bash ./install.sh --reinstall --dry-run /dev/nvme0n1
sudo bash ./install.sh --reinstall /dev/nvme0n1
```

## First boot

1. LUKS: FIDO2 PIN, then touch. Without a key, after about 10 seconds (⚠️ not tested in CI) a password prompt appears: enter the recovery key.
   The recovery key contains dashes. Check the keyboard layout of the boot prompt: the Hungarian layout is the target.
   The dash is on a different key in the US and the Hungarian layout, so type it with the layout the prompt uses.
2. Log in with the password and set up Wi-Fi. Flatpak apps install within a few minutes (⚠️ not tested in CI):
   `journalctl -u firstboot-flatpak -f`
3. `sudo workstation-yubikey-setup` (keep a `sudo -i` shell open while you do this).
4. `PGP_KEY_URL=<URL of your public OpenPGP key> workstation-gpg-setup`, then log out and back in.
5. To switch YubiKeys for GPG: `yk-switch`.

### Checklist before you store data on the machine

- [ ] Boot with both YubiKeys and with the recovery key
- [ ] Login with PIN and with password; sudo with and without the key; `pkexec true`; lock on unplug
- [ ] The keyring does not ask for a password (Brave, VS Code)
- [ ] `gpg --card-status` and `ssh-add -L` (a `cardno:` key, the OpenPGP auth key) with both keys
- [ ] Sound, microphone, Wi-Fi, Bluetooth, suspend/resume
- [ ] `sudo workstation-snapshot manual` and a `workstation-rollback` test
- [ ] No `snap`; `swapon --show` shows zram; `systemctl is-active earlyoom` prints `active`

## VS Code (Flatpak)

Run the integrated terminal on the host (`settings.json`):

```json
"terminal.integrated.profiles.linux": {
  "host zsh": { "path": "/usr/bin/flatpak-spawn", "args": ["--host", "--env=TERM=xterm-256color", "zsh", "-l"] }
},
"terminal.integrated.defaultProfile.linux": "host zsh"
```

The project does not configure git commit signing. From Flatpak, the host gpg is available through the
`flatpak-spawn --host gpg` wrapper.

## Bitwarden (Flatpak)

The image ships the `com.bitwarden.desktop` Flatpak and its polkit policy (`com.bitwarden.Bitwarden.unlock`, which a
Flatpak cannot install on the host). The vault is on a self-hosted server: no server address, account or extension
is preset in the image.

1. Set the **self-hosted server URL before you log in**, in the app and in every browser extension. Otherwise the
   client talks to the vendor cloud.
2. Brave: install the extension from the Chrome Web Store. Ungoogled Chromium has no built-in store support: install
   it through [chromium-web-store](https://github.com/NeverDecaf/chromium-web-store). Its updates are semi-automatic,
   so check its badge.
3. Register **both** YubiKeys as FIDO2 two-step login. Keep the recovery code and the master password offline too,
   not only in the vault.
4. Extension: PIN unlock, with the master password required after a browser restart.
5. Turn off password saving in the browsers.

The extensions talk to the server by themselves, without the desktop app. The browsers get no
`--talk-name=org.freedesktop.Flatpak` (it would let them run any host command) and no native messaging wrapper,
so the extension unlocks with its PIN or the master password, not with the YubiKey through the desktop app.

**System unlock in the app is optional.** The policy alone enables nothing: you turn it on in the app. With this
project's PAM setup polkit asks for a **touch only, without a PIN**, so anyone at your unlocked session with the key
plugged in could open the vault. Decide whether that is acceptable before you enable it.

**Machines installed before this change:** `firstboot-flatpak` does not run again, so install by hand (from a
checkout of this repository):

```bash
sudo flatpak install --system flathub com.bitwarden.desktop
sudo install -o root -g root -m 0644 \
  overlay/usr/share/workstation/polkit/com.bitwarden.Bitwarden.policy \
  /usr/share/polkit-1/actions/com.bitwarden.Bitwarden.policy
```

Hardware checks: [docs/INSTALL.md](docs/INSTALL.md#81-bitwarden-not-verified-) (not verified yet).

## Recovery

**PAM error:** log in on a TTY (Ctrl+Alt+F3) with the password, then run `sudo workstation-yubikey-setup --disable`.

**Cannot log in / sudo does not work:** boot the Live USB, then:
```bash
sudo cryptsetup open /dev/nvme0n1p3 cryptroot        # recovery key
sudo mount -o subvol=@ /dev/mapper/cryptroot /mnt
sudo sed -i '/# workstation-yubikey$/d' /mnt/etc/pam.d/{sudo,sudo-i,gdm-password,polkit-1}
```
(Leave out any file that does not exist.)

**Broken update:** `ls /.snapshots`, then `sudo workstation-rollback <name>`, then reboot. For a `pre-reinstall` snapshot the rollback also offers to restore `/boot` and the ESP.
`/boot` is not part of the snapshot: if needed, select an older kernel in the GRUB menu.

**Lost YubiKey:** remove its LUKS enrollment (`sudo systemd-cryptenroll /dev/nvme0n1p3` lists the slots;
wipe the lost key's slot with `--wipe-slot=N`). Enroll a replacement key with:

```bash
sudo systemd-cryptenroll /dev/nvme0n1p3 --fido2-device=auto --fido2-with-client-pin=yes --fido2-with-user-presence=yes
```

Then run `sudo workstation-yubikey-setup` to rewrite the PAM mapping for the keys you have. ⚠️ Not tested.

## Known limits

- Unencrypted `/boot`, no Secure Boot: data on a stolen, powered-off machine is protected, but nothing
  protects the boot chain against undetected modification.
- No hibernation (zram only).
- The FIDO2 PIN counter is shared between LUKS and login; 8 wrong attempts lock it.
