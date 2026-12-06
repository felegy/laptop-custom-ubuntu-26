#!/bin/bash
# docker image -> output/{rootfs.tar.zst,packages.manifest,install.sh,selftest.sh,SHA256SUMS}
set -euo pipefail
ENGINE="${ENGINE:-docker}"
IMAGE="${IMAGE:-ubuntu-workstation:latest}"
OUT="${OUT:-output}"
cd "$(dirname "$0")/.."
mkdir -p "$OUT"

cid=""
cleanup() { if [ -n "$cid" ]; then "$ENGINE" rm -f "$cid" >/dev/null 2>&1 || true; fi; rm -f "$OUT/rootfs.tar.zst.part"; }
trap cleanup EXIT

cid="$("$ENGINE" create "$IMAGE" /bin/true)"
"$ENGINE" export "$cid" | "$ENGINE" run --rm -i "$IMAGE" zstd -T0 -10 -q > "$OUT/rootfs.tar.zst.part"
mv "$OUT/rootfs.tar.zst.part" "$OUT/rootfs.tar.zst"
"$ENGINE" run --rm "$IMAGE" dpkg-query -W -f='${Package} ${Version}\n' > "$OUT/packages.manifest"
install -m 0755 scripts/install.sh scripts/selftest.sh "$OUT/"
(cd "$OUT" && sha256sum rootfs.tar.zst packages.manifest install.sh selftest.sh > SHA256SUMS)
ls -lh "$OUT"
