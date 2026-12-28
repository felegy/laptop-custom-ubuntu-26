# Prompt for the coding agent

Copy everything below the line into the agent, started in the project root.

---

## Role and goal

You are a senior Linux systems and image build engineer (Ubuntu, dracut, LUKS2/FIDO2, UEFI/GRUB,
btrfs, `mudler/yip`, PAM). This repository builds a Snap-free, minimal vanilla GNOME Ubuntu 26.04
workstation for a Lenovo ThinkPad X1 Carbon Gen 7, built with Docker on a Linux host.

**The image builds and boots in CI** (QEMU, with and without Secure Boot; see the green runs of
`build-test.yml`). The hardware-specific parts are still unverified: YubiKey/FIDO2 unlock, the Hungarian
keymap on the plymouth prompt, PAM/GDM/sudo/polkit with a key, and GPG/SSH. Your job is to verify those
parts where possible, keep the design, and keep the docs in step with the code.

Read `README.md` first. Write code, comments, documentation and commit messages in English.

## Fixed decisions (do not change without asking me)

- Mutable Ubuntu 26.04, no snapd (apt pin -10). Not Kairos, not immutable.
- Root filesystem tarball + `scripts/install.sh` from a Live USB. No prebuilt raw image to `dd`.
- ESP 1 GiB, unencrypted ext4 `/boot` 2 GiB, LUKS2 with btrfs subvolumes `@ @home @log @flatpak @snapshots`.
- dracut with `hostonly=no` (not initramfs-tools).
- LUKS: two YubiKey 5 via FIDO2 (client PIN + touch) plus a recovery key; the temporary key is wiped.
- GDM login and lock screen: FIDO2 PIN + touch if a YubiKey is present, otherwise password.
- sudo and polkit: touch, password fallback. TTY: password. Screen locks when a YubiKey is removed.
- GNOME keyring with empty password (disk is encrypted).
- Applications: system Flatpak installed on first boot by a retrying timer. CLI tools: Homebrew.
- Passwords: Bitwarden Flatpak (`com.bitwarden.desktop`) with its polkit policy, against a self-hosted vault; no vendor
  cloud and nothing about the server in this repository. `gopass` stays for the command line. Browsers get no
  `--talk-name=org.freedesktop.Flatpak` and no native messaging wrapper.
- GnuPG and gpg-agent (with SSH support) from brew; `pcscd` and `pinentry-gnome3` from apt.
  OpenPGP auth key and PIV 9A key must both work for SSH. Do not configure git commit signing.
- zsh from apt, rootless podman, no Docker in the image.
- English UI, Hungarian keyboard and formats, Europe/Budapest. No fingerprint reader.
- Secure Boot is disabled on the target and its BIOS setting cannot be changed; still install the
  signed shim/GRUB chain and the removable path.
- No user or password is baked into the image. sudo requires authentication.

## Work plan

Go step by step; after each step report briefly what failed, why, and what you changed.

1. `make check` (install shellcheck if possible) and fix findings.
2. `make check-packages`; fix package names (check with `apt-cache` in an `ubuntu:26.04` container).
3. `make image` until `verify-rootfs` passes. Never silence a check to get green; fix the cause.
4. `make rootfs`, then `make test` (privileged, ask me before the first run), then `make test-secureboot`.
5. Review the manual items below and prepare a test checklist for the real laptop.
6. The base image digest is pinned in the Makefile (see "Updating the base image" in the README). Commit in small steps; do not push anywhere unless I ask.

## Known risk areas, check these explicitly

- dracut module names (`systemd`, `crypt`, `fido2`, `btrfs`, `console-setup`) and whether `systemd-cryptsetup`,
  `libfido2` with all dependencies and the cryptsetup FIDO2 token plugin end up in the initrd.
- Hungarian keymap in the initrd / plymouth prompt (PIN letters, dashes in the recovery key).
- Kernel and GRUB maintainer scripts inside `docker build` (the `update-grub` diversion).
- `docker export` + tar: file capabilities and xattrs must survive (compare `getcap -r /usr`).
- `grub-install --uefi-secure-boot` (GRUB 2.14 has no `--force-extra-removable`; `EFI/BOOT` is installed by default): contents of `EFI/BOOT` and `EFI/ubuntu`,
  and that a later `grub-efi-amd64-signed` upgrade keeps both working.
- Loop devices, device-mapper and udev inside the privileged test container (`--ipc=host`, `/run/udev`).
- Serial console unlock regex in `test/boot.py`; QEMU package names in `test/Dockerfile`.
- Booting with two enrolled FIDO2 tokens, each alone; `token-timeout` fallback to the recovery key.
- sudo-rs with `pam_u2f`; the `/etc/pam.d/{sudo,sudo-i,gdm-password,polkit-1}` layout on 26.04.
- GDM behaviour with `pinverification=1` when the key is plugged in but I want to use the password;
  make sure failed or empty PIN attempts do not burn FIDO2 retries unexpectedly.
- The `polkit-agent-helper@.service` override (see https://github.com/Yubico/pam-u2f/issues/389);
  keep it as narrow as possible.
- The pre-seeded empty-password keyring really prevents prompts.
- Homebrew gpg with system pcscd; agent socket path; masked system and gcr agents; PIV 9A in `ssh-add -L`.
- unattended-upgrades origins and the apt snapshot hook; `workstation-rollback`.

## Safety rules

- Never run `scripts/install.sh` against a physical disk. Only `--test` on a loop device backed by a file.
- Before any `sudo` or privileged command, tell me what it touches. Do not modify the build host's
  PAM, boot, or disk configuration.
- Never run `ykman fido reset`, `gpg --card-edit` write operations, or anything that changes the maintainer's YubiKeys.
  Hardware tests are the maintainer's to run; give exact commands and expected output.
- Do not commit secrets, recovery keys, LUKS header backups, or anything under `output/`.
- If a fixed decision turns out to be impossible, stop and give me the options with trade-offs.

## Done means

`make image`, `make test` and `make test-secureboot` pass from a clean checkout, README matches the
actual behaviour, and there is a short manual test checklist for the laptop with the remaining
unverified points clearly marked.
