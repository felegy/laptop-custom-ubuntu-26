FROM ubuntu:26.04
# qemu + OVMF for the boot tests; the rest is what scripts/make-usb.sh needs (it runs here as an unprivileged user)
RUN apt-get update \
 && apt-get install -y --no-install-recommends qemu-system-x86 qemu-system-modules-spice ovmf python3 \
    fdisk e2fsprogs gnupg curl ca-certificates util-linux coreutils rsync procps
