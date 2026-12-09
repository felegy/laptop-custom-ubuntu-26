# Migrating your home to a new machine

This describes how to move your data from an **old workstation** to a **new one**, both installed from this image
(btrfs layout `@ @home @log @flatpak @snapshots`). Only your home directory moves. Software comes back from the image
(apt packages, the system Flatpaks in `flatpaks.list`) and from your own Brewfile.

The helper is `workstation-migrate-home` (installed in `/usr/local/bin`). It runs **as your normal user on the new machine**,
pulls the files with `rsync` over SSH from a **read-only btrfs snapshot** of `/home` on the old machine, and needs no root on the receiving side.
A snapshot is consistent (nothing changes while it is copied) and cannot be damaged by the copy.

Requirements: the **same user name, UID and GID** on both machines (the script reads them on the old machine and refuses on a mismatch).
`/home/linuxbrew` is not copied: Homebrew is installed on the new machine by the image, and you restore your formulas from your Brewfile (`~/.Brewfile` or `~/Brewfile`).

## 1. Order of work

1. **New machine:** install with the image (`docs/INSTALL.md`), with the same user name. Run `workstation-yubikey-setup` and the GPG setup (`workstation-gpg-setup`), log in once.
   Do **not** start your applications (browser, chat, editor): they would create fresh profiles that collide with the copied ones.
2. **Old machine:** take a read-only snapshot of `/home` (this needs root, run it yourself):

   ```bash
   sudo btrfs subvolume snapshot -r /home /.snapshots/$(date +%Y%m%d-%H%M%S)-home-migrate
   ls /.snapshots/        # note the name; your files are under /.snapshots/<name>/<user>/
   ```

   The name must end like `…-home-migrate` (the script refuses anything else, and the live `/home`).
3. **Old machine:** let the new one log in over SSH. The image has no SSH server, so install one temporarily (needs root and network, run it yourself):

   ```bash
   sudo apt install openssh-server        # if apt is not available on the old machine, use any other way to run sshd for the transfer
   sudo systemctl start ssh
   ```

   The snapshot must be readable by your user over SSH (`ls /.snapshots/<name>/<user>/` as that user). If it is not, make it so before continuing.
4. **New machine:** quit the apps, close other users' sessions, and do the **dry run** (default, changes nothing):

   ```bash
   workstation-migrate-home --from OLDHOST:/.snapshots/<name>/<user>/
   ```

   It prints the number of files, the size, which files are new, which existing files would be **overwritten**, and checks the free space.
   Warnings about running applications or a GNOME session are only warnings here.
5. **New machine, real copy:** log out of GNOME, switch to a text console (Ctrl+Alt+F3), log in as the same user and run:

   ```bash
   workstation-migrate-home --from OLDHOST:/.snapshots/<name>/<user>/ --run
   ```

   It refuses to run with a GNOME session or a listed application running. There is no `--force`.
   Interrupt-safe: if it stops, run the same command again; rsync continues and copies what is missing.
6. **After the copy** (the script prints this list as well):
   - `gpg --card-status` and `ssh-add -L`: the YubiKey and the agent work with the copied `~/.gnupg` and `~/.ssh`.
   - Homebrew: `workstation-gpg-setup` already installed brew and the image Brewfile as `~/.Brewfile` (kept if you copied your own). Your own Brewfile may be `~/.Brewfile` or `~/Brewfile` (often a link into your dotfiles): the script's checklist names the first one that exists. Run `brew bundle --file <that file>`; `brew bundle --global` reads `~/.Brewfile`, plain `brew bundle` reads `./Brewfile`.
   - Flatpaks: `flatpak list --app`. The script compares the data in `~/.var/app/*` with the installed apps and lists the differences.
   - Log out and in again, then start the applications.
7. **Old machine:** switch the SSH server off again and drop the snapshot when you are done:

   ```bash
   sudo systemctl disable --now ssh
   sudo btrfs subvolume delete /.snapshots/<name>
   ```

## 2. What the script does

- Dry run by default. `--run` is the only switch that copies. Nothing is ever deleted on the destination (no `--delete`).
- Files that exist on both sides are overwritten, but the old destination version is kept in `~/.migrate-backup-<timestamp>` (mode 700).
- Refuses: running as root, a UID/GID mismatch, a source that is not a `…-home-migrate` snapshot (or is the live `/home`), running apps or a GNOME session (real run), too little free space (dry-run size plus 10% or 1 GiB, whichever is larger).
- It never prints file contents. For `~/.ssh`, `~/.gnupg` and the keyrings it only reports counts, and the list of overwritten files omits their names.
- After a real run it repeats the dry run (should show nothing left), checks that the keyrings and `~/.gnupg` (mode 700) are present, and compares `~/.var/app/*` with `flatpak list --app`.

Not copied (the exclude list is inside the script, one comment per entry):

| Entry | Why |
|---|---|
| `~/.cache/`, `~/.var/app/*/cache/` | caches, rebuilt by the apps |
| `~/.local/share/Trash/` | trash |
| `~/.local/share/containers/` | rootless podman storage: images are pulled again and a partial copy would corrupt its database. If the source has podman volumes the script warns; export them on the old machine (`podman volume export NAME -o NAME.tar`) and import on the new one (`podman volume create NAME && podman volume import NAME NAME.tar`) |
| `~/.local/share/flatpak/{app,runtime,repo,appstream,exports}/`, `.changed` | the user Flatpak installation; this workstation uses the system installation only. The script says so if the source has user-installed apps. **Copied:** `overrides/` (your `flatpak override --user` settings, links into your dotfiles stay links) and `db/` (portal permissions). The VS Code override from `workstation-gpg-setup` is recreated by that script anyway |
| `~/.config/monitors.xml` | display layout of the old hardware |
| `~/.Xauthority`, `~/.ICEauthority` | session cookies |
| `~/.gnupg/S.*`, `*.lock`, `.#lk*` | gpg-agent sockets and locks (the keys themselves are copied) |
| `SingletonLock`, `SingletonCookie`, `SingletonSocket`, `.parentlock`, Firefox `lock` | browser profile locks; the profile itself is copied |
| special files (sockets, devices) | `--no-D`; they are recreated by their services |

**Deliberately copied:** `~/.local/share/keyrings` (so saved passwords and tokens work), `~/.ssh`, `~/.gnupg`, browser profiles, `~/.config`, dconf.

**The GNOME keyring password:** `login.keyring` is encrypted with the login password of the **old** machine. Use the same login password on the new machine, at least until the first login after the move.
If it differs, the keyring does not unlock at login: browsers and apps then ask for passwords or create an empty keyring. Fix: open Seahorse ("Passwords and Keys"), unlock the "Login" keyring with the old password
(right-click it, "Change Password") and set the new one.

## 3. What is not in your home

These do not travel with the copy and must be redone or checked:

- **System Flatpaks** (`@flatpak`): restored by the image (`flatpaks.list`) and by `flatpak` lines in your Brewfile. Note: `brew bundle` installs `flatpak` entries with `flatpak install --system`, and asks for authorisation (polkit); installed apps are only updated.
  `vscode` lines in a Brewfile need a `code` command on the PATH. The Flatpak VS Code does not provide one by default; a wrapper solves it, for example a `~/.local/bin/code` with `exec flatpak run com.visualstudio.code "$@"`.
  `brew bundle` goes through the file in order: if the `vscode` lines come before the `flatpak "com.visualstudio.code"` line, install the Flatpaks first on a fresh machine.
- **Wi-Fi profiles** (`/etc/NetworkManager/system-connections`): enter them again, or copy them as root yourself.
- **YubiKey login/sudo** (`/etc/u2f_mappings`, PAM files): run `workstation-yubikey-setup` again on the new machine.
- **SSH host keys** (`/etc/ssh`): the new machine has its own; clients will see a changed host key.
- **apt packages** and system-wide Flatpak overrides: the image defines the first, redo the second.
- **Homebrew** (`/home/linuxbrew`): reinstall from the Brewfile (step 6).

## 4. Security notes

The copy contains tokens, keyrings, SSH and GPG private material. Move it only over a trusted local network via SSH, or onto an **encrypted** drive. Never put it on a plain USB stick.
Switch the temporary SSH server off afterwards (step 7). Do not leave the snapshot lying around.

## 5. After the migration

Decide which machine is the source of truth from now on. If you keep using the old one for a while, take a second snapshot later and run the helper again:
only the differences are copied (changed files are backed up as above). Do not edit the same files on both machines in between.

Relationship to `install.sh --reinstall`: a reinstall keeps `@home`, so a migrated home survives reinstalls (see `docs/INSTALL.md`, section 10).

## 6. Tests

`make test-migrate` runs `scripts/test-migrate-home.sh` in the test container, unprivileged, against fixture trees with a fake `ssh` (no real host, no real home).
It checks: excluded paths are not copied, keyrings and normal files are, an overwritten file is preserved in the backup directory, a dry run changes nothing, a UID mismatch refuses,
running applications and a GNOME session refuse a real run, an extra destination file survives (no `--delete`), sockets do not break the run, a second run is a no-op.
`make check` covers syntax and shellcheck.

**Not tested:** a real SSH connection and login, reading `/.snapshots` as a normal user, a real btrfs snapshot, `brew bundle` and Flatpak authorisation with real data, a real GNOME/TTY switch, GPG/YubiKey after the copy.
