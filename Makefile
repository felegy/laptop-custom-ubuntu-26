ENGINE      ?= docker
SUDO        ?= sudo
# Pinned by digest (ubuntu:26.04). To update, see "Updating the base image" in README.md.
BASE_IMAGE  ?= ubuntu@sha256:a8417def3fc37c2d8cf513fe69ef871d415a45a27847779fae461c5047710edd
IMAGE       ?= ubuntu-workstation:latest
TEST_IMAGE  ?= ubuntu-workstation-test:latest
OUT         ?= output

PRIV = $(SUDO) $(ENGINE) run --rm --privileged --ipc=host \
       -v /dev:/dev -v /run/udev:/run/udev -v $(CURDIR)/$(OUT):/work

.PHONY: all check check-packages image rootfs test-disk test-image test test-secureboot usb-image usb-check test-usb test-usb-secureboot clean

all: rootfs

check:
	@for f in scripts/*.sh overlay/usr/local/sbin/* overlay/usr/local/bin/*; do \
	  case "$$(head -n1 $$f)" in *bash*) bash -n $$f ;; *) sh -n $$f ;; esac || exit 1; \
	done; echo "shell syntax ok"
	@command -v shellcheck >/dev/null || { echo "shellcheck is required (brew install shellcheck, or apt install shellcheck)"; exit 1; }
	shellcheck -S warning scripts/*.sh overlay/usr/local/sbin/* overlay/usr/local/bin/*

check-packages:
	ENGINE=$(ENGINE) BASE_IMAGE=$(BASE_IMAGE) bash scripts/check-packages.sh

print-base-image:
	@echo $(BASE_IMAGE)

image:
	$(ENGINE) build --pull --build-arg BASE_IMAGE=$(BASE_IMAGE) -t $(IMAGE) .

rootfs: image
	ENGINE=$(ENGINE) IMAGE=$(IMAGE) OUT=$(OUT) bash scripts/export-rootfs.sh

# the image must be visible to the privileged (root) engine
test-disk: rootfs
	cp scripts/test-install.sh $(OUT)/
	@if ! $(SUDO) $(ENGINE) image inspect $(IMAGE) >/dev/null 2>&1; then $(ENGINE) save $(IMAGE) | $(SUDO) $(ENGINE) load; fi
	$(PRIV) $(IMAGE) bash /work/test-install.sh

test-image:
	$(ENGINE) build -t $(TEST_IMAGE) test/

QEMU = $(ENGINE) run --rm $(shell test -e /dev/kvm && echo --device /dev/kvm) \
       -v $(CURDIR)/$(OUT):/work -v $(CURDIR)/test:/test:ro $(TEST_IMAGE) \
       python3 /test/boot.py --disk /work/test.img --recovery /work/recovery.key

test: test-disk test-image
	$(SUDO) chmod a+rw $(OUT)/test.img $(OUT)/recovery.key
	$(QEMU)

# run after 'make test'
test-secureboot: test-image
	$(QEMU) --secure-boot

# One-stick installer image (no root): scripts/make-usb.sh runs in the test image, as an unprivileged user.
# Needs a payload in $(OUT) (make rootfs) or USB_FROM=<dir inside this repository>. The ISO is cached in cache/.
USB_IMAGE ?= cache/usb.img
USB_FROM  ?= $(OUT)
USB_RUN = $(ENGINE) run --rm --user $(shell id -u):$(shell id -g) -v $(CURDIR):/repo $(TEST_IMAGE) \
          bash /repo/scripts/make-usb.sh

usb-image: test-image
	$(USB_RUN) --image /repo/$(USB_IMAGE) --from /repo/$(USB_FROM)

usb-check: test-image
	$(USB_RUN) --check --image /repo/$(USB_IMAGE)

# Boot the image as a USB drive (QEMU/OVMF, TCG: slow, no /dev/kvm). Works on a copy; screenshots go to cache/shots.
USB_BOOT = $(ENGINE) run --rm --user $(shell id -u):$(shell id -g) -v $(CURDIR)/cache:/work -v $(CURDIR)/test:/test:ro $(TEST_IMAGE) \
           python3 /test/boot-usb.py --shots /work/shots

test-usb: usb-image
	cp --sparse=always $(USB_IMAGE) cache/usb-test.img
	$(USB_BOOT) --image /work/usb-test.img

test-usb-secureboot: usb-image
	cp --sparse=always $(USB_IMAGE) cache/usb-test-sb.img
	$(USB_BOOT) --image /work/usb-test-sb.img --secure-boot

clean:
	$(SUDO) rm -rf $(OUT)
	-$(ENGINE) rmi $(IMAGE) $(TEST_IMAGE)
