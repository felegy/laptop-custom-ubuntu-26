#!/bin/bash
# Tests overlay/usr/local/bin/workstation-migrate-home against fixture trees only (never a real home, never a real
# ssh host). Runs unprivileged: make test-migrate (inside the test container) or directly with bash.
# ssh, stat, pgrep, flatpak, id and df are replaced by shims on PATH; the ssh shim runs the command locally and maps
# /.snapshots/ to a fixture directory, so the --from code path (including rsync over "ssh") is exercised.
set -uo pipefail
export LC_ALL=C

HERE="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="$HERE/../overlay/usr/local/bin/workstation-migrate-home"
[ -x "$SCRIPT" ] || { echo "MIG-TEST: ABORT $SCRIPT not found or not executable"; exit 1; }
command -v rsync >/dev/null || { echo "MIG-TEST: ABORT rsync is required"; exit 1; }

W="$(mktemp -d)"
trap 'rm -rf "$W"' EXIT
ME=tester
SNAPDIR="$W/snap/20260101-000000-home-migrate"
SRC="$SNAPDIR/$ME"
REAL_STAT="$(command -v stat)"
REAL_ID="$(command -v id)"
REAL_DF="$(command -v df)"
fails=0
ok()  { echo "MIG-TEST: PASS $*"; }
bad() { echo "MIG-TEST: FAIL $*"; fails=$((fails + 1)); }
check() { local name="$1"; shift; if "$@"; then ok "$name"; else bad "$name"; fi; }

# --- shims ---------------------------------------------------------------------------------------------
mkdir -p "$W/bin"
cat > "$W/bin/ssh" <<EOF
#!/bin/bash
# fake ssh: skip options and the host, run the rest locally with /.snapshots/ mapped into the fixture
while [ "\${1:-}" = -o ]; do shift 2; done
shift   # host
args=()
for a in "\$@"; do args+=("\${a//\/.snapshots\//$W/snap/}"); done
if [ "\${#args[@]}" -eq 1 ]; then exec bash -c "\${args[0]}"; fi
exec "\${args[@]}"
EOF
cat > "$W/bin/stat" <<EOF
#!/bin/bash
if [ -n "\${FAKE_STAT_IDS:-}" ] && [ "\${1:-}" = -c ] && [ "\${2:-}" = '%u:%g' ]; then echo "\$FAKE_STAT_IDS"; exit 0; fi
exec "$REAL_STAT" "\$@"
EOF
cat > "$W/bin/id" <<EOF
#!/bin/bash
case "\${1:-}" in
  -un) echo $ME ;;
  -u)  if [ -n "\${FAKE_ID_ROOT:-}" ]; then echo 0; else exec "$REAL_ID" -u; fi ;;
  *)   exec "$REAL_ID" "\$@" ;;
esac
EOF
cat > "$W/bin/pgrep" <<'EOF'
#!/bin/bash
# FAKE_PGREP: space separated process names that "are running"
name="${*: -1}"
for n in ${FAKE_PGREP:-}; do [ "$n" = "$name" ] && exit 0; done
exit 1
EOF
cat > "$W/bin/flatpak" <<'EOF'
#!/bin/bash
case "$1" in
  ps)   printf '%s' "${FAKE_FLATPAK_PS:-}" ;;
  list) printf '%s' "${FAKE_FLATPAK_LIST:-}" ;;
esac
exit 0
EOF
cat > "$W/bin/df" <<EOF
#!/bin/bash
if [ -n "\${FAKE_DF_AVAIL:-}" ]; then echo Avail; echo "\$FAKE_DF_AVAIL"; exit 0; fi
exec "$REAL_DF" "\$@"
EOF
chmod +x "$W"/bin/*

# --- fixtures ----------------------------------------------------------------------------------------
put() { mkdir -p "$(dirname "$1")"; printf '%s\n' "$2" > "$1"; }
make_source() {
  rm -rf "$SNAPDIR"; mkdir -p "$SRC"
  put "$SRC/Documents/note.txt" "a normal document"
  put "$SRC/.config/app/settings.ini" "setting=1"
  put "$SRC/.config/conflict.conf" "SOURCE-VERSION"
  put "$SRC/.ssh/known_hosts" "FAKE-SECRET-HOST-KEY"
  put "$SRC/.local/share/keyrings/login.keyring" "FAKE-SECRET-KEYRING"
  put "$SRC/.local/share/keyrings/default" "login"
  put "$SRC/.zsh_history" "ls"
  put "$SRC/.cache/big/blob" "cache"
  put "$SRC/.local/share/Trash/files/old" "trash"
  put "$SRC/.var/app/com.example.App/cache/c" "cache"
  put "$SRC/.var/app/com.example.App/config/c.conf" "app config"
  put "$SRC/.var/app/com.example.Chromeish/config/chromium/Default/Cookies" "FAKE-SECRET-COOKIES"
  ln -s "host-1234" "$SRC/.var/app/com.example.Chromeish/config/chromium/SingletonLock"
  put "$SRC/.var/app/com.example.Chromeish/config/chromium/SingletonCookie" "x"
  put "$SRC/.config/chromium/Default/Preferences" "{}"
  ln -s "host-1234" "$SRC/.config/chromium/SingletonLock"
  put "$SRC/.mozilla/firefox/abc.default/prefs.js" "// prefs"
  ln -s "10.0.0.1:+4242" "$SRC/.mozilla/firefox/abc.default/lock"
  : > "$SRC/.mozilla/firefox/abc.default/.parentlock"
  put "$SRC/.gnupg/pubring.kbx" "pubring"
  put "$SRC/.gnupg/private-keys-v1.d/ABCDEF.key" "FAKE-SECRET-KEY-STUB"
  put "$SRC/.gnupg/pubring.db.lock" ""
  put "$SRC/.gnupg/public-keys.d/pubring.db.lock" ""
  python3 -c 'import socket,sys; s=socket.socket(socket.AF_UNIX); s.bind(sys.argv[1])' "$SRC/.gnupg/S.gpg-agent"
  mkfifo "$SRC/.local/fifo-in-home"
  put "$SRC/.config/monitors.xml" "<monitors/>"
  put "$SRC/.local/share/containers/storage/libpod/bolt_state.db" "db"
  put "$SRC/.local/share/flatpak/app/org.example.UserApp/current" "x"
  put "$SRC/.local/share/flatpak/runtime/org.example.Platform/x" "x"
  put "$SRC/.local/share/flatpak/repo/config" "x"
  put "$SRC/.local/share/flatpak/exports/share/applications/org.example.UserApp.desktop" "x"
  put "$SRC/.local/share/flatpak/overrides/com.example.App" "[Context]
sockets=x11;"
  put "$SRC/dotfiles/x" "override from dotfiles"
  ln -s "../../../../dotfiles/x" "$SRC/.local/share/flatpak/overrides/com.example.Linked"
  put "$SRC/.Xauthority" "xauth"
  chmod 700 "$SRC/.gnupg" "$SRC/.ssh"
}
make_dest() {
  DEST="$W/dest-$1"; rm -rf "$DEST"; mkdir -p "$DEST"
  put "$DEST/.config/conflict.conf" "DEST-OLD-VERSION"
  put "$DEST/extra-dest-file" "keep me"
  put "$DEST/.local/share/keyrings/default" "empty-skel"
  chmod 700 "$DEST"
}
tree_hash() { # path, owner, mode, size, content, link targets
  (cd "$1" && {
     find . -printf '%p %y %m %s %l\n' | LC_ALL=C sort
     find . -type f -print0 | LC_ALL=C sort -z | xargs -0 -r sha256sum
   } | sha256sum | cut -d' ' -f1)
}

# run the script as a user would; sets OUT and RC. $1 = dest name, rest = arguments; env via VARS array
run() {
  local d="$1"; shift
  OUT="$(cd "$W" && env PATH="$W/bin:$PATH" HOME="$W/dest-$d" "${VARS[@]}" "$SCRIPT" "$@" 2>&1)"; RC=$?
}
VARS=(FAKE_NOTHING=1)
FROM="fakehost:/.snapshots/20260101-000000-home-migrate/$ME/"
has()   { grep -qE -- "$1" <<<"$OUT"; }
lacks() { ! grep -qE -- "$1" <<<"$OUT"; }
absent() { for p in "$@"; do [ ! -e "$p" ] && [ ! -L "$p" ] || { echo "present: $p" >&2; return 1; }; done; }
backup_dirs() { find "$1" -maxdepth 1 -name '.migrate-backup-*' | wc -l; }

echo "MIG-TEST: ---- static checks"
check "no --delete / --checksum / --remove-source outside comments" sh -c "! sed 's/#.*//' '$SCRIPT' | grep -E -- '--delete|--checksum|--remove-source'"
check "script has no dependency on other repository files" sh -c "! grep -nE '/repo|scripts/|overlay/' '$SCRIPT' | grep -v '^[0-9]*:#' | grep -v 'share/flatpak/' | grep -v docs/MIGRATION"
"$SCRIPT" --help >/dev/null 2>&1; check "--help exits 0" [ $? -eq 0 ]

echo "MIG-TEST: ---- 1. dry run changes nothing"
make_source; make_dest a
before="$(tree_hash "$W/dest-a")"
VARS=(FAKE_NOTHING=1); run a --from "$FROM"
check "dry run exits 0" [ "$RC" -eq 0 ]
check "dry run: destination tree identical" [ "$(tree_hash "$W/dest-a")" = "$before" ]
check "dry run: no backup directory" [ "$(backup_dirs "$W/dest-a")" -eq 0 ]
check "dry run says nothing was changed" has "Dry run finished: nothing was changed"
check "dry run reports the file that would be overwritten" has "config/conflict.conf"
check "dry run counts overwritten files" has "would be overwritten .*: [1-9]"
check "output never contains file contents" lacks FAKE-SECRET

echo "MIG-TEST: ---- 2. real copy over the (fake) ssh path"
VARS=(FAKE_NOTHING=1); run a --from "$FROM" --run
check "real run exits 0" [ "$RC" -eq 0 ];
D="$W/dest-a"
check "normal files copied" [ "$(cat "$D/Documents/note.txt")" = "a normal document" ]
check "app settings copied" [ -f "$D/.config/app/settings.ini" ]
check "keyrings copied" [ "$(cat "$D/.local/share/keyrings/login.keyring")" = "FAKE-SECRET-KEYRING" ]
check ".ssh and .gnupg key material copied" sh -c "[ -f '$D/.ssh/known_hosts' ] && [ -f '$D/.gnupg/pubring.kbx' ] && [ -f '$D/.gnupg/private-keys-v1.d/ABCDEF.key' ]"
check "chromium-like profile data copied" [ -f "$D/.var/app/com.example.Chromeish/config/chromium/Default/Cookies" ]
check "excluded: caches, trash, containers" absent "$D/.cache" "$D/.local/share/Trash" "$D/.var/app/com.example.App/cache" "$D/.local/share/containers"
check "excluded: user flatpak apps, runtimes, repo, exports" absent "$D/.local/share/flatpak/app" "$D/.local/share/flatpak/runtime" "$D/.local/share/flatpak/repo" "$D/.local/share/flatpak/exports"
check "user flatpak overrides: file copied" grep -q 'sockets=x11;' "$D/.local/share/flatpak/overrides/com.example.App"
check "user flatpak overrides: link copied and still a link" sh -c "[ -L '$D/.local/share/flatpak/overrides/com.example.Linked' ] && [ \"\$(readlink '$D/.local/share/flatpak/overrides/com.example.Linked')\" = ../../../../dotfiles/x ] && [ \"\$(cat '$D/dotfiles/x')\" = 'override from dotfiles' ]"
check "excluded: monitors.xml, .Xauthority" absent "$D/.config/monitors.xml" "$D/.Xauthority"
check "excluded: Chromium Singleton* locks" absent "$D/.config/chromium/SingletonLock" "$D/.var/app/com.example.Chromeish/config/chromium/SingletonLock" "$D/.var/app/com.example.Chromeish/config/chromium/SingletonCookie"
check "excluded: Firefox lock files" absent "$D/.mozilla/firefox/abc.default/lock" "$D/.mozilla/firefox/abc.default/.parentlock"
check "excluded: gnupg sockets and locks" absent "$D/.gnupg/S.gpg-agent" "$D/.gnupg/pubring.db.lock" "$D/.gnupg/public-keys.d/pubring.db.lock"
check "sockets and FIFOs are not copied" absent "$D/.local/fifo-in-home"
check "overwritten destination file is the source version" [ "$(cat "$D/.config/conflict.conf")" = "SOURCE-VERSION" ]
bk="$(find "$D" -maxdepth 1 -name '.migrate-backup-*' | head -n1)"
check "the overwritten file is kept in the backup directory" sh -c "[ -n '$bk' ] && [ \"\$(cat '$bk/.config/conflict.conf')\" = DEST-OLD-VERSION ]"
check "the old keyring default is kept too" sh -c "[ \"\$(cat '$bk/.local/share/keyrings/default')\" = empty-skel ]"
check "backup directory is private (700)" sh -c "[ \"\$(stat -c %a '$bk')\" = 700 ]"
check "never --delete: extra destination file survives" [ "$(cat "$D/extra-dest-file")" = "keep me" ]
check "verification: source and destination agree" has "the source and ~ agree"
check "keyrings reported present" has 'keyrings present'
check "no Brewfile on either side: the checklist says so" has 'no Brewfile found'
check ".gnupg reported present" has '\.gnupg present'
check "output never contains file contents" lacks FAKE-SECRET
check "output reports the backup directory" has "$(basename "$bk")"

echo "MIG-TEST: ---- 3. second run is a no-op"
n_before="$(backup_dirs "$D")"; h_before="$(tree_hash "$D")"
VARS=(FAKE_NOTHING=1); run a --from "$FROM" --run
check "second run exits 0" [ "$RC" -eq 0 ];
check "second run: nothing overwritten, no new backup directory" [ "$(backup_dirs "$D")" -eq "$n_before" ]
check "second run: tree unchanged apart from the log of this run" [ "$(tree_hash "$D")" = "$h_before" ]

echo "MIG-TEST: ---- 4. --from-dir gives the same result as --from"
make_dest b
VARS=(FAKE_NOTHING=1); run b --from-dir "$SRC" --run
check "--from-dir real run exits 0" [ "$RC" -eq 0 ]
strip() { (cd "$1" && find . -path './.migrate-backup-*' -prune -o -printf '%p %y %m %l\n' | LC_ALL=C sort | sha256sum | cut -d' ' -f1); }
check "--from and --from-dir produce the same tree" [ "$(strip "$W/dest-a")" = "$(strip "$W/dest-b")" ]

echo "MIG-TEST: ---- 5. refusals leave the destination untouched"
refuse() { # name, expected text; uses the current VARS and args after
  local name="$1" want="$2"; shift 2
  make_dest r; local h; h="$(tree_hash "$W/dest-r")"
  run r "$@"
  check "$name: refused" [ "$RC" -ne 0 ]
  check "$name: says why" has "$want"
  check "$name: destination unchanged" [ "$(tree_hash "$W/dest-r")" = "$h" ]
}
VARS=(FAKE_STAT_IDS=12345:12345); refuse "uid mismatch (dry run)" "mismatch" --from "$FROM"
VARS=(FAKE_STAT_IDS=12345:12345); refuse "uid mismatch (--run)" "mismatch" --from "$FROM" --run
VARS=(FAKE_ID_ROOT=1); refuse "root" "do not run as root" --from "$FROM" --run
VARS=(FAKE_PGREP=firefox); refuse "running firefox (--run)" "firefox" --from "$FROM" --run
VARS=(FAKE_PGREP=brave); refuse "running brave (--run)" "brave" --from-dir "$SRC" --run
VARS=(FAKE_PGREP=gnome-shell); refuse "GNOME session (--run)" "GNOME session" --from "$FROM" --run
VARS=(FAKE_FLATPAK_PS=$'com.brave.Browser\n'); refuse "running Flatpak app (--run)" "flatpak:com.brave.Browser" --from "$FROM" --run
VARS=(FAKE_DF_AVAIL=1000); refuse "not enough free space" "free space" --from "$FROM"
VARS=(FAKE_NOTHING=1)
refuse "live /home path" "migration snapshot path" --from "fakehost:/home/$ME"
refuse "path of another user" "own user name" --from "fakehost:/.snapshots/20260101-000000-home-migrate/someone"
refuse "path without home-migrate" "migration snapshot path" --from "fakehost:/.snapshots/20260101-000000-manual/$ME"
refuse "dot-dot in the path" "must not contain" --from "fakehost:/.snapshots/x-home-migrate/../$ME"
make_dest r; mkdir -p "$W/dest-r/20260101-home-migrate/$ME"; h="$(tree_hash "$W/dest-r")"
run r --from-dir "$W/dest-r/20260101-home-migrate/$ME" --run
check "source inside the destination: refused" [ "$RC" -ne 0 ]
check "source inside the destination: says why" has "inside your own home"
check "source inside the destination: destination unchanged" [ "$(tree_hash "$W/dest-r")" = "$h" ]
refuse "both --from and --from-dir" "either" --from "$FROM" --from-dir "$SRC"
refuse "unknown option" "unknown option" --from "$FROM" --force
refuse "missing snapshot" "cannot read the source" --from "fakehost:/.snapshots/29990101-000000-home-migrate/$ME"

echo "MIG-TEST: ---- 6. dry run with running apps only warns"
make_dest w; h="$(tree_hash "$W/dest-w")"
VARS=(FAKE_PGREP="firefox gnome-shell"); run w --from "$FROM"
check "dry run still exits 0" [ "$RC" -eq 0 ]
check "dry run warns that --run would be refused" has "a real run would be refused"
check "dry run: destination unchanged" [ "$(tree_hash "$W/dest-w")" = "$h" ]

echo "MIG-TEST: ---- 7. Flatpak data versus installed apps"
make_dest f
VARS=(FAKE_FLATPAK_LIST=$'com.example.Other\n'); run f --from "$FROM" --run
check "run with flatpak shim exits 0" [ "$RC" -eq 0 ]
check "data without an installed app is listed" has "com.example.App"
check "installed app without data is listed" has "com.example.Other"

echo "MIG-TEST: ---- 8. Brewfile location in the checklist"
make_source; ln -s "dotfiles/x" "$SRC/Brewfile"; make_dest bf1
VARS=(FAKE_NOTHING=1); run bf1 --from "$FROM" --run
check "only ~/Brewfile (a link): the checklist names ~/Brewfile" has 'brew bundle --file ~/Brewfile$'
check "only ~/Brewfile: ~/.Brewfile is not named" lacks 'brew bundle --file ~/\.Brewfile'
make_source; put "$SRC/.Brewfile" "brew \"jq\""; make_dest bf2
run bf2 --from "$FROM" --run
check "only ~/.Brewfile: the checklist names ~/.Brewfile" has 'brew bundle --file ~/\.Brewfile$'
make_source; put "$SRC/.Brewfile" "brew \"jq\""; put "$SRC/Brewfile" "brew \"jq\""; make_dest bf3
run bf3 --from "$FROM" --run
check "both exist: ~/.Brewfile wins" has 'brew bundle --file ~/\.Brewfile$'

echo
if [ "$fails" -eq 0 ]; then echo "test-migrate-home: all checks passed"; else echo "test-migrate-home: $fails check(s) FAILED"; exit 1; fi
