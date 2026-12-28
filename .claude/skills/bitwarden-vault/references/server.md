# Vaultwarden server

Templates are in `assets/server/`. They belong in a **separate private repository**, never in the OS image.

## Ask first

1. Where the VM runs. Keep it off the machine where coding agents run: the vault is encrypted on the client,
   but whoever controls the server can serve a modified web vault and capture the master password.
2. The final hostname. FIDO2 registrations are bound to it, so changing it later means registering keys again.
3. The DNS provider (for the DNS-01 certificate) and the VPN (WireGuard or Tailscale).

Do not deploy, open ports, or create DNS records or tokens without the maintainer's approval.

## Layout

| File | Purpose |
|---|---|
| `compose.yaml` | Vaultwarden, and Caddy listening only on the VPN address |
| `Dockerfile.caddy`, `Caddyfile` | Caddy with the DNS provider plugin, so no public port or private CA is needed |
| `env.example` | Copy to `.env` (mode 0600, git-ignored) |
| `vault-backup`, `vault-backup.service`, `vault-backup.timer` | Nightly encrypted backup |

## Deploy

1. Bring up the VPN first and make it start before Docker (for `wg-quick@wg0`, a `docker.service` drop-in with
   `After=` and `Wants=`). Caddy binds to the VPN address, so it fails to start if the address is missing.
2. Fill in `.env`. Replace `PROVIDER` in `Dockerfile.caddy` and `Caddyfile` with the plugin name from
   <https://github.com/caddy-dns>, and check that plugin's README: some need more than one value.
   Limit the DNS token to the one zone.
3. Point the hostname at the VPN address.
4. `docker compose config`, then `docker compose up -d --build`.
5. Register the account, set `SIGNUPS_ALLOWED=false` in `.env`, run `docker compose up -d`, and confirm that a
   second registration is refused.
6. From outside the VPN, confirm that port 443 is closed.

`ADMIN_TOKEN` is left unset on purpose, which disables the admin page. Configure through `.env` only.

## Backup

`vault-backup` encrypts to the maintainer's **public** OpenPGP key, so the server cannot decrypt its own
backups. It needs `sqlite3`, `gpg` and `git` on the host, and runs as root to read the data directory.

1. Import only the public key for root, and compare the full fingerprint with the maintainer.
2. Clone the private backup repository to `/srv/vault-backup` with a deploy key that can write to that
   repository only.
3. Put `BACKUP_FPR=<full fingerprint>` in `/etc/vault-backup.env`.
4. Install the script to `/usr/local/sbin/vault-backup` (0755) and the units to `/etc/systemd/system/`, then
   `systemctl enable --now vault-backup.timer`.
5. Run it once by hand and check that the push arrived. Make failures visible, because a silent backup
   failure (such as an expired key) is found only when it is too late.

Git keeps every old copy. Avoid large attachments, and know that changing the master password does not
protect old backups.

## Restore test (required before real use)

Decryption needs the maintainer's YubiKey, so the maintainer runs that step on the laptop:

```bash
umask 077; mkdir restore && gpg -d vault.tar.gpg | tar -x -C restore
sqlite3 restore/db.sqlite3 'PRAGMA integrity_check;'    # ok
```

Then, on an empty test VM: stop Vaultwarden, keep a copy of the old `data/`, copy the restored files in, and
**delete any leftover `db.sqlite3-wal`**, since a stale one can corrupt the restored database. Start it, log in,
and open an entry and an attachment. Afterwards delete the decrypted files.

## Updates

Clients update themselves, and new ones can require a newer server (1.38.0 is required for clients 2026.12.0
and later). Watch the releases at <https://github.com/dani-garcia/vaultwarden/releases>. To update: read the
notes, run a backup, change the pinned tag, `docker compose pull`, `docker compose up -d`, then test a login.
Do not use `latest` or unattended image updates.
