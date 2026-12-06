# Telepítés lépésről lépésre (ThinkPad X1 Carbon Gen 7)

> **Állapot:** a telepítő (`install.sh`) és az első boot a CI-ban, QEMU virtuális gépen (`make test`,
> `make test-secureboot`) már lefutott, loop eszközön. Valódi laptopon még **nem** futott.
> Az első éles telepítés előtt ellenőrizd a ⚠️ jelű, hardverhez kötött pontokat.
> A telepítő interaktív ága (soros promptok, név, jelszavak, YubiKey-ciklusok, fejléc-mentés) nincs CI-ban futtatva.

A telepítő a **teljes céllemezt törli**. Nincs `dd`-zhető lemezkép: a Live USB-ről futó
`install.sh` particionál, titkosít és kicsomagolja a `rootfs.tar.zst`-t.

## Amire szükséged lesz

- 2 db YubiKey 5 (FIDO2), mindkettőn beállított FIDO2 PIN-nel
- 1 pendrive az Ubuntu 26.04 Desktop Live rendszerhez (min. 8 GB)
- 1 második pendrive **ext4 vagy exFAT** fájlrendszerrel a telepítő fájloknak (min. 4 GB)
- papír és toll a recovery key-hez, valamint egy offline tároló a LUKS fejléc mentéséhez
- lehetőleg hálózat (Wi-Fi vagy USB-C Ethernet), de a telepítéshez nem kötelező

## 1. Előkészítés egy másik gépen

### 1.1 YubiKey-ek FIDO2 PIN-je

Mindkét kulcson, egyenként (a `ykman` a `yubikey-manager` csomagban van):

```bash
ykman fido info                  # "PIN is set" vagy "PIN is not set"
ykman fido access change-pin     # ha nincs PIN: beállítja; ha van: módosítja
```

- **Soha ne futtass `ykman fido reset`-et**: a kulcs összes FIDO2 hitelesítő adatát törli.
- A PIN számláló **8 hibás** próbálkozás után letilt, és ez a számláló közös a lemezfeloldás és a login között.
- Válassz olyan PIN-t, amit a boot prompton gond nélkül begépelsz. A kiosztás magyar, de csak betűk és számok legyenek benne, ékezet nélkül.

### 1.2 Telepítő fájlok a második pendrive-ra

Egy friss `make rootfs` (vagy a GitHub workflow „ubuntu-workstation-rootfs” artifactja) után másold
az `output/` mappából **csak ezeket**:

```
rootfs.tar.zst   install.sh   selftest.sh   packages.manifest   SHA256SUMS
```

A `test.img` és a `recovery.key` **ne** kerüljön a pendrive-ra: ezek csak a teszthez kellenek.

Ellenőrzés a pendrive-on:

```bash
cd /media/$USER/<PENDRIVE>
sha256sum -c SHA256SUMS          # minden sor: OK
```

### 1.3 Ubuntu 26.04 Live USB

Töltsd le az Ubuntu 26.04 Desktop ISO-t, ellenőrizd a checksumját, és írd fel az első
pendrive-ra (például a Startup Disk Creator vagy a `dd` segítségével, ez az ISO-ra vonatkozik, nem a mi image-ünkre).

## 2. A laptop előkészítése

1. **Firmware frissítése:** ha még a régi rendszer fut, `fwupdmgr refresh && fwupdmgr update`. Később is megteheted.
2. **Távolíts el minden lemezt, amit meg akarsz tartani**; a cél a belső NVMe.
3. **BIOS (F1 a Lenovo logónál):**
   - UEFI boot legyen beállítva (CSM/Legacy kikapcsolva, ha van ilyen opció).
   - A Secure Boot állapota maradjon, ahogy van. A rendszer Secure Boot nélkül is indul, az aláírt shim/GRUB lánc ettől még telepítve lesz.

## 3. Bootolás a Live USB-ről

1. Dugd be a Live USB-t, kapcsold be a gépet, a Lenovo logónál nyomd az **F12**-t, és válaszd az USB-t (**UEFI**).
2. Válaszd a „Try Ubuntu” lehetőséget, **ne telepíts**.
3. **Állítsd a billentyűzetet magyarra** (Settings → Keyboard → Input Sources: Hungarian).
   A recovery key visszagépelésénél a `-` helye így ugyanaz lesz, mint a boot prompton.
4. Csatlakozz a hálózathoz (opcionális).
5. Nyiss egy terminált (Ctrl+Alt+T).

### 3.1 Szükséges eszközök a Live rendszerben ⚠️

Az `install.sh` ellenőrzi ezeket, és az első hiányzót név szerint jelzi:
`sfdisk wipefs blkdiscard cryptsetup mkfs.vfat mkfs.ext4 mkfs.btrfs btrfs tar zstd blkid lsblk findmnt`.
Ha valami hiányzik (hálózat kell hozzá):

```bash
sudo apt update
sudo apt install cryptsetup btrfs-progs dosfstools zstd
```

## 4. A céllemez azonosítása

```bash
lsblk -o NAME,SIZE,MODEL,SERIAL,TRAN
```

Az X1 Carbon Gen 7 belső NVMe-je általában `/dev/nvme0n1`. Ellenőrizd a **méretet és a modellt**,
és jegyezd meg a **sorozatszámot (SERIAL)**: a telepítő ezt kéri vissza megerősítésként.
A két pendrive `sda`/`sdb` néven, `usb` TRAN értékkel látszik. Ezeket **ne** válaszd.

## 5. Telepítés

Dugd be a második pendrive-ot (a fájlkezelő felcsatolja), majd:

```bash
cd /media/$USER/<PENDRIVE>       # a pendrive neve; ls /media/$USER/ megmutatja
sudo bash ./install.sh /dev/nvme0n1
```

(exFAT-on nincs futtatási jog, ezért kell a `bash ./install.sh` forma.)

A telepítő lépései és amit kér:

| # | A képernyőn | Teendő |
|---|---|---|
| 1 | `Verifying checksum...` | automatikus; hiba esetén megáll, ilyenkor másold újra a fájlokat |
| 2 | lemez táblázat, majd `EVERYTHING ON /dev/nvme0n1 WILL BE ERASED.` és `Type '<SERIAL>' to continue:` | gépeld be a sorozatszámot pontosan, ahogy kiírja |
| 3 | `Hostname:` | kisbetű, szám, kötőjel (pl. `x1c7`) |
| 4 | `Username:` | kisbetűs felhasználónév (pl. `user`) |
| 5 | `== partitioning`, `== encryption`, `== filesystems`, `== extracting root filesystem` | várj; a kicsomagolás néhány percig tart |
| 6 | `Set the login password for <user>` → `New password:` / `Retype new password:` | **hosszú** jelszó: ez a login, a TTY és a YubiKey nélküli sudo jelszava |
| 7 | `Plug in ONLY YubiKey #1 and press Enter.` | csak az 1. kulcs legyen bedugva, Enter |
| 8 | `Please enter security token PIN:` | az 1. kulcs FIDO2 PIN-je |
| 9 | a kulcs villog (`confirm presence`) | érintsd meg; előfordulhat, hogy **kétszer** kéri ⚠️ |
| 10 | `Plug in ONLY YubiKey #2 and press Enter.` | húzd ki az 1.-t, dugd be a 2.-at, Enter, majd PIN és érintés |
| 11 | `RECOVERY KEY: write it down...`, utána egy 8×8 karakteres, kötőjeles kulcs | **írd le papírra**, karakterre pontosan |
| 12 | `Now type the recovery key back...` → `UNPLUG EVERY YUBIKEY, then press Enter.` → `Enter passphrase for /dev/nvme0n1p3:` | **húzd ki mindkét YubiKey-t**, majd gépeld vissza a kulcsot; csak a begépelt kulcs mehet át az ellenőrzésen; addig kéri, amíg nem egyezik |
| 13 | `== initrd and bootloader` | várj (dracut, grub-install, update-grub) |
| 14 | `LUKS header backup: .../luks-header-<host>.img` | a fejléc a pendrive-ra kerül, ha a telepítő onnan fut; hiba esetén csak figyelmeztetés jelenik meg |
| 15 | `Installation finished.` | kész |

Ha egy kulcs felvétele nem sikerül (`Enrollment failed...`), ellenőrizd a kulcsot és a PIN-t, majd
Enter: a telepítő újrapróbálja. Hiba esetén a telepítő leállítja a folyamatot, és lebont minden csatolást
és mappinget. Ilyenkor a teljes `install.sh` nyugodtan újraindítható.

### 5.1 Telepítés után, még a Live rendszerben

1. A pendrive-on lévő `luks-header-<host>.img` fájlt vidd **offline tárolóra**, a recovery key-től
   **külön helyre**, majd töröld a pendrive-ról.
2. Állítsd le a gépet, és húzd ki mindkét pendrive-ot.

## 6. Első boot

1. **GRUB menü** (3 mp): az alapértelmezett bejegyzés indul.
2. **Lemezfeloldás:**
   - YubiKey-jel: dugd be bármelyik kulcsot, add meg a **FIDO2 PIN**-t, majd érintsd meg a kulcsot.
   - Kulcs nélkül kb. **10 mp** után (⚠️ CI nem teszteli) jelszómező jelenik meg: írd be a **recovery key**-t.
   - A boot prompt kiosztása magyar; a recovery key kötőjele a magyar `-` billentyű. ⚠️ Ezt az első bootnál ellenőrizd.
3. **GDM:** lépj be a felhasználóval és **jelszóval** (a YubiKey login még nincs beállítva).
4. **Wi-Fi beállítása.** Az alkalmazások (Flatpak) pár percen belül maguktól települnek (⚠️ CI nem teszteli):
   ```bash
   journalctl -u firstboot-flatpak -f
   ```

## 7. YubiKey és GPG beállítása

1. Nyiss egy terminált, és **tarts nyitva egy root shellt** a teljes lépés alatt:
   ```bash
   sudo -i
   ```
2. Egy **másik** terminálban:
   ```bash
   sudo workstation-yubikey-setup
   ```
   Kéri, hogy csak az 1. kulcsot dugd be, majd csak a 2.-at, végül ismét az 1.-et. Mindkettőt teszteli (érintés, majd PIN + érintés),
   és csak siker esetén módosítja a PAM-ot. Utána teszteld:
   ```bash
   sudo -k; sudo true       # kulccsal: érintés; kulcs nélkül: jelszó
   pkexec true              # polkit ablak
   ```
   Húzd ki a kulcsot: a képernyőnek le kell zárulnia. Oldd fel jelszóval, majd PIN + érintéssel is.
3. Csak ha minden működik, zárd be a root shellt.
4. GPG és SSH (a saját felhasználóddal, **nem** sudo-val):
   ```bash
   PGP_KEY_URL=<a publikus OpenPGP kulcsod URL-je> workstation-gpg-setup
   ```
   A szkript `PGP_KEY_URL` nélkül nem indul el: alapértelmezett kulcs nincs, mindig a sajátod URL-jét add meg.
   Ez telepíti a Homebrew-t és a `~/.Brewfile` tartalmát, beállítja a gpg-agentet SSH támogatással, és importálja a publikus kulcsot.
   A végén jelentkezz ki és be.
5. Ha a másik YubiKey-re váltasz GPG alatt: `yk-switch`.

## 8. Ellenőrzőlista, mielőtt adat kerül a gépre

- [ ] boot az 1. YubiKey-jel, a 2. YubiKey-jel, és recovery key-jel (kulcs nélkül)
- [ ] login PIN-nel és jelszóval; sudo kulccsal és nélküle; `pkexec true`; zárolás kihúzáskor
- [ ] egy üres vagy hibás PIN a GDM-ben nem fogyaszt váratlanul FIDO2 próbálkozást ⚠️ (`ykman fido info`)
- [ ] a keyring nem kér jelszót (Brave, VS Code)
- [ ] `gpg --card-status`, `ssh-add -L` (RSA és PIV 9A ecdsa), mindkét kulccsal
- [ ] hang, mikrofon, Wi-Fi, Bluetooth, suspend/resume
- [ ] `sudo workstation-snapshot manual` és egy `workstation-rollback` próba
- [ ] `snap` nincs, `swapon --show` zramot mutat
- [ ] TTY (Ctrl+Alt+F3): magyar kiosztás, belépés jelszóval

## 9. Hardveres teszt napló

Az első futás a célgépen (ThinkPad X1 Carbon Gen 7), 2026-12-05/06. Ez a futás eltér a fenti útmutatótól:
a rendszer a futó Ubuntuból (nem Live USB-ről) települt egy USB-C boxban lévő NVMe-re, majd az NVMe a
laptopba került. Csak egy YubiKey állt rendelkezésre, ezért a telepítőt és a `workstation-yubikey-setup`
szkriptet helyi, egykulcsos teszt-módosítással futtattuk, ez nincs a repóban. A kétkulcsos ágak
hardveren nincsenek ellenőrizve.

| Pont | Eredmény |
|---|---|
| Interaktív telepítő (egy kulccsal) | lefutott; a recovery key visszagépelése rendben; a LUKS header mentés az `install.sh` mellé került |
| LUKS feloldás YubiKey-jel (PIN + érintés) | rendben, újraindítás után is |
| Boot a recovery key-jel (YubiKey nélkül) | rendben (a kulcs begépelhető volt a promptnál és a gép elindult; a prompt előtti késleltetés és a kötőjelhez használt kiosztás nincs rögzítve) |
| Boot a 2. kulccsal, `yk-switch` | nem tesztelt ⚠️ (nincs 2. kulcs) |
| Billentyűzetkiosztás a LUKS-kérdésnél | nem ellenőrzött ⚠️ |
| `sudo` kulccsal | rendben (érintés-kérés) |
| GDM belépés kulccsal, zárolás kihúzáskor | rendben (a karbantartó jelzése) |
| `pkexec` / polkit kulccsal | javítás után rendben: a helper drop-inben a random eszközök is kellenek (lásd lent) |
| `gpg --card-status`, `ssh-add -L` | rendben: az OpenPGP auth kulcs (RSA) és a PIV 9A (ecdsa) is listázva; GitHub SSH belépés működik (hogy melyik kulcs írt alá, nem ellenőriztük) |
| Wi-Fi | rendben (kb. fél napja használatban) |
| Bluetooth fejhallgató (Beats Solo 4): hang és a fejhallgató mikrofonja | rendben |
| Beépített mikrofon, kamera és hangszóró | rendben |
| Első boot Flatpak telepítés | rendben (az alkalmazások települtek és használhatók) |
| Suspend/resume (`systemctl suspend` és a fedél lecsukása) | rendben (hogy ébredés után mi lett ellenőrizve, nincs rögzítve) |
| Snapshotok: `workstation-snapshot manual` és az apt hook | rendben (a `…-manual` kérésre létrejött; `apt install` után `…-apt` snapshot keletkezett) |
| `workstation-rollback` | rendben (a snapshot után létrehozott jelölőfájl a rollback és az újraindítás után eltűnt) |
| Keyring kérdések (Brave, VS Code) | rendben (nem kér jelszót) |
| A telepítőt futtató gép UEFI boot bejegyzései | előtte/utána nem hasonlítva ⚠️ |

Talált hibák:
- A `pkexec` binárist nem tartalmazta a kép: a csomaglistában csak a `polkitd` volt. Javítva a `pkexec` csomag hozzáadásával.
- A polkit helper nem tudta használni a kulcsot: `PrivateDevices=no` és `DevicePolicy=strict` mellett a drop-in csak a `/dev/null`-t és a hidraw-t engedte, ezért a `pam_u2f` nem tudta olvasni a `/dev/urandom`-ot a challenge-hez (`set_cdh: Failed to generate challenge`). Javítva: `DeviceAllow=/dev/urandom r` és `/dev/random r` a drop-inben. A `pam_u2f` `debug` opciója a helper socketjére ír, és lefagyasztja az ablakot; naplóhoz használj `debug_file=` opciót egy már létező fájllal.
- Megszakított telepítőfutás után a cél csatolva maradt és a `/dev/mapper/cryptroot` nyitva; mindkettőt kézzel kellett felszabadítani. Sikeres futás végén a takarítás `remove ioctl on cryptroot failed: Device or resource busy` hibát írt, és a mappinget ekkor is kézzel kellett lezárni. A telepítő takarítását javítani kell (udev settle, a lezárás újrapróbálása).

## Ha valami elromlik

Lásd a [README](README.md) „Helyreállítás” részét: PAM hiba, kizárás, elrontott frissítés, elveszett YubiKey.
