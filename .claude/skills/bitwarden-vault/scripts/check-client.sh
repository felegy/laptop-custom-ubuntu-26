#!/bin/bash
# Static check of the Bitwarden client integration in the OS repository. Read-only.
# Usage: check-client.sh [repository root]
set -uo pipefail
cd "${1:-.}" || exit 2
[ -f yip/90-finalize.yaml ] || { echo "not the OS repository: $PWD" >&2; exit 2; }

SHA=e0e0be0cb7ead0007baff1ca6eace2906047e1bc9ab799854e72425b9d177577
SRC=overlay/usr/share/workstation/polkit/com.bitwarden.Bitwarden.policy
DST=/usr/share/polkit-1/actions/com.bitwarden.Bitwarden.policy
fail=0
t() { local name="$1"; shift; if "$@" >/dev/null 2>&1; then echo "  ok    $name"; else echo "  FAIL  $name"; fail=1; fi; }
absent() { ! grep -rqE -- "$1" "${@:2}"; }

t "app in the Flatpak list"          grep -qx 'com.bitwarden.desktop' overlay/etc/workstation/flatpaks.list
t "policy matches the reviewed copy" sh -c "echo '$SHA  $SRC' | sha256sum -c -"
t "policy installed in finalize"     grep -qF "$DST" yip/90-finalize.yaml
t "policy not directly in overlay"   test ! -e "overlay$DST"
t "verify-rootfs checks the app"     grep -q 'com.bitwarden.desktop' scripts/verify-rootfs.sh
t "verify-rootfs checks the policy"  grep -qF "$DST" scripts/verify-rootfs.sh
t "no sandbox escape for browsers"   absent 'talk-name=org\.freedesktop\.Flatpak|^org\.freedesktop\.Flatpak=talk' overlay yip
t "no server files in this repo"     absent 'vaultwarden/server|DNS_API_TOKEN=' overlay yip packages scripts
for f in README.md docs/HUN/README.md docs/INSTALL.md docs/HUN/TELEPITES.md AGENT_PROMPT.md; do
  t "documented in $f" grep -qi bitwarden "$f"
done
exit "$fail"
