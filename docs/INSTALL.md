# Step-by-step installation (ThinkPad X1 Carbon Gen 7)

> **Status:** the installer (`install.sh`) and the first boot are tested in CI in QEMU (`make test`,
> `make test-secureboot`) on a loop device. They have **not** been run on the real laptop yet.
> The interactive installer branch (serial prompts, hostname, user, passwords, YubiKey loops, header backup)
> is not run by CI, which uses `--test` mode. Items marked ⚠️ are not verified.

Hungarian version: [HUN/TELEPITES.md](HUN/TELEPITES.md).

The installer **erases the whole target disk**. There is no `dd`-able image: `install.sh`, run from a
Live USB, partitions the disk, encrypts it and extracts `rootfs.tar.zst`.

## What you need

- 2 × YubiKey 5 (FIDO2), both with a FIDO2 PIN set
- **One-stick method:** one USB stick of 16 GB or more (see the next section), **or two-stick method:**
  - 1 USB stick for the Ubuntu 26.04 Desktop Live system (at least 8 GB)
  - 1 second USB stick formatted as **ext4 or exFAT** for the installer files (at least 4 GB)
- Paper and a pen for the recovery key, and offline storage for the LUKS header backup
- Network (Wi-Fi or USB-C Ethernet) is useful, but not required for the installation

## One-stick method (single 16 GB stick)

`scripts/make-usb.sh` builds **one** stick: the unmodified, signature-verified Ubuntu 26.04.1 desktop Live
ISO plus an ext4 partition labelled `WSPAYLOAD` that holds the installer files. The two-stick method
below stays available and is documented in the sections that follow.

> ⚠️ The script is tested on disk images and in QEMU (see "What was tested"). A real `--device` write and a
> boot on the laptop have **not** been verified yet.

### Building the stick (on another Linux computer)

1. Make or download the payload (`make rootfs`, or the `ubuntu-workstation-rootfs` CI artifact). The script reads
   `output/` by default, or `--from DIR`. It copies exactly `rootfs.tar.zst install.sh selftest.sh packages.manifest SHA256SUMS`
   and nothing else (never `test.img`, `recovery.key`, `test-install.sh`). A downloaded artifact is treated as data: it is
   checked with `sha256sum` and never executed.
2. Tools on the build computer: `curl gpg sha256sum sfdisk mkfs.ext4 debugfs e2fsck dd lsblk findmnt blockdev cmp`
   (packages `curl gnupg fdisk e2fsprogs util-linux`). The script lists missing tools before it does anything.
3. Find the stick: `lsblk -o NAME,SIZE,MODEL,SERIAL,TRAN,RM`. It must be a **whole USB disk** (for example `/dev/sdb`, not `/dev/sdb1`).
4. Write it (this **erases the stick**; root is needed only for this step):
   ```bash
   sudo bash scripts/make-usb.sh --device /dev/sdX
   ```
   The script downloads `ubuntu-26.04.1-desktop-amd64.iso` (cached in `cache/`, git-ignored, resumable), verifies the
   `SHA256SUMS.gpg` signature against the pinned Ubuntu CD Image signing key
   (`8439 38DF 228D 22F7 B374 2BC0 D94A A3F0 EFE2 1092`), then the ISO checksum against both the signed list and the value pinned in
   the script. Any mismatch stops it; there is no option to skip the check. It then shows the stick (model, serial, size, partitions)
   and asks you to type the full device path. There is no `--yes` flag.
   It refuses: partitions, non-USB or non-removable disks, the disk of the running system, anything mounted or in use, and a stick that is too small
   (ISO + payload + 512 MiB margin). After writing it reads everything back from the stick and checks the ISO data, the partition table and
   the payload checksums.
5. To test without a stick: `scripts/make-usb.sh --image cache/usb.img` (no root; same layout, default 15 GB sparse file) or `make usb-image`.
6. Check an existing stick or image at any time: `sudo bash scripts/make-usb.sh --check --device /dev/sdX` (or `--check --image FILE`).

### Replacing only the payload

After a new `make rootfs`:

```bash
sudo bash scripts/make-usb.sh --update-payload --device /dev/sdX
```

This works only on a stick made by this script (4 partitions, partition 4 labelled `WSPAYLOAD`, the pinned ISO). It never deletes a
`luks-header-*.img` silently: if one is on the stick, it stops and tells you to move it first. It also stops on any unknown file.

### Layout and partition table

The ISO is a hybrid image with its own GPT: partition 1 (ISO9660), 2 (EFI image), 3 (a 300 KiB gap). Written to a larger stick, its
backup GPT is not at the end of the disk, so the script relocates it (`sfdisk --relocate gpt-bak-std`) and appends partition 4
(`WSPAYLOAD`, ext4, 1 MiB aligned, up to the end of the stick). Only the protective-MBR size fields and the GPT sectors change; the ISO
data and the boot code are byte-identical (checked by the script after writing).

### Using the stick

1. Boot the stick on the laptop (UEFI, **F12**). Ubuntu's boot menu starts the live system. If the Ubuntu installer window opens, close it
   and choose **Try Ubuntu**. **Do not install.**
2. Set the keyboard to Hungarian and open a terminal (see section 3 below).
3. Mount the payload partition and run the installer from it (every tool `install.sh` needs is in the desktop ISO's package manifests:
   `cryptsetup`, `btrfs-progs`, `dosfstools`, `zstd`, `fdisk`, `util-linux`, `e2fsprogs`, `tar`):
   ```bash
   findmnt -no TARGET -S LABEL=WSPAYLOAD || { sudo mkdir -p /mnt/ws && sudo mount -o rw /dev/disk/by-label/WSPAYLOAD /mnt/ws; }
   cd "$(findmnt -no TARGET -S LABEL=WSPAYLOAD)"        # /media/ubuntu/WSPAYLOAD if the desktop mounted it, else /mnt/ws
   sha256sum -c SHA256SUMS
   lsblk -o NAME,SIZE,MODEL,SERIAL,TRAN                 # find the target NVMe; the stick has TRAN=usb
   sudo bash ./install.sh /dev/nvme0n1
   ```
   The installer cannot select the stick by accident: it refuses disks that are mounted (the stick is), and it refuses disks
   smaller than 20 GiB (a 16 GB stick is). A larger stick is still protected by the "in use" check and by the serial confirmation.
4. Continue with the prompts in section 5. The LUKS header backup is written **next to `install.sh`**, i.e. onto the `WSPAYLOAD` partition.
5. After the installation, in the same Live session: copy `luks-header-<host>.img` to offline storage (not where the recovery key is),
   then delete it from the stick (`sudo rm`). Flash memory cannot be erased reliably by deleting a file: treat the stick as sensitive until
   it is rewritten completely with `make-usb.sh --device`.

### What was tested

Automated (on a disk image, no root): the signature and checksum verification, the table relocation, ISO data identical apart from the table,
payload read-back, `--update-payload`, refusals (tampered payload, missing file, LUKS header present, wrong image, wrong pins), and a QEMU/OVMF
boot of the image as a USB drive with and without Secure Boot, twice each (`make test-usb`, `make test-usb-secureboot`). Each boot ran 8 minutes: the firmware started the
stick, GRUB and the kernel ran and the Ubuntu boot splash was showing (screenshots in `cache/shots`); the partition table was identical before and after every boot, and
`make-usb.sh --check` passed afterwards. Without KVM the live desktop is **not** reached in that time, so the tests do not show the desktop or a mounted `WSPAYLOAD`.
Not verified: writing to a real stick (`--device`, including all device refusals, which need a real USB disk), booting a real stick on the laptop,
mounting `WSPAYLOAD` and running `install.sh` inside the live session, and whether the live session leaves the partition table alone on real hardware
(in QEMU the table was compared before and after each boot).

## 1. Preparation on another computer

### 1.1 FIDO2 PIN on the YubiKeys

On each key, one at a time (`ykman` is in the `yubikey-manager` package):

```bash
ykman fido info                  # "PIN is set" or "PIN is not set"
ykman fido access change-pin     # sets the PIN if there is none; changes it if there is one
```

- **Never run `ykman fido reset`**: it deletes all FIDO2 credentials on the key.
- After **8 wrong attempts** the PIN is locked. The counter is shared by disk unlock and login.
- Choose a PIN you can type easily at the boot prompt. Use letters and digits only.

### 1.2 Installer files on the second USB stick (two-stick method only)

After a fresh `make rootfs`, or after downloading the `ubuntu-workstation-rootfs` artifact from the
GitHub workflow, copy **only these files** from the `output/` directory:

```
rootfs.tar.zst   install.sh   selftest.sh   packages.manifest   SHA256SUMS
```

Do **not** copy `test.img` or `recovery.key` to the stick: they are only for testing.

Check the files on the stick:

```bash
cd /media/$USER/<PENDRIVE>
sha256sum -c SHA256SUMS          # every line must say OK
```

### 1.3 Ubuntu 26.04 Live USB (two-stick method only)

Download the Ubuntu 26.04 Desktop ISO, verify its checksum, and write it to the first USB stick with a
tool such as Startup Disk Creator or `dd`. This applies to the Ubuntu ISO, not to our image.

## 2. Preparing the laptop

1. **Update the firmware** if the old system is still running: `fwupdmgr refresh && fwupdmgr update`. You can also do this later.
2. **Remove any disk you want to keep.** The target is the internal NVMe.
3. **BIOS (F1 at the Lenovo logo):**
   - Set UEFI boot (disable CSM/Legacy, if the option exists).
   - Leave Secure Boot as it is. The system boots without Secure Boot; the signed shim/GRUB chain is installed anyway.

## 3. Booting the Live USB

1. Insert the Live USB, power on the laptop, press **F12** at the Lenovo logo, and choose the USB stick (**UEFI**).
2. Choose "Try Ubuntu". **Do not install.**
3. **Set the keyboard to Hungarian** (Settings → Keyboard → Input Sources: Hungarian).
   This makes the dash in the recovery key appear in the same place as on the boot prompt.
4. Connect to the network (optional).
5. Open a terminal (Ctrl+Alt+T).

### 3.1 Tools needed in the Live system ⚠️

`install.sh` checks for these and names the first one that is missing:
`sfdisk wipefs blkdiscard cryptsetup mkfs.vfat mkfs.ext4 mkfs.btrfs btrfs tar zstd blkid lsblk findmnt`.
If something is missing (this needs the network):

```bash
sudo apt update
sudo apt install cryptsetup btrfs-progs dosfstools zstd
```

## 4. Identifying the target disk

```bash
lsblk -o NAME,SIZE,MODEL,SERIAL,TRAN
```

The internal NVMe of the X1 Carbon Gen 7 is usually `/dev/nvme0n1`. Check the **size and model**, and
note the **serial number (SERIAL)**: the installer asks you to type it as confirmation.
The two USB sticks appear as `sda`/`sdb` with `TRAN` = `usb`. **Do not choose them.**

## 5. Installation

With the one-stick method you are already in the `WSPAYLOAD` directory (see above). With the two-stick method, insert the second USB stick (the file manager mounts it), then:

```bash
cd /media/$USER/<PENDRIVE>       # the stick's name; "ls /media/$USER/" shows it
sudo bash ./install.sh /dev/nvme0n1
```

(exFAT does not support execute permissions, which is why the command uses `bash ./install.sh`.)

What the installer shows and asks:

| # | On screen | What to do |
|---|---|---|
| 1 | `Verifying checksum...` | Automatic. On error it stops: copy the files again. |
| 2 | Disk table, then `EVERYTHING ON /dev/nvme0n1 WILL BE ERASED.` and `Type '<SERIAL>' to continue:` | Type the serial number exactly as shown. If `lsblk` shows no serial, type the disk path instead (e.g. `/dev/nvme0n1`). |
| 3 | `Hostname:` | Lowercase letters, digits and dashes (e.g. `x1c7`). |
| 4 | `Username:` | Lowercase user name (e.g. `alice`). |
| 5 | `== partitioning`, `== encryption`, `== filesystems`, `== extracting root filesystem` | Wait. Extraction takes a few minutes. |
| 6 | `Set the login password for <user>` → `New password:` / `Retype new password:` | Use a **long** password. It is the login password, the TTY password, and the sudo password when no key is present. |
| 7 | `Plug in ONLY YubiKey #1 and press Enter.` | Only key #1 must be plugged in. Press Enter. |
| 8 | `Please enter security token PIN:` | Enter the FIDO2 PIN of key #1. |
| 9 | The key blinks (`confirm presence`) | Touch the key. It may ask **twice**. ⚠️ |
| 10 | `Plug in ONLY YubiKey #2 and press Enter.` | Unplug key #1, plug in key #2, press Enter, then enter the PIN and touch. |
| 11 | `RECOVERY KEY: write it down...` followed by a key of 8-character groups joined by dashes | **Write it on paper**, exactly. |
| 12 | `Now type the recovery key back...` → `UNPLUG EVERY YUBIKEY, then press Enter.` → `Enter passphrase for /dev/nvme0n1p3:` | Unplug **all** YubiKeys first, then type the key back. Only the typed key can pass this check. The installer repeats until it matches. |
| 13 | `== initrd and bootloader` | Wait (dracut, grub-install, update-grub). |
| 14 | `LUKS header backup: .../luks-header-<host>.img` | Written to the USB stick when the installer runs from it. On failure the installer only prints a warning. |
| 15 | `Installation finished.` | Done. |

If enrolling a key fails (`Enrollment failed...`), check the key and the PIN, then press Enter: the
installer retries. On an error the installer stops and removes all mounts and mappings. You can then
run `install.sh` again from the beginning.

### 5.1 After installation, still in the Live system

1. Move `luks-header-<host>.img` from the USB stick to **offline storage**, in a **different place** from
   the recovery key. Then delete it from the stick.
2. Shut down and remove both USB sticks.

## 6. First boot

1. **GRUB menu** (3 seconds): the default entry starts.
2. **Disk unlock:**
   - With a YubiKey: insert either key, enter the **FIDO2 PIN**, then touch the key.
   - Without a key: after about **10 seconds** (⚠️ not tested in CI) a password prompt appears. Enter the **recovery key**.
   - The boot prompt uses the Hungarian layout, so the dash is on the Hungarian `-` key. ⚠️ Check this on the first boot.
3. **GDM:** log in with your user and **password** (the YubiKey login is not set up yet).
4. **Set up Wi-Fi.** Flatpak apps install by themselves within a few minutes (⚠️ not tested in CI):
   ```bash
   journalctl -u firstboot-flatpak -f
   ```

## 7. YubiKey and GPG setup

1. Open a terminal and **keep a root shell open** for the whole procedure:
   ```bash
   sudo -i
   ```
2. In a **second** terminal:
   ```bash
   sudo workstation-yubikey-setup
   ```
   It asks you to insert only key #1, then only key #2, and then asks you to plug key #1 back in. It tests both (touch, then PIN + touch),
   and changes the PAM configuration only if both tests pass. Then test:
   ```bash
   sudo -k; sudo true       # with the key: touch; without the key: password
   pkexec true              # polkit dialog
   ```
   Unplug the key: the screen must lock. Unlock with the password, then with PIN + touch.
3. Close the root shell only when everything works.
4. GPG and SSH (as **your own user**, **not** with sudo):
   ```bash
   PGP_KEY_URL=<URL of your public OpenPGP key> workstation-gpg-setup
   ```
   It installs Homebrew and the packages of your Brewfile (`~/.Brewfile`, or `~/Brewfile` if that is what you have; the image Brewfile is copied to `~/.Brewfile` when neither exists), configures gpg-agent with SSH support, and
   imports your public key. Log out and back in at the end.
   The script needs `PGP_KEY_URL` set to the URL of your public key (see the README).
5. To switch to the other YubiKey for GPG: `yk-switch`.

   The agent keeps systemd socket activation; drop-ins in `~/.config/systemd/user/{gpg-agent,dirmngr}.service.d/brew.conf` start the Homebrew GnuPG.
   Known effect: VS Code Dev Containers may start the sandbox's own 2.4 `gpg-agent` when no agent is running on the host, and it takes over the sockets.
   Recover with:
   ```bash
   pkill -f 'gpg-agent --homedir'; systemctl --user restart gpg-agent.socket gpg-agent-ssh.socket gpg-agent-extra.socket gpg-agent-browser.socket
   ```

## 8. Checklist before you store data on the machine

- [ ] Boot with key #1, with key #2, and with the recovery key (no key)
- [ ] Login with PIN and with password; sudo with and without the key; `pkexec true`; lock on unplug
- [ ] A wrong or empty PIN in GDM does not use up FIDO2 attempts unexpectedly ⚠️ (check with `ykman fido info`)
- [ ] The keyring does not ask for a password (Brave, VS Code)
- [ ] `gpg --card-status` and `ssh-add -L` (a `cardno:` key, the OpenPGP auth key) with both keys
- [ ] Sound, microphone, Wi-Fi, Bluetooth, suspend/resume
- [ ] `sudo workstation-snapshot manual` and a `workstation-rollback` test
- [ ] No `snap`; `swapon --show` shows zram; `systemctl is-active earlyoom` prints `active`
- [ ] TTY (Ctrl+Alt+F3): Hungarian layout, password login

### 8.1 Bitwarden (not verified ⚠️)

Setup steps: [README](../README.md#bitwarden-flatpak). None of these has been run on the hardware yet:

- [ ] `pkaction --action-id com.bitwarden.Bitwarden.unlock --verbose` shows `implicit active: auth_self` ⚠️
- [ ] The app starts and logs in to the self-hosted server, with each YubiKey in turn ⚠️
- [ ] Optional: system unlock in the app works with touch, and with the password when no key is plugged in ⚠️
- [ ] Autofill works in Brave and Ungoogled Chromium with the desktop app closed ⚠️
- [ ] With the VPN off, an already logged-in client still shows entries ⚠️

## 9. Hardware test log

First run on the target laptop (ThinkPad X1 Carbon Gen 7), 2026-12-05/06. This run deviates from the
guide above: the system was installed from the running Ubuntu (not from the Live USB) onto an NVMe in a
USB-C enclosure, and the NVMe was then moved into the laptop. Only one YubiKey was available, so the
installer and `workstation-yubikey-setup` were run with local single-key test edits that are not in the
repository. The two-key paths are not verified on hardware.

| Item | Result |
|---|---|
| Interactive installer (single key) | finished; recovery key typed back; LUKS header backup written next to `install.sh` |
| LUKS unlock with the YubiKey (PIN + touch) | OK, also after a reboot |
| Boot with the recovery key (no YubiKey) | OK (the key was typed at the prompt and the machine booted; the delay before the prompt and the layout used for the dashes were not recorded) |
| Boot with key #2, `yk-switch` | not tested ⚠️ (no second key) |
| Keyboard layout at the LUKS prompt | not checked ⚠️ |
| `sudo` with the key | OK (touch prompt) |
| GDM login with the key, lock on unplug | OK (reported by the maintainer) |
| `pkexec` / polkit with the key | OK after a fix: the helper drop-in also needs the random devices (see below) |
| `gpg --card-status`, `ssh-add -L` | OK: OpenPGP auth key (RSA) and PIV 9A (ecdsa) are listed; SSH login to GitHub works (which key signed was not checked) |
| Wi-Fi | OK (in daily use for about half a day) |
| Bluetooth headset (Beats Solo 4): audio and the headset microphone | OK |
| Built-in microphone, camera and speakers | OK |
| First-boot Flatpak install | OK (the apps were installed and usable) |
| Suspend/resume (`systemctl suspend` and closing the lid) | OK (what was checked after resume: not recorded) |
| Snapshots: `workstation-snapshot manual` and the apt hook | OK (`…-manual` created on request; an `…-apt` snapshot appeared after `apt install`) |
| `workstation-rollback` | OK (a marker file created after the snapshot was gone after the rollback and a reboot) |
| Keyring prompts (Brave, VS Code) | OK (no password prompt) |
| UEFI boot entries of the machine that ran the installer | not compared before/after ⚠️ |

Problems found:
- The `pkexec` binary was missing from the image: the package list had only `polkitd`. Fixed by adding `pkexec`.
- The polkit helper could not use the key: with `PrivateDevices=no` and `DevicePolicy=strict`, the drop-in allowed only `/dev/null` and hidraw, so `pam_u2f` could not read `/dev/urandom` for its challenge (`set_cdh: Failed to generate challenge`). Fixed by `DeviceAllow=/dev/urandom r` and `/dev/random r` in the drop-in. A `pam_u2f` `debug` option writes to the helper socket and hangs the dialog; use `debug_file=` with an existing file if you need a log.
- After an interrupted installer run, the target stayed mounted and `/dev/mapper/cryptroot` stayed open; both had to be released by hand. At the end of a successful run the cleanup printed `remove ioctl on cryptroot failed: Device or resource busy` and the mapping also had to be closed by hand. The installer cleanup needs a fix (settle udev, retry the close).

## 10. Reinstall, keeping your data (`install.sh --reinstall`)

Use this to move an installed machine to a newer rootfs (for example a new release or a fixed image) **without** wiping `/home`.
Only the root subvolume `@` is replaced. Kept as they are: the LUKS container with all key slots (YubiKeys, recovery key),
the partition table, and the subvolumes `@home`, `@flatpak`, `@log`, `@snapshots`. The kernel, initrd and GRUB in `/boot` and the ESP are regenerated.
A fresh install (sections 1 to 8) is for an empty or unwanted disk; a reinstall refuses any disk whose layout differs from this project's (there is no force option).

### 10.1 Always start with a dry run

Boot the stick, mount `WSPAYLOAD`, and run (replace the device; `lsblk -o NAME,SIZE,MODEL,SERIAL` identifies it):

```bash
sudo bash ./install.sh --reinstall --dry-run /dev/nvme0n1
```

You unlock the disk like at boot: FIDO2 PIN and touch, or type the recovery key at the passphrase prompt. A dry run writes nothing:
the LUKS mapping is opened read-only, the partitions are set read-only (`blockdev --setro`, restored afterwards) and the filesystems are mounted read-only.
It prints the plan: layout, LUKS UUID, subvolumes, free space and the extra disk use (the old root stays in a snapshot), the user (UID, GID, groups), what will be carried over,
the old and the new release, and the **"not carried over" report** (manually installed packages that are not in `packages.manifest`, and `/etc` files that differ from the original install). The report is only information; nothing is reinstalled for you.
The real run prints the same plan before it asks anything.

### 10.2 The real run

```bash
sudo bash ./install.sh --reinstall /dev/nvme0n1
```

Typed confirmations (there is no `--yes`): the device path, then the user name. Extra confirmations: `battery` if the machine is not on AC power,
`downgrade` if the new release is older than the installed one. Nothing prints the recovery key or any passphrase.

What happens, in order:
1. Preflight: layout, free space (unpacked rootfs + 2 GiB while the old root still exists), exactly one regular user, no nested subvolumes inside `@`, `SHA256SUMS` verified.
2. A read-only snapshot `@snapshots/<YYYYmmdd-HHMMSS>-pre-reinstall` of the old root, with tar backups of `/boot` and the ESP inside it (`var/lib/workstation/pre-reinstall/`), plus a state file next to it.
3. The new root is built as `@.new`: the data subvolumes are never mounted writable, `/boot` and the ESP are not touched. The user is recreated with the same name, UID, GID, shell, groups, sub-UID/GID ranges and password hash (`passwd`, `shadow` and `group` are not copied), the whitelist below is carried over, the YubiKey PAM setup is re-applied if it was enabled, initrds are built, and the root is verified.
4. Critical section (short): `@` → `@.old`, `@.new` → `@`, `/boot` replaced, GRUB installed (removable path plus NVRAM entry), boot chain verified. If anything fails here, the script reverts by itself and prints exact recovery commands.
5. `@.old` is deleted. The snapshot stays.

Carried over: `/etc/machine-id`, `/etc/hostname`, `/etc/ssh/ssh_host_*`, NetworkManager system connections, `/var/lib/bluetooth`, the AccountsService user file and icon, `/etc/u2f_mappings`,
the systemd linger file of the user, and `/var/lib/NetworkManager/secret_key`. Replaced (regenerated): fstab, crypttab, `/etc/default/grub.d/95-luks.cfg`, hosts, resolv.conf and everything else in `/etc`.
Not carried: other `/etc` changes you made by hand and extra apt packages (see the report; redo them), the YubiKey state directory (it is rebuilt).
Good to know: `dconf` user settings in your home override the new system defaults, so some new defaults will not show. Homebrew lives in your home and is not rebuilt for a newer release.
**Snapshots made before the reinstall do not match `/boot` afterwards.** Only the `pre-reinstall` snapshot comes with matching `/boot` and ESP backups, and `workstation-rollback` restores them for it (it asks first).

### 10.3 After a reinstall: first-boot checklist

Have the recovery key at hand: the Live ISO may not be able to use the FIDO2 token (not confirmed on the real stick), and every unlock with the keys needs PIN and touch.
- [ ] boot, unlock with the YubiKey (PIN + touch) and, once, with the recovery key
- [ ] login with the password, and with the key and PIN; `sudo true` with and without the key; `pkexec true`; screen lock on key removal
- [ ] `systemctl --failed` is empty; `journalctl -u firstboot-flatpak` shows a successful or idempotent run (the service is safe to run again)
- [ ] Wi-Fi connects without a new password; Bluetooth devices are still paired; SSH host key unchanged (`ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub`)
- [ ] your files and settings in `/home` are intact

### 10.4 If it fails or the result is bad

- Failure before the swap: the script deletes `@.new` and its snapshot; the system is exactly as before.
- Failure inside the critical section: it reverts automatically. If that fails too, it prints commands; from the Live USB, `sudo bash ./install.sh --reinstall --recover /dev/nvme0n1` reverts from the state file (it refuses to start a new reinstall while `@.new`, `@.old` or an unfinished state exists).
- The reinstall finished but the new system does not boot or is wrong: `sudo bash ./install.sh --reinstall --undo /dev/nvme0n1` from the Live USB. It prints its plan, asks for the same two confirmations, makes the snapshot `@` again (the failed root is kept as `@broken-<time>`), restores `/boot` and the ESP from the tars and verifies the boot chain. It refuses if the snapshot is gone. Files you changed in `@home` since the reinstall stay changed.
- If the new system boots but you want the old root: `sudo workstation-rollback <time>-pre-reinstall` (answer yes to restoring `/boot` and the ESP).

### 10.5 Cleaning up

Keep the `pre-reinstall` snapshot until you have used the new system for a while (at least a week of normal use is a sensible default). It costs the space of whatever changed in `@` since. Then delete it, together with its state file (this also removes the undo option):

```bash
sudo btrfs subvolume delete /.snapshots/<YYYYmmdd-HHMMSS>-pre-reinstall && sudo rm -f /.snapshots/<YYYYmmdd-HHMMSS>-pre-reinstall.state
sudo btrfs subvolume list / | grep broken    # an @broken-* root left by --undo or rollback; delete it from the top level the same way
```

### 10.5a Moving your home to another machine

A reinstall keeps `@home` on the same machine. To move your data to a different (new) machine, see [MIGRATION.md](MIGRATION.md).

### 10.6 What is tested

`make test-reinstall` (needs sudo and a privileged container; a long run without KVM) installs v1, plants markers in every subvolume, and checks: a dry run changes no byte of the image; layout, free-space and non-loop refusals; injected faults (after the snapshot, before the swap, after the rename, after the `/boot` copy) leave `/boot`, the ESP, the data subvolumes and the LUKS header as they were (phase-A faults even bit-for-bit on the `/boot` and ESP partitions); `--recover`; the real reinstall (LUKS header, UUIDs and partition table identical; data subvolumes identical by a manifest of path, owner, mode and content; v2 marker in the new `@`; the snapshot holds v1; user UID, GID, groups and hash; the carried files); `--undo`. Then it boots in QEMU/OVMF: the reinstalled system with and without Secure Boot, a rollback with the real `workstation-rollback` followed by a boot (v1 marker, `/boot` equal to the backup), the undone image, and the image after a fault.
**Not tested automatically:** the typed confirmations and the battery/downgrade prompts (interactive), the unlock with a real YubiKey and the FIDO2 token plugin in the Live ISO, touch in PAM, GDM login with the key, and any run on the real NVMe and firmware (UEFI boot entries).

## If something goes wrong

See the "Recovery" section of the [README](../README.md): PAM errors, lock-out, a broken update, a lost YubiKey.
