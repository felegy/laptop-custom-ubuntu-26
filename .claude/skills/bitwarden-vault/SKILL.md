---
name: bitwarden-vault
description: Add and maintain the Bitwarden password manager in the laptop-custom-ubuntu-26 workstation image (Flatpak app, polkit policy, build checks, docs), backed by a self-hosted Vaultwarden server. Use for any task in this repository about passwords, Bitwarden, Vaultwarden, browser autofill, vault unlock with the YubiKey, vault backup or restore, or gopass versus Bitwarden, even if the skill is not named.
---

# Bitwarden with a self-hosted vault

## Decisions already made by the maintainer

Do not reopen these without asking.

- **Bitwarden** is for the desktop and browsers. **gopass** stays for the command line and is not
  replaced, migrated or synced with Bitwarden.
- **No vendor cloud.** The vault lives on a self-hosted server. Outside it, only an encrypted backup may
  exist, in a separate private repository.
- Browsers are Flatpaks: Brave and Ungoogled Chromium daily, Firefox for development only.

Recommended by the previous planning session, so confirm before relying on them: Vaultwarden as the server,
a VM separate from the one running coding agents, VPN-only access.

## Scope: what belongs in this repository

| In the OS repository | Never in the OS repository |
|---|---|
| Flatpak app ID, polkit policy, checks, docs | Server domain, VPN config, tokens, vault exports, backups |

The OS repository is public, so even the vault's hostname stays out of it: write `https://vault.example.com`.
Server files go in a separate private repository. If asked for server work, read `references/server.md`.

## Client change in the image

Read `AGENT_PROMPT.md` and `README.md` first; their fixed decisions and safety rules win over this skill.
Check what exists before editing, because parts may already be done.

1. **App.** Add `com.bitwarden.desktop` on its own line in `overlay/etc/workstation/flatpaks.list`.
2. **Polkit policy.** The Flatpak cannot install its own policy on the host. Copy
   `assets/client/com.bitwarden.Bitwarden.policy` to
   `overlay/usr/share/workstation/polkit/com.bitwarden.Bitwarden.policy`, then add this to the script in
   `yip/90-finalize.yaml`, after the `chmod` lines:

   ```bash
   # Bitwarden (Flatpak) cannot install its own polkit policy on the host
   install -D -o root -g root -m 0644 \
     /usr/share/workstation/polkit/com.bitwarden.Bitwarden.policy \
     /usr/share/polkit-1/actions/com.bitwarden.Bitwarden.policy
   ```

   Do not put it directly in `overlay/usr/share/polkit-1/`: the Dockerfile strips group-write bits only under
   `/etc`, `/usr/local` and `/usr/share/workstation`, so a checkout with umask 002 would leak its modes.
3. **Checks.** Add to `scripts/verify-rootfs.sh`, next to the `flatpak timer` check:

   ```bash
   check "bitwarden in flatpak list" grep -qx 'com.bitwarden.desktop' /etc/workstation/flatpaks.list
   check "bitwarden polkit action" grep -q 'com.bitwarden.Bitwarden.unlock' /usr/share/polkit-1/actions/com.bitwarden.Bitwarden.policy
   check "bitwarden policy mode"   sh -c '[ "$(stat -c "%a %U:%G" /usr/share/polkit-1/actions/com.bitwarden.Bitwarden.policy)" = "644 root:root" ]'
   ```
4. **Docs.** Update `README.md` and `docs/HUN/README.md` together: the design table, plus a short section
   with the user steps below. Add the app to the fixed decisions in `AGENT_PROMPT.md`. Add the hardware
   checks to both `docs/INSTALL.md` and `docs/HUN/TELEPITES.md`, marked as not verified until the
   maintainer reports a result.
5. **Validate.** From the repository root:

   ```bash
   bash <this-skill>/scripts/check-client.sh .
   make check
   make image        # runs verify-rootfs
   ```

   `make test` and `make test-reinstall` are privileged: ask first, as `AGENT_PROMPT.md` requires.

### Boundaries

- **Do not grant browsers `--talk-name=org.freedesktop.Flatpak`,** and do not add native messaging wrappers.
  That permission lets the browser run any host command, which cancels its sandbox. The Bitwarden extension
  talks to the server by itself, so it does not need the desktop app. The cost is that the extension
  unlocks with a PIN or the master password, not with the YubiKey through the desktop app.
- **Do not change the PAM files or the polkit helper drop-in** for this. `workstation-yubikey-setup` owns them.
- Shipping the policy enables nothing by itself: the user turns on system unlock in the app. With this
  project's PAM setup, polkit asks for **touch only, without a PIN**, so anyone at an unlocked session with
  the key plugged in could open the vault. Say this in the docs, and leave the choice to the maintainer.
- Do not preseed the server URL, install extensions by policy, or bake any account into the image.

### Existing machines

`firstboot-flatpak` does not run again once `/var/lib/workstation/flatpak.done` exists, so an edited list does
not reach an installed laptop. Give the maintainer these commands instead of removing the marker:

```bash
sudo flatpak install --system flathub com.bitwarden.desktop
sudo install -o root -g root -m 0644 \
  overlay/usr/share/workstation/polkit/com.bitwarden.Bitwarden.policy \
  /usr/share/polkit-1/actions/com.bitwarden.Bitwarden.policy
```

## User steps to document

1. Set the **self-hosted server URL before logging in**, in the app and in every extension. Otherwise the
   client talks to the vendor cloud.
2. Brave: install the extension from the Chrome Web Store. Ungoogled Chromium has no built-in store support:
   install it through [chromium-web-store](https://github.com/NeverDecaf/chromium-web-store). Its updates are
   semi-automatic, so check its badge.
3. Register **both** YubiKeys as FIDO2 two-step login. Keep the recovery code and the master password offline
   too, not only in the vault.
4. Extension: PIN unlock, with the master password required after a browser restart.
5. Turn off password saving in the browsers.

## Hardware checks for the maintainer

Never run these yourself against the maintainer's keys; give the commands and record the result.

- [ ] `pkaction --action-id com.bitwarden.Bitwarden.unlock --verbose` shows `implicit active: auth_self`
- [ ] The app starts and logs in to the self-hosted server, with each YubiKey in turn
- [ ] Optional: system unlock in the app works with touch, and with the password when no key is plugged in
- [ ] Autofill works in Brave and Ungoogled Chromium with the desktop app closed
- [ ] With the VPN off, an already logged-in client still shows entries

## Updating the policy file

The bundled copy is from `bitwarden/clients`, tag `desktop-v2026.11.2`,
`apps/desktop/resources/com.bitwarden.desktop.policy`. Upstream names the file differently, but the installed
name must be `com.bitwarden.Bitwarden.policy`. When refreshing it, use a tag, review the diff, and update the
checksum in `scripts/check-client.sh`. Stop and ask if `allow_active` becomes weaker than `auth_self`.
