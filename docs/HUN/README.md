# Snap-mentes Ubuntu 26.04 GNOME workstation (ThinkPad X1 Carbon Gen 7)

Reprodukálható minimal alap (Dockerfile + [yip](https://github.com/mudler/yip)), LUKS2 + btrfs,
YubiKey 5 a lemezfeloldáshoz, loginhoz, sudóhoz, GPG-hez és SSH-hoz.

> **Állapot:** a build és a boot a CI-ban igazolt (a telepítő interaktív ága, azaz a soros promptok, név, jelszavak, YubiKey-ciklusok és a fejléc-mentés, nincs CI-ban futtatva): a lemezkép felépül, a telepítő és az első boot lefut QEMU-ban, Secure Boot nélkül és azzal is (loop eszközön). A hardveres részek (YubiKey/FIDO2, a magyar kiosztás a plymouth promptnál, PAM/GDM/sudo/polkit YubiKey-jel, GPG/SSH) még nincsenek ellenőrizve; ezeket a [TELEPITES.md](TELEPITES.md) ellenőrzőlistája tartalmazza.

## Döntések

| Téma | Választás |
|---|---|
| Rendszer | mutable Ubuntu 26.04, nincs snapd |
| Lemez | ESP 1 GiB, `/boot` 2 GiB ext4, LUKS2 → btrfs (`@ @home @log @flatpak @snapshots`) |
| LUKS | 2 × YubiKey FIDO2 (PIN + érintés) + recovery key |
| Login / képernyőzár | YubiKey PIN + érintés, nélküle jelszó |
| sudo / polkit | érintés, nélküle jelszó |
| Kihúzás | képernyőzár |
| Keyring | üres jelszavú, a LUKS védi |
| Appok | Flatpak (rendszerszintű), CLI brew-ból |
| Jelszavak | Bitwarden (Flatpak) az asztalon és a böngészőkben, saját üzemeltetésű vaulttal (nincs gyártói felhő); a parancssorra marad a `gopass` |
| Konténer | rootless podman |
| Secure Boot | a célgépen kikapcsolva, a BIOS-beállítás nem módosítható; az aláírt shim/GRUB lánc ettől függetlenül telepítve van |
| Frissítés | automatikus, csak security; apt előtt btrfs snapshot |
| Memóriaelfogyás | `earlyoom` (öl, ha a szabad RAM ≤ 5% és a szabad swap ≤ 10%; csak zram swappal a desktop percekre befagyhat); nincs `systemd-oomd`, nincs asztali értesítés |

## Build (Linux + Docker)

```bash
make check            # shell szintaxis (shellcheck, ha van)
make check-packages   # minden csomagnév létezik-e a 26.04-ben
make image            # image + verify-rootfs
make rootfs           # output/: rootfs.tar.zst, SHA256SUMS, packages.manifest, install.sh, selftest.sh
make test             # telepítés virtuális lemezre + QEMU boot (sudo, KVM ajánlott)
make test-secureboot  # a make test után
make test-reinstall   # reinstall/undo/hibainjektálás + QEMU bootok (sudo, hosszú)
```

A `make test` privilegizált konténert futtat loop és device-mapper eszközökkel. Ugyanazt az
`install.sh`-t használja, mint a valódi telepítés, `--test` módban (YubiKey nélkül).

Build gép megjegyzések:
- A `make image` vagy `make rootfs` előtt futtass `umask 022`-t. A Dockerfile eltávolítja a csoport- és másik-írási
  jogot a bemásolt fákról, és a `verify-rootfs` hibázik, ha visszajönne, de csoport-írható umask mellett a helyi
  build még eltérhet a CI-s buildtől.
- A `rootfs.tar.zst` kb. 1,6 GB. Ha a `/tmp` kis tmpfs, ne oda tedd.
- A telepíthető kimenetre a CI-artifact a referencia; a helyi build nem bájtra azonos (időbélyegek, cache-ek, naplók
  és az initrd eltér), de a konfigurációs fájlok és a binárisok megegyeznek.

Reprodukálhatóság: a base image digesttel van rögzítve a `Makefile`-ban (`BASE_IMAGE`). A yip verziója és
checksumja a `Dockerfile`-ban rögzített. Az apt csomagverziók a build idejétől függnek (lásd
`output/packages.manifest`).

### A base image frissítése

```bash
docker pull ubuntu:26.04
docker image inspect --format '{{index .RepoDigests 0}}' ubuntu:26.04
```

A kiírt `ubuntu@sha256:...` értéket írd a `Makefile` `BASE_IMAGE` sorába, majd futtasd a `make check-packages image`
parancsot és a CI workflow-t. Minden CI futás rögzíti a használt digestet a `base-image-digest.txt` fájlban (`metadata` artifact).
A rögzített base magától nem frissül: a digestet szándékosan kell frissíteni, és merge előtt tesztelni.

## CI

A `.github/workflows/build-test.yml` a teljes folyamatot egy GitHub-hosted runneren futtatja. Kézzel indítható
(`workflow_dispatch`). Lefuttatja a `check`, `check-packages`, `image`, `rootfs`, `test` és `test-secureboot`
lépéseket. A metaadatok csak sikeres futás után kerülnek feltöltésre; a telepíthető kimenet csak akkor, ha az `upload_rootfs`
bemenet be van kapcsolva. A `test.img` és a `recovery.key` soha nem kerül feltöltésre.

## Telepítés

Részletes, lépésenkénti leírás: [TELEPITES.md](TELEPITES.md).

Előkészület:
- a két YubiKey-en legyen beállítva a **FIDO2 PIN** (`ykman fido access change-pin`; ne futtass `fido reset`-et),
- távolíts el minden lemezt, amit meg akarsz tartani; a cél a belső NVMe,
- BIOS/firmware frissítés, ha lehetséges (`fwupdmgr` később is futtatható).

1. Másold az `output/` mappából a `rootfs.tar.zst`, `install.sh`, `selftest.sh`, `packages.manifest` és `SHA256SUMS` fájlokat (a `test.img`, `recovery.key` és `test-install.sh` nélkül) egy második, **ext4 vagy exFAT** pendrive-ra.
2. Bootolj Ubuntu 26.04 Live USB-ről (UEFI, F12), kösd hálózatra nem kötelező.
3. `lsblk -o NAME,SIZE,MODEL,SERIAL` a céllemez azonosításához.
4. `sudo bash ./install.sh /dev/nvme0n1`

A telepítő bekéri a lemez sorozatszámát megerősítésként, a hostname-et, a felhasználót, a jelszót,
a két YubiKey-t, majd kiírja a recovery key-t és visszakéri (közben húzd ki a YubiKey-eket). A `luks-header-<host>.img` a pendrive-ra
kerül: vidd offline tárolóra a recovery key-jel együtt (de ne ugyanoda).

`dd` / `bmaptool` és partíció-növelés nem kell: a telepítő a teljes lemezt particionálja.

### Egy pendrive kettő helyett

A `scripts/make-usb.sh` egy 16 GB-os pendrive-ot készít: az ellenőrzött, módosítatlan Ubuntu 26.04.1 Live ISO-t és mellé egy `WSPAYLOAD` ext4 partíciót
a telepítő fájlokkal (a `make usb-image` ugyanezt az elrendezést lemezkép-fájlként, root nélkül készíti el teszthez):

```bash
sudo bash scripts/make-usb.sh --device /dev/sdX                    # törli a pendrive-ot; a payload az output/ mappából vagy --from MAPPA
sudo bash scripts/make-usb.sh --update-payload --device /dev/sdX   # csak a payload cseréje
```

Bootold a pendrive-ot (UEFI, F12), válaszd a **Try Ubuntu**-t, csatold a `WSPAYLOAD`-ot, és onnan futtasd az `install.sh`-t. A részletek, a biztonsági
ellenőrzések, a tesztek állapota és a valódi hardveren nem ellenőrzött részek: [TELEPITES.md](TELEPITES.md#egy-pendrive-os-módszer-egyetlen-16-gb-os-pendrive).

### A home átvitele új gépre

A `workstation-migrate-home` a régi gép csak olvasható btrfs snapshotjából húzza le a home-ot SSH-n át (rsync, alapból próbafutás, semmit sem töröl, a felülírt fájlokról backup készül).
Menet, kizárási lista és ami nincs a home-ban: [MIGRACIO.md](MIGRACIO.md). Teszt: `make test-migrate`.

### Újratelepítés az adatok megtartásával

`install.sh --reinstall` csak a gyökeret (`@`) cseréli; a LUKS kulcsok, a partíciós tábla, a `@home`, `@flatpak`, `@log` és `@snapshots` megmarad.
Mindig `--dry-run`-nal kezdd (semmit nem ír), az éles futás begépelt eszköz- és felhasználónév-megerősítést kér, előtte `…-pre-reinstall` snapshot készül a `/boot` és az ESP mentésével,
hiba esetén `--recover`, a kész, de rossz eredményre `--undo`. Részletek, ellenőrzőlista, takarítás és a tesztek állapota: [TELEPITES.md](TELEPITES.md#10-újratelepítés-az-adatok-megtartásával-installsh---reinstall).

```bash
sudo bash ./install.sh --reinstall --dry-run /dev/nvme0n1
sudo bash ./install.sh --reinstall /dev/nvme0n1
```

## Első boot

1. LUKS: FIDO2 PIN, majd érintés. Kulcs nélkül kb. 10 mp után (⚠️ CI nem teszteli) jelszómező: recovery key.
   A recovery key kötőjeles; a boot prompt billentyűkiosztását ellenőrizd (magyar kiosztás a cél,
   a `-` jele eltérő billentyűn van amerikai és magyar kiosztásban, ezért a boot prompt kiosztását kövesd).
2. Belépés jelszóval, Wi-Fi beállítás. A Flatpak appok pár percen belül települnek (⚠️ CI nem teszteli):
   `journalctl -u firstboot-flatpak -f`
3. `sudo workstation-yubikey-setup` (közben tarts nyitva egy `sudo -i` shellt)
4. `PGP_KEY_URL=<a publikus OpenPGP kulcsod URL-je> workstation-gpg-setup`, majd ki- és bejelentkezés
5. YubiKey csere GPG alatt: `yk-switch`

### Ellenőrzőlista, mielőtt adat kerül a gépre

- [ ] boot mindkét YubiKey-jel és recovery key-jel
- [ ] login PIN-nel és jelszóval; sudo kulccsal és nélküle; `pkexec true`; zárolás kihúzáskor
- [ ] a keyring nem kér jelszót (Brave, VS Code)
- [ ] `gpg --card-status`, `ssh-add -L` (`cardno:` kulcs, az OpenPGP auth kulcs), mindkét kulccsal
- [ ] hang, mikrofon, Wi-Fi, Bluetooth, suspend/resume
- [ ] `sudo workstation-snapshot manual` és egy `workstation-rollback` próba
- [ ] `snap` nincs, `swapon --show` zramot mutat; `systemctl is-active earlyoom` → `active`

## VS Code (Flatpak)

Az integrált terminál a hoston fusson (`settings.json`):

```json
"terminal.integrated.profiles.linux": {
  "host zsh": { "path": "/usr/bin/flatpak-spawn", "args": ["--host", "--env=TERM=xterm-256color", "zsh", "-l"] }
},
"terminal.integrated.defaultProfile.linux": "host zsh"
```

A git aláírást a projekt nem állítja be. Flatpak alól a host gpg-je `flatpak-spawn --host gpg` wrapperrel érhető el.

## Bitwarden (Flatpak)

Az image tartalmazza a `com.bitwarden.desktop` Flatpakot és a polkit policyjét (`com.bitwarden.Bitwarden.unlock`;
ezt egy Flatpak nem tudja a hostra telepíteni). A vault saját üzemeltetésű szerveren van: az image nem állít be
szervercímet, fiókot vagy böngészőbővítményt.

1. A **saját szerver URL-jét belépés előtt** állítsd be az appban és minden böngészőbővítményben. Különben a kliens a
   gyártó felhőjéhez csatlakozik.
2. Brave: a bővítményt a Chrome Web Store-ból telepítsd. Az Ungoogled Chromium nem támogatja beépítetten a store-t:
   a [chromium-web-store](https://github.com/NeverDecaf/chromium-web-store) segítségével telepítsd. A frissítései
   félautomatikusak, figyeld a jelvényét.
3. **Mindkét** YubiKey-t regisztráld FIDO2 kétlépcsős belépésre. A recovery kódot és a mesterjelszót offline is
   őrizd meg, ne csak a vaultban.
4. Bővítmény: PIN-es feloldás, a böngésző újraindítása után mesterjelszóval.
5. A böngészők jelszómentését kapcsold ki.

A bővítmények közvetlenül a szerverrel beszélnek, az asztali app nélkül. A böngészők nem kapnak
`--talk-name=org.freedesktop.Flatpak` jogot (ezzel bármilyen parancsot futtathatnának a hoston), és native messaging
wrapper sincs, ezért a bővítmény a PIN-jével vagy a mesterjelszóval old fel, nem a YubiKey-jel az asztali appon át.

**Az appban a rendszerhitelesítéses feloldás (system unlock) opcionális.** A policy önmagában semmit nem kapcsol be: az appban
kell bekapcsolnod. A projekt PAM-beállításával a polkit **csak érintést kér, PIN-t nem**, így aki a feloldott
munkamenetedhez fér, bedugott kulccsal megnyithatja a vaultot. Mielőtt bekapcsolod, döntsd el, hogy ez elfogadható-e.

**A változás előtt telepített gépek:** a `firstboot-flatpak` nem fut újra, ezért kézzel telepítsd (a repó egy
klónjából):

```bash
sudo flatpak install --system flathub com.bitwarden.desktop
sudo install -o root -g root -m 0644 \
  overlay/usr/share/workstation/polkit/com.bitwarden.Bitwarden.policy \
  /usr/share/polkit-1/actions/com.bitwarden.Bitwarden.policy
```

Hardveres ellenőrzések: [TELEPITES.md](TELEPITES.md#81-bitwarden-nincs-ellenőrizve-) (még nincs ellenőrizve).

## Helyreállítás

**PAM hiba:** TTY (Ctrl+Alt+F3) jelszóval, `sudo workstation-yubikey-setup --disable`.

**Nem lehet belépni / sudo sem megy:** Live USB, majd
```bash
sudo cryptsetup open /dev/nvme0n1p3 cryptroot        # recovery key
sudo mount -o subvol=@ /dev/mapper/cryptroot /mnt
sudo sed -i '/# workstation-yubikey$/d' /mnt/etc/pam.d/{sudo,sudo-i,gdm-password,polkit-1}
```
(a nem létező fájlt hagyd ki a listából).

**Elrontott frissítés:** `ls /.snapshots`, `sudo workstation-rollback <név>`, reboot.
A `/boot` nincs a snapshotban: ha kell, válassz régebbi kernelt a GRUB menüben. A `pre-reinstall` snapshotnál a rollback a `/boot`-ot és az ESP-t is visszaállítja (rákérdez).

**YubiKey elveszett:** töröld a regisztrációját a LUKS-ból (`sudo systemd-cryptenroll /dev/nvme0n1p3` listázza
a slotokat, az elveszett kulcs slotját `--wipe-slot=N`-nel). Új kulcs regisztrálásához dugd be, majd futtasd:

```bash
sudo systemd-cryptenroll /dev/nvme0n1p3 --fido2-device=auto --fido2-with-client-pin=yes --fido2-with-user-presence=yes
```

Utána futtasd újra a `sudo workstation-yubikey-setup`-ot a PAM-leképezés frissítéséhez. ⚠️ Nincs tesztelve.

## Ismert korlátok

- Titkosítatlan `/boot`, Secure Boot nélkül: az ellopott, kikapcsolt gép adatai védettek,
  a boot lánc észrevétlen módosítása ellen nincs védelem.
- Hibernálás nincs (csak zram).
- A FIDO2 PIN számláló közös a LUKS és a login között; 8 hibás próbálkozás letiltja.
