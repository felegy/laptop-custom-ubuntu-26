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
- 1 USB stick for the Ubuntu 26.04 Desktop Live system (at least 8 GB)
- 1 second USB stick formatted as **ext4 or exFAT** for the installer files (at least 4 GB)
- Paper and a pen for the recovery key, and offline storage for the LUKS header backup
- Network (Wi-Fi or USB-C Ethernet) is useful, but not required for the installation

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

### 1.2 Installer files on the second USB stick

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

### 1.3 Ubuntu 26.04 Live USB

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

Insert the second USB stick (the file manager mounts it), then:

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
   It installs Homebrew and the `~/.Brewfile` packages, configures gpg-agent with SSH support, and
   imports your public key. Log out and back in at the end.
   The script needs `PGP_KEY_URL` set to the URL of your public key (see the README).
5. To switch to the other YubiKey for GPG: `yk-switch`.

## 8. Checklist before you store data on the machine

- [ ] Boot with key #1, with key #2, and with the recovery key (no key)
- [ ] Login with PIN and with password; sudo with and without the key; `pkexec true`; lock on unplug
- [ ] A wrong or empty PIN in GDM does not use up FIDO2 attempts unexpectedly ⚠️ (check with `ykman fido info`)
- [ ] The keyring does not ask for a password (Brave, VS Code)
- [ ] `gpg --card-status` and `ssh-add -L` (RSA and PIV 9A ecdsa) with both keys
- [ ] Sound, microphone, Wi-Fi, Bluetooth, suspend/resume
- [ ] `sudo workstation-snapshot manual` and a `workstation-rollback` test
- [ ] No `snap`; `swapon --show` shows zram
- [ ] TTY (Ctrl+Alt+F3): Hungarian layout, password login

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

## If something goes wrong

See the "Recovery" section of the [README](../README.md): PAM errors, lock-out, a broken update, a lost YubiKey.
