# Telepítés lépésről lépésre (ThinkPad X1 Carbon Gen 7)

> **Állapot:** a telepítő (`install.sh`) és az első boot a CI-ban, QEMU virtuális gépen (`make test`,
> `make test-secureboot`) már lefutott, loop eszközön. Valódi laptopon még **nem** futott.
> Az első éles telepítés előtt ellenőrizd a ⚠️ jelű, hardverhez kötött pontokat.
> A telepítő interaktív ága (soros promptok, név, jelszavak, YubiKey-ciklusok, fejléc-mentés) nincs CI-ban futtatva.

A telepítő a **teljes céllemezt törli**. Nincs `dd`-zhető lemezkép: a Live USB-ről futó
`install.sh` particionál, titkosít és kicsomagolja a `rootfs.tar.zst`-t.

## Amire szükséged lesz

- 2 db YubiKey 5 (FIDO2), mindkettőn beállított FIDO2 PIN-nel
- **Egy pendrive-os módszer:** egy 16 GB-os vagy nagyobb pendrive (lásd a következő fejezetet), **vagy kétpendrive-os módszer:**
  - 1 pendrive az Ubuntu 26.04 Desktop Live rendszerhez (min. 8 GB)
  - 1 második pendrive **ext4 vagy exFAT** fájlrendszerrel a telepítő fájloknak (min. 4 GB)
- papír és toll a recovery key-hez, valamint egy offline tároló a LUKS fejléc mentéséhez
- lehetőleg hálózat (Wi-Fi vagy USB-C Ethernet), de a telepítéshez nem kötelező

## Egy pendrive-os módszer (egyetlen 16 GB-os pendrive)

A `scripts/make-usb.sh` **egyetlen** pendrive-ot készít: a módosítatlan, aláírással ellenőrzött Ubuntu 26.04.1 Desktop Live ISO-t,
mellé egy `WSPAYLOAD` nevű ext4 partíciót a telepítő fájlokkal. A kétpendrive-os módszer továbbra is működik, a következő
fejezetek azt írják le.

> ⚠️ A scriptet lemezkép-fájlon és QEMU-ban teszteltük (lásd „Mit teszteltünk”). Valódi `--device` írás és a laptopon való
> boot még **nincs** ellenőrizve.

### A pendrive elkészítése (egy másik Linux gépen)

1. Készítsd el vagy töltsd le a payloadot (`make rootfs`, vagy az `ubuntu-workstation-rootfs` CI artifact). A script alapból az
   `output/` mappát olvassa, vagy a `--from MAPPA` megadottat. Pontosan ezt az öt fájlt másolja: `rootfs.tar.zst install.sh selftest.sh packages.manifest SHA256SUMS`
   (a `test.img`, `recovery.key`, `test-install.sh` soha). A letöltött artifactot adatként kezeli: `sha256sum`-mal ellenőrzi, soha nem futtatja.
2. Szükséges eszközök a build gépen: `curl gpg sha256sum sfdisk mkfs.ext4 debugfs e2fsck dd lsblk findmnt blockdev cmp`
   (csomagok: `curl gnupg fdisk e2fsprogs util-linux`). A script bármi előtt kiírja, ha valami hiányzik.
3. Azonosítsd a pendrive-ot: `lsblk -o NAME,SIZE,MODEL,SERIAL,TRAN,RM`. **Teljes USB lemez** legyen (pl. `/dev/sdb`, nem `/dev/sdb1`).
4. Írd fel (ez a pendrive-ot **törli**; root csak ehhez a lépéshez kell):
   ```bash
   sudo bash scripts/make-usb.sh --device /dev/sdX
   ```
   A script letölti az `ubuntu-26.04.1-desktop-amd64.iso`-t (a `cache/` mappába, ami git-ignorált; megszakadt letöltés folytatható), ellenőrzi a
   `SHA256SUMS.gpg` aláírást a rögzített Ubuntu CD Image aláíró kulccsal (`8439 38DF 228D 22F7 B374 2BC0 D94A A3F0 EFE2 1092`), majd az ISO checksumját az aláírt listával
   **és** a scriptben rögzített értékkel. Bármilyen eltérésnél leáll; kihagyó kapcsoló nincs. Ezután kiírja a pendrive adatait (típus, sorozatszám, méret, partíciók),
   és megkéri, hogy gépeld be a teljes eszköz-útvonalat. `--yes` kapcsoló nincs.
   Elutasítja: a partíciót, a nem USB vagy nem cserélhető lemezt, a futó rendszer lemezét, a csatolt vagy használatban lévő lemezt, és a túl kicsi pendrive-ot
   (ISO + payload + 512 MiB tartalék). Írás után mindent visszaolvas a pendrive-ról, és ellenőrzi az ISO adatot, a partíciós táblát és a payload checksumokat.
5. Pendrive nélküli próba: `scripts/make-usb.sh --image cache/usb.img` (nem kell root; ugyanaz az elrendezés, alapból 15 GB-os ritka fájl) vagy `make usb-image`.
6. Meglévő pendrive vagy lemezkép ellenőrzése bármikor: `sudo bash scripts/make-usb.sh --check --device /dev/sdX` (vagy `--check --image FÁJL`).

### Csak a payload cseréje

Új `make rootfs` után:

```bash
sudo bash scripts/make-usb.sh --update-payload --device /dev/sdX
```

Csak a script által készített pendrive-on működik (4 partíció, a 4. címkéje `WSPAYLOAD`, a rögzített ISO). Egy `luks-header-*.img` fájlt soha nem töröl
csendben: ha van ilyen a pendrive-on, megáll, és szól, hogy előbb vidd el. Bármilyen ismeretlen fájlnál is megáll.

### Elrendezés és partíciós tábla

Az ISO hibrid lemezkép saját GPT-vel: az 1. partíció az ISO9660, a 2. az EFI image, a 3. egy 300 KiB-os rés. Nagyobb pendrive-ra írva a backup GPT nem a lemez
végén van, ezért a script áthelyezi (`sfdisk --relocate gpt-bak-std`), és hozzáfűzi a 4. partíciót (`WSPAYLOAD`, ext4, 1 MiB-re igazítva, a pendrive végéig).
Csak a védő MBR mérete és a GPT szektorok változnak; az ISO adat és a boot kód bájtra azonos (a script írás után ellenőrzi).

### A pendrive használata

1. Bootold a pendrive-ot a laptopon (UEFI, **F12**). Az Ubuntu boot menüje elindítja a live rendszert. Ha megnyílik az Ubuntu telepítő ablak, zárd be, és válaszd
   a **Try Ubuntu** lehetőséget. **Ne telepíts.**
2. Állítsd a billentyűzetet magyarra, és nyiss terminált (lásd lent a 3. fejezetet).
3. Csatold a payload partíciót, és onnan futtasd a telepítőt (az `install.sh` minden eszköze szerepel a desktop ISO csomagjegyzékeiben:
   `cryptsetup`, `btrfs-progs`, `dosfstools`, `zstd`, `fdisk`, `util-linux`, `e2fsprogs`, `tar`):
   ```bash
   findmnt -no TARGET -S LABEL=WSPAYLOAD || { sudo mkdir -p /mnt/ws && sudo mount -o rw /dev/disk/by-label/WSPAYLOAD /mnt/ws; }
   cd "$(findmnt -no TARGET -S LABEL=WSPAYLOAD)"        # /media/ubuntu/WSPAYLOAD, ha az asztal csatolta, különben /mnt/ws
   sha256sum -c SHA256SUMS
   lsblk -o NAME,SIZE,MODEL,SERIAL,TRAN                 # a céllemez azonosítása; a pendrive TRAN=usb
   sudo bash ./install.sh /dev/nvme0n1
   ```
   A telepítő véletlenül sem választhatja a pendrive-ot: elutasítja a csatolt lemezt (a pendrive csatolva van), és a 20 GiB-nál kisebbet (egy 16 GB-os pendrive az).
   Nagyobb pendrive-ot is véd a „használatban van” ellenőrzés és a sorozatszámos megerősítés.
4. Folytasd az 5. fejezet promptjaival. A LUKS fejléc mentés az **`install.sh` mellé**, azaz a `WSPAYLOAD` partícióra kerül.
5. Telepítés után, ugyanabban a Live munkamenetben: másold a `luks-header-<host>.img` fájlt **offline tárolóra** (ne a recovery key mellé), majd töröld a pendrive-ról
   (`sudo rm`). A flash memóriát fájltörléssel nem lehet megbízhatóan törölni: a pendrive-ot kezeld érzékenyként, amíg a `make-usb.sh --device` teljesen újra nem írja.

### Mit teszteltünk

Automatikusan (lemezkép-fájlon, root nélkül): az aláírás- és checksum-ellenőrzés, a tábla áthelyezése, az ISO adat egyezése a tábla kivételével, a payload visszaolvasása,
az `--update-payload`, az elutasítások (módosított payload, hiányzó fájl, LUKS fejléc a pendrive-on, idegen lemezkép, hibás rögzített értékek), és a lemezkép QEMU/OVMF-es
USB-boot-ja Secure Boot nélkül és azzal, mindkettő kétszer (`make test-usb`, `make test-usb-secureboot`). Minden boot 8 percig futott: a firmware elindította a pendrive-ot,
a GRUB és a kernel futott, és az Ubuntu boot képernyő látszott (képernyőképek a `cache/shots` mappában); a partíciós tábla minden boot előtt és után azonos volt, és a
`make-usb.sh --check` utána hibátlan. KVM nélkül a live asztal ennyi idő alatt **nem** áll fel, ezért a tesztek nem mutatják az asztalt és a csatolt `WSPAYLOAD`-ot.
Nincs ellenőrizve: valódi pendrive írása (`--device`, az eszköz-elutasítások is, mert ezekhez valódi USB lemez kell), valódi pendrive boot-ja a laptopon,
a `WSPAYLOAD` csatolása és az `install.sh` futtatása a live rendszerben, és hogy a live munkamenet valódi hardveren békén hagyja-e a partíciós táblát
(QEMU-ban minden boot előtt és után összehasonlítottuk).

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

### 1.2 Telepítő fájlok a második pendrive-ra (csak a kétpendrive-os módszernél)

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

### 1.3 Ubuntu 26.04 Live USB (csak a kétpendrive-os módszernél)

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

Az egy pendrive-os módszernél már a `WSPAYLOAD` mappában vagy (lásd fent). A kétpendrive-os módszernél dugd be a második pendrive-ot (a fájlkezelő felcsatolja), majd:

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
   Ez telepíti a Homebrew-t és a Brewfile tartalmát (`~/.Brewfile`, vagy `~/Brewfile`, ha az van; ha egyik sincs, az image Brewfile-ja másolódik `~/.Brewfile` néven), beállítja a gpg-agentet SSH támogatással, és importálja a publikus kulcsot.
   A végén jelentkezz ki és be.
5. Ha a másik YubiKey-re váltasz GPG alatt: `yk-switch`.

   Az agent megtartja a systemd socket-aktiválást; a `~/.config/systemd/user/{gpg-agent,dirmngr}.service.d/brew.conf` drop-inok a Homebrew GnuPG-t indítják.
   Ismert jelenség: a VS Code Dev Containers a sandbox saját 2.4-es `gpg-agent`jét indíthatja el, ha a hoston nem fut agent, és az átveszi a socketeket.
   Helyreállítás:
   ```bash
   pkill -f 'gpg-agent --homedir'; systemctl --user restart gpg-agent.socket gpg-agent-ssh.socket gpg-agent-extra.socket gpg-agent-browser.socket
   ```

## 8. Ellenőrzőlista, mielőtt adat kerül a gépre

- [ ] boot az 1. YubiKey-jel, a 2. YubiKey-jel, és recovery key-jel (kulcs nélkül)
- [ ] login PIN-nel és jelszóval; sudo kulccsal és nélküle; `pkexec true`; zárolás kihúzáskor
- [ ] egy üres vagy hibás PIN a GDM-ben nem fogyaszt váratlanul FIDO2 próbálkozást ⚠️ (`ykman fido info`)
- [ ] a keyring nem kér jelszót (Brave, VS Code)
- [ ] `gpg --card-status`, `ssh-add -L` (`cardno:` kulcs, az OpenPGP auth kulcs), mindkét kulccsal
- [ ] hang, mikrofon, Wi-Fi, Bluetooth, suspend/resume
- [ ] `sudo workstation-snapshot manual` és egy `workstation-rollback` próba
- [ ] `snap` nincs, `swapon --show` zramot mutat; `systemctl is-active earlyoom` → `active`
- [ ] TTY (Ctrl+Alt+F3): magyar kiosztás, belépés jelszóval

### 8.1 Bitwarden (nincs ellenőrizve ⚠️)

Beállítás: [README](README.md#bitwarden-flatpak). Ezek közül még egyik sem futott a gépen:

- [ ] `pkaction --action-id com.bitwarden.Bitwarden.unlock --verbose` kimenete: `implicit active: auth_self` ⚠️
- [ ] az app elindul, és belép a saját szerverre, mindkét YubiKey-jel külön-külön ⚠️
- [ ] opcionális: az appban a rendszerhitelesítéses feloldás érintéssel működik, kulcs nélkül pedig jelszóval ⚠️
- [ ] az automatikus kitöltés működik a Brave-ben és az Ungoogled Chromiumban, bezárt asztali appal ⚠️
- [ ] kikapcsolt VPN mellett a már bejelentkezett kliens is mutatja a bejegyzéseket ⚠️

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

## 10. Újratelepítés az adatok megtartásával (`install.sh --reinstall`)

Akkor használd, ha egy már telepített gépet új rootfs-re akarsz vinni (pl. új kiadás vagy javított kép), **a `/home` törlése nélkül**.
Csak a gyökér subvolume (`@`) cserélődik. Megmarad: a LUKS konténer az összes kulcsslottal (YubiKey-k, recovery key), a partíciós tábla,
valamint a `@home`, `@flatpak`, `@log`, `@snapshots` subvolume. A kernel, az initrd és a GRUB a `/boot`-ban és az ESP-n újra létrejön.
A tiszta telepítés (1–8. fejezet) üres vagy már nem kellő lemezre való; az újratelepítés visszautasítja azt a lemezt, amelynek az elrendezése eltér (nincs kényszerítő kapcsoló).

### 10.1 Mindig dry-runnal kezdd

Bootold a pendrive-ot, csatold a `WSPAYLOAD`-ot, és futtasd (cseréld az eszközt; az `lsblk -o NAME,SIZE,MODEL,SERIAL` azonosítja):

```bash
sudo bash ./install.sh --reinstall --dry-run /dev/nvme0n1
```

A lemezt úgy oldod fel, mint bootkor: FIDO2 PIN és érintés, vagy a recovery key beírása a jelszóprompton. A dry-run semmit nem ír:
a LUKS mapping csak olvasható, a partíciók csak olvashatóra vannak állítva (`blockdev --setro`, utána visszaállítva), a fájlrendszerek csak olvashatóan csatoltak.
Kiírja a tervet: elrendezés, LUKS UUID, subvolume-ok, szabad hely és a plusz lemezhasználat (a régi gyökér egy snapshotban marad), a felhasználó (UID, GID, csoportok), mi kerül átvitelre,
a régi és az új kiadás, valamint a **„nem vittük át” jelentést** (kézzel telepített csomagok, amelyek nincsenek a `packages.manifest`-ben, és az eredeti telepítéstől eltérő `/etc` fájlok). A jelentés csak tájékoztat; semmit nem telepít helyetted.
Az éles futás kérdés előtt ugyanezt a tervet írja ki.

### 10.2 Az éles futás

```bash
sudo bash ./install.sh --reinstall /dev/nvme0n1
```

Begépelt megerősítések (nincs `--yes`): az eszköz útvonala, majd a felhasználónév. További megerősítés: `battery`, ha a gép nincs hálózati áramon,
és `downgrade`, ha az új kiadás régebbi a telepítettnél. Semmi nem írja ki a recovery key-t vagy jelszót.

A sorrend:
1. Előellenőrzés: elrendezés, szabad hely (kicsomagolt rootfs + 2 GiB, amíg a régi gyökér még megvan), pontosan egy normál felhasználó, nincs beágyazott subvolume `@`-ban, az `SHA256SUMS` ellenőrzése.
2. A régi gyökérről csak olvasható snapshot: `@snapshots/<ÉÉÉÉHHNN-ÓÓPPMM>-pre-reinstall`, benne a `/boot` és az ESP tar mentése (`var/lib/workstation/pre-reinstall/`), mellette egy állapotfájl.
3. Az új gyökér `@.new` néven épül: az adat-subvolume-ok sosem csatolódnak írhatóan, a `/boot`-hoz és az ESP-hez nem nyúl. A felhasználó ugyanazzal a névvel, UID-del, GID-del, shellel, csoportokkal, sub-UID/GID tartományokkal és jelszó-hash-sel jön létre újra (a `passwd`, `shadow`, `group` nem másolódik), az alábbi lista átkerül, a YubiKey PAM beállítás újra érvényesül, ha be volt kapcsolva, az initrd-k elkészülnek, a gyökér ellenőrzésre kerül.
4. Kritikus szakasz (rövid): `@` → `@.old`, `@.new` → `@`, a `/boot` cseréje, GRUB telepítése (removable útvonal és NVRAM bejegyzés), a boot lánc ellenőrzése. Ha itt bármi elromlik, a script magától visszaállít, és kiírja a pontos helyreállító parancsokat.
5. Az `@.old` törlődik. A snapshot marad.

Átvitelre kerül: `/etc/machine-id`, `/etc/hostname`, `/etc/ssh/ssh_host_*`, a NetworkManager rendszerkapcsolatok, `/var/lib/bluetooth`, az AccountsService felhasználói fájl és ikon, `/etc/u2f_mappings`,
a felhasználó systemd linger fájlja és a `/var/lib/NetworkManager/secret_key`. Újragenerálódik: fstab, crypttab, `/etc/default/grub.d/95-luks.cfg`, hosts, resolv.conf és minden más az `/etc`-ben.
Nem kerül át: a kézzel módosított többi `/etc` fájl és a további apt csomagok (lásd a jelentést; csináld újra), a YubiKey állapotkönyvtár (újraépül).
Jó tudni: a home-ban lévő `dconf` felhasználói beállítások felülírják az új rendszer alapértékeit, ezért néhány új alapérték nem látszik. A Homebrew a home-ban van, és nem épül újra új kiadásra.
**A reinstall előtt készült snapshotok utána nem illenek a `/boot`-hoz.** Csak a `pre-reinstall` snapshothoz tartozik megfelelő `/boot` és ESP mentés, és a `workstation-rollback` ezt visszaállítja (előtte rákérdez).

### 10.3 Újratelepítés után: első boot ellenőrzőlista

Legyen kéznél a recovery key: a Live ISO nem biztos, hogy tudja használni a FIDO2 tokent (a valódi pendrive-on nem igazolt), és minden kulcsos feloldáshoz PIN és érintés kell.
- [ ] boot, feloldás YubiKey-jel (PIN + érintés), és egyszer a recovery key-jel is
- [ ] belépés jelszóval, és kulccsal + PIN-nel; `sudo true` kulccsal és anélkül; `pkexec true`; zárolás a kulcs kihúzásakor
- [ ] a `systemctl --failed` üres; a `journalctl -u firstboot-flatpak` sikeres vagy idempotens futást mutat (a szolgáltatás újrafuttatása biztonságos)
- [ ] a Wi-Fi új jelszó nélkül csatlakozik; a Bluetooth eszközök párosítva maradtak; az SSH host kulcs változatlan (`ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub`)
- [ ] a `/home`-ban lévő fájlok és beállítások épek

### 10.4 Ha elromlik vagy rossz az eredmény

- Hiba a csere előtt: a script törli az `@.new`-t és a snapshotot; a rendszer pontosan olyan, mint előtte.
- Hiba a kritikus szakaszban: magától visszaállít. Ha ez is hibázik, parancsokat ír ki; a Live USB-ről a `sudo bash ./install.sh --reinstall --recover /dev/nvme0n1` az állapotfájlból állít vissza (új reinstallt nem indít, amíg `@.new`, `@.old` vagy befejezetlen állapot létezik).
- A reinstall lefutott, de az új rendszer nem bootol vagy rossz: Live USB-ről `sudo bash ./install.sh --reinstall --undo /dev/nvme0n1`. Kiírja a tervét, ugyanazt a két megerősítést kéri, a snapshotból újra `@` lesz (a hibás gyökér `@broken-<idő>` néven megmarad), a `/boot` és az ESP a tarokból visszaáll, és ellenőrzi a boot láncot. Elutasít, ha a snapshot már nincs meg. A reinstall óta a `@home`-ban módosított fájlok módosítva maradnak.
- Ha az új rendszer bootol, de a régi gyökeret akarod: `sudo workstation-rollback <idő>-pre-reinstall` (a `/boot` és az ESP visszaállítására válaszolj igennel).

### 10.5 Takarítás

A `pre-reinstall` snapshotot tartsd meg, amíg egy ideig használtad az új rendszert (egy hét normál használat ésszerű alap). Annyi helyet foglal, amennyi az `@`-ban azóta változott. Utána töröld az állapotfájlával együtt (ez az undo lehetőséget is megszünteti):

```bash
sudo btrfs subvolume delete /.snapshots/<ÉÉÉÉHHNN-ÓÓPPMM>-pre-reinstall && sudo rm -f /.snapshots/<ÉÉÉÉHHNN-ÓÓPPMM>-pre-reinstall.state
sudo btrfs subvolume list / | grep broken    # az --undo vagy a rollback után maradt @broken-* gyökér; ugyanígy töröld a top szintről
```

### 10.5a A home átvitele másik gépre

Az újratelepítés ugyanazon a gépen megtartja az `@home`-ot. Ha az adataidat másik (új) gépre viszed, lásd [MIGRACIO.md](MIGRACIO.md).

### 10.6 Mi van tesztelve

A `make test-reinstall` (sudo és privilegizált konténer kell; KVM nélkül hosszú) telepít egy v1-et, jelölőket tesz minden subvolume-ba, és ellenőrzi: a dry-run egyetlen bájtot sem változtat a képen; elrendezés-, szabad hely- és nem-loop elutasítás; a beinjektált hibák (snapshot után, csere előtt, átnevezés után, a `/boot` másolása után) után a `/boot`, az ESP, az adat-subvolume-ok és a LUKS fejléc olyan, mint előtte (az A fázis hibáinál a `/boot` és az ESP partíció akár bitre azonos); `--recover`; az éles reinstall (LUKS fejléc, UUID-k és partíciós tábla azonos; az adat-subvolume-ok azonosak egy út, tulajdonos, jogosultság és tartalom manifest szerint; v2 jelölő az új `@`-ban; a snapshot a v1-et tartalmazza; a felhasználó UID, GID, csoportjai és hash-e; az átvitt fájlok); `--undo`. Utána QEMU/OVMF bootok: az újratelepített rendszer Secure Boottal és anélkül, rollback a valódi `workstation-rollback`-kel és utána boot (v1 jelölő, a `/boot` azonos a mentéssel), a visszavont kép, és a hiba utáni kép.
**Automatikusan nem tesztelt:** a begépelt megerősítések és a battery/downgrade promptok (interaktívak), a feloldás valódi YubiKey-jel és a FIDO2 token plugin a Live ISO-n, az érintés a PAM-ban, a GDM belépés kulccsal, és minden futás a valódi NVMe-n és firmware-en (UEFI boot bejegyzések).

## Ha valami elromlik

Lásd a [README](README.md) „Helyreállítás” részét: PAM hiba, kizárás, elrontott frissítés, elveszett YubiKey.
