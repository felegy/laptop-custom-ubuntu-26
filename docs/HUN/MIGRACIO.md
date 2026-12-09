# A home átvitele új gépre

Ez a leírás azt mutatja, hogyan viheted át az adataidat egy **régi workstationről** egy **újra**, mindkettő ebből az image-ből telepítve
(btrfs kiosztás: `@ @home @log @flatpak @snapshots`). Csak a home könyvtár költözik. A szoftver az image-ből jön vissza
(apt csomagok, a `flatpaks.list` rendszer-Flatpakjai) és a saját Brewfile-odból.

A segédprogram a `workstation-migrate-home` (`/usr/local/bin`). **Normál felhasználóként az új gépen** fut, `rsync`-kel, SSH-n át húzza le a fájlokat
a régi gép `/home`-járól készült **csak olvasható btrfs snapshotból**, az új gépen nem kell root. A snapshot konzisztens (másolás közben semmi sem változik), és a másolás nem tud kárt tenni benne.

Feltétel: **ugyanaz a felhasználónév, UID és GID** mindkét gépen (a script a régi gépen kiolvassa, eltérésnél megtagadja a futást).
A `/home/linuxbrew` nem másolódik: a Homebrew-t az image telepíti, a csomagjaidat a Brewfile-ból (`~/.Brewfile` vagy `~/Brewfile`) állítod vissza.

## 1. A munka sorrendje

1. **Új gép:** telepítsd az image-dzsel (`docs/HUN/TELEPITES.md`), ugyanazzal a felhasználónévvel. Futtasd a `workstation-yubikey-setup`-ot és a GPG beállítást (`workstation-gpg-setup`), lépj be egyszer.
   **Ne indítsd el** az alkalmazásaidat (böngésző, chat, szerkesztő): friss profilt hoznának létre, ami ütközne a másolttal.
2. **Régi gép:** készíts csak olvasható snapshotot a `/home`-ról (root kell hozzá, te futtasd):

   ```bash
   sudo btrfs subvolume snapshot -r /home /.snapshots/$(date +%Y%m%d-%H%M%S)-home-migrate
   ls /.snapshots/        # jegyezd meg a nevet; a fájljaid itt vannak: /.snapshots/<név>/<felhasználó>/
   ```

   A névnek `…-home-migrate`-re kell végződnie (mást a script nem fogad el, az élő `/home`-ot sem).
3. **Régi gép:** engedd, hogy az új SSH-n belépjen. Az image-ben nincs SSH szerver, ezért ideiglenesen telepítsd (root és hálózat kell, te futtasd):

   ```bash
   sudo apt install openssh-server        # ha a régi gépen nincs apt, bármi más módon indíts sshd-t az átvitel idejére
   sudo systemctl start ssh
   ```

   A snapshotnak olvashatónak kell lennie a felhasználódnak SSH-n át (`ls /.snapshots/<név>/<felhasználó>/` ugyanazzal a felhasználóval). Ha nem az, intézd el, mielőtt folytatod.
4. **Új gép:** lépj ki az alkalmazásokból, majd **próbafutás** (alapértelmezett, nem változtat semmit):

   ```bash
   workstation-migrate-home --from RÉGIGÉP:/.snapshots/<név>/<felhasználó>/
   ```

   Kiírja a fájlok számát, a méretet, mely fájlok újak, mely meglévők **íródnának felül**, és ellenőrzi a szabad helyet.
   A futó alkalmazásokról és a GNOME-munkamenetről itt csak figyelmeztet.
5. **Új gép, éles másolás:** jelentkezz ki a GNOME-ból, válts szöveges konzolra (Ctrl+Alt+F3), lépj be ugyanazzal a felhasználóval és futtasd:

   ```bash
   workstation-migrate-home --from RÉGIGÉP:/.snapshots/<név>/<felhasználó>/ --run
   ```

   Futó GNOME-munkamenettel vagy listázott alkalmazással megtagadja a futást. Nincs `--force`.
   Megszakítható: ha leáll, futtasd ugyanazt a parancsot; az rsync folytatja, és a hiányzót másolja.
6. **A másolás után** (a script is kiírja a listát):
   - `gpg --card-status` és `ssh-add -L`: a YubiKey és az agent működik a másolt `~/.gnupg`-vel és `~/.ssh`-val.
   - Homebrew: a `workstation-gpg-setup` már telepítette a brew-t és az image Brewfile-ját `~/.Brewfile` néven (megmarad, ha a sajátodat másoltad). A saját Brewfile-od lehet `~/.Brewfile` vagy `~/Brewfile` (gyakran link a dotfiles-ba): a script ellenőrzőlistája a két név közül az elsőként létezőt írja ki. Futtasd: `brew bundle --file <az a fájl>`; a `brew bundle --global` a `~/.Brewfile`-t olvassa, a sima `brew bundle` a `./Brewfile`-t.
   - Flatpakok: `flatpak list --app`. A script összeveti a `~/.var/app/*` adatait a telepített appokkal, és kiírja az eltéréseket.
   - Jelentkezz ki és be, majd indítsd az alkalmazásokat.
7. **Régi gép:** kapcsold ki újra az SSH szervert, és ha végeztél, töröld a snapshotot:

   ```bash
   sudo systemctl disable --now ssh
   sudo btrfs subvolume delete /.snapshots/<név>
   ```

## 2. Mit csinál a script

- Alapból próbafutás. Csak a `--run` másol. A célon semmi sem törlődik (nincs `--delete`).
- Ami mindkét oldalon létezik, felülíródik, de a cél régi változata megmarad a `~/.migrate-backup-<időbélyeg>` könyvtárban (700-as jogokkal).
- Megtagadja: root futtatás, UID/GID eltérés, nem `…-home-migrate` snapshot forrás (vagy az élő `/home`), futó alkalmazások vagy GNOME-munkamenet (éles futás), kevés szabad hely (a próbafutás mérete + 10% vagy 1 GiB, amelyik nagyobb).
- Soha nem ír ki fájltartalmat. A `~/.ssh`, `~/.gnupg` és a keyringek esetén csak darabszámot ad, a felülírt fájlok listájában a nevük nem szerepel.
- Éles futás után megismétli a próbafutást (nem maradhat több tennivaló), ellenőrzi, hogy a keyringek és a `~/.gnupg` (700-as jogokkal) megvannak, és összeveti a `~/.var/app/*`-ot a `flatpak list --app` kimenetével.

Nem másolódik (a kizárási lista a scriptben van, soronként indoklással):

| Tétel | Miért |
|---|---|
| `~/.cache/`, `~/.var/app/*/cache/` | gyorsítótár, az appok újraépítik |
| `~/.local/share/Trash/` | kuka |
| `~/.local/share/containers/` | rootless podman tároló: az image-eket újra letölti, a részleges másolat tönkretenné az adatbázisát. Ha a forrásban vannak podman volume-ok, a script figyelmeztet; exportáld a régi gépen (`podman volume export NÉV -o NÉV.tar`), importáld az újon (`podman volume create NÉV && podman volume import NÉV NÉV.tar`) |
| `~/.local/share/flatpak/{app,runtime,repo,appstream,exports}/`, `.changed` | a felhasználói Flatpak telepítés; ez a gép csak a rendszerszintűt használja. Ha a forrásban van felhasználói app, a script szól. **Másolódik:** az `overrides/` (a `flatpak override --user` beállításaid; a dotfiles-ra mutató linkek linkek maradnak) és a `db/` (portál-engedélyek). A `workstation-gpg-setup` VS Code override-ját az a script amúgy is újra létrehozza |
| `~/.config/monitors.xml` | a régi hardver kijelzőelrendezése |
| `~/.Xauthority`, `~/.ICEauthority` | munkamenet-sütik |
| `~/.gnupg/S.*`, `*.lock`, `.#lk*` | gpg-agent socketek és zárak (a kulcsok másolódnak) |
| `SingletonLock`, `SingletonCookie`, `SingletonSocket`, `.parentlock`, Firefox `lock` | böngészőprofil-zárak; maga a profil másolódik |
| speciális fájlok (socket, eszköz) | `--no-D`; a szolgáltatásaik újra létrehozzák |

**Szándékosan másolódik:** `~/.local/share/keyrings` (hogy a mentett jelszavak és tokenek működjenek), `~/.ssh`, `~/.gnupg`, böngészőprofilok, `~/.config`, dconf.

**A GNOME kulcstartó jelszava:** a `login.keyring` a **régi gép** bejelentkezési jelszavával van titkosítva. Az új gépen legyen ugyanaz a bejelentkezési jelszó, legalább a költözés utáni első bejelentkezésig.
Ha más, a kulcstartó bejelentkezéskor nem nyílik meg: a böngészők és az appok jelszót kérnek, vagy üres kulcstartót hoznak létre. Megoldás: a Seahorse ("Jelszavak és kulcsok") alkalmazásban
nyisd meg a "Bejelentkezés" kulcstartót a régi jelszóval (jobb klikk, "Jelszó módosítása"), és állítsd át az újra.

## 3. Ami nincs a home-ban

Ezek nem utaznak a másolattal, újra kell csinálni vagy ellenőrizni:

- **Rendszer-Flatpakok** (`@flatpak`): az image (`flatpaks.list`) és a Brewfile `flatpak` sorai állítják vissza. A `brew bundle` a `flatpak` bejegyzéseket `flatpak install --system`-mel telepíti és jogosultságot kér (polkit); a már telepített appokat csak frissíti.
  A Brewfile `vscode` soraihoz kell egy `code` parancs a PATH-on. A Flatpak VS Code alapból nem ad ilyet; egy wrapper megoldja, például egy `~/.local/bin/code`, ami ezt futtatja: `exec flatpak run com.visualstudio.code "$@"`.
  A `brew bundle` a fájl sorrendjében halad: ha a `vscode` sorok a `flatpak "com.visualstudio.code"` sor előtt állnak, friss gépen előbb a Flatpakokat telepítsd.
- **Wi-Fi profilok** (`/etc/NetworkManager/system-connections`): add meg újra, vagy másold át rootként saját kezűleg.
- **YubiKey login/sudo** (`/etc/u2f_mappings`, PAM fájlok): futtasd újra a `workstation-yubikey-setup`-ot az új gépen.
- **SSH host kulcsok** (`/etc/ssh`): az új gépnek sajátja van, a kliensek megváltozott host kulcsot látnak.
- **apt csomagok** és rendszerszintű Flatpak felülbírálások: az elsőt az image adja, a másodikat csináld újra.
- **Homebrew** (`/home/linuxbrew`): a Brewfile-ból telepítsd újra (6. lépés).

## 4. Biztonsági megjegyzések

A másolat tokeneket, keyringeket, SSH és GPG privát anyagot tartalmaz. Csak megbízható helyi hálózaton, SSH-n át vidd, vagy **titkosított** meghajtón. Soha ne tedd sima pendrive-ra.
Az átvitel után kapcsold ki az ideiglenes SSH szervert (7. lépés). Ne hagyd a snapshotot szanaszét.

## 5. A migráció után

Döntsd el, melyik gép az igazság forrása. Ha a régit még használod egy ideig, később készíts új snapshotot és futtasd újra a segédet:
csak a különbség másolódik (a megváltozott fájlokról biztonsági másolat készül, mint fent). Közben ne szerkeszd ugyanazokat a fájlokat mindkét gépen.

Kapcsolat az `install.sh --reinstall`-lal: az újratelepítés megtartja az `@home`-ot, így a migrált home túléli az újratelepítéseket (lásd `docs/HUN/TELEPITES.md`, 10. szakasz).

## 6. Tesztek

A `make test-migrate` a teszt-konténerben, jogosultság nélkül futtatja a `scripts/test-migrate-home.sh`-t fixture fákon, hamis `ssh`-val (nincs valódi gép, nincs valódi home).
Ellenőrzi: a kizárt utak nem másolódnak, a keyringek és a normál fájlok igen, a felülírt fájl megmarad a backup könyvtárban, a próbafutás nem változtat, UID-eltérésnél megtagadja, a futó alkalmazások és a GNOME-munkamenet megtiltják az éles futást,
a célon lévő extra fájl megmarad (nincs `--delete`), a socketek nem törik meg a futást, a második futás nem csinál semmit. A `make check` a szintaxist és a shellchecket fedi.

**Nincs tesztelve:** valódi SSH kapcsolat és belépés, a `/.snapshots` olvasása normál felhasználóként, valódi btrfs snapshot, a `brew bundle` és a Flatpak jogosultság valódi adatokkal, a valódi GNOME/TTY váltás, a GPG/YubiKey a másolás után.
