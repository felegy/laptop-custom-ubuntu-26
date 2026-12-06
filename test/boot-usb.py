#!/usr/bin/env python3
"""Boot a stick image built by scripts/make-usb.sh as a USB drive in QEMU/OVMF.

Checks, as far as a headless run allows:
  * the firmware boots the stick (GRUB, then the Ubuntu boot splash; screenshots are saved),
  * the live system keeps running for --live-wait seconds (QEMU stays alive; without KVM the desktop is
    usually NOT reached in that time: read the saved screenshots to see how far it got),
  * after each boot the partition table and the payload are unchanged (the caller re-checks with
    make-usb.sh --check, and this script compares the GPT sectors before and after).
Run it twice per Secure Boot mode with --boots 2; the image is modified in place (no snapshot),
so use a copy.
"""
import argparse, hashlib, json, os, shutil, socket, subprocess, sys, time

p = argparse.ArgumentParser()
p.add_argument("--image", required=True)
p.add_argument("--secure-boot", action="store_true")
p.add_argument("--boots", type=int, default=2)
p.add_argument("--shots", default="/work/shots")
p.add_argument("--live-wait", type=int, default=600, help="seconds to let the live system run per boot")
a = p.parse_args()

os.makedirs(a.shots, exist_ok=True)
fw = "/usr/share/OVMF/"
code = fw + ("OVMF_CODE_4M.secboot.fd" if a.secure_boot else "OVMF_CODE_4M.fd")
vars_src = fw + ("OVMF_VARS_4M.ms.fd" if a.secure_boot else "OVMF_VARS_4M.fd")
tag = "sb" if a.secure_boot else "nosb"
kvm = os.path.exists("/dev/kvm")


def gpt_hash():
    """Hash of LBA 0..63 (PMBR + primary GPT) and of the last 33 sectors (backup GPT)."""
    size = os.path.getsize(a.image)
    h = hashlib.sha256()
    with open(a.image, "rb") as f:
        h.update(f.read(64 * 512))
        f.seek(size - 33 * 512)
        h.update(f.read())
    return h.hexdigest()


class Qmp:
    def __init__(self, path):
        for _ in range(100):
            try:
                self.s = socket.socket(socket.AF_UNIX)
                self.s.connect(path)
                break
            except OSError:
                time.sleep(0.2)
        else:
            sys.exit("cannot connect to QMP")
        self.f = self.s.makefile("rw")
        self.f.readline()
        self.cmd("qmp_capabilities")

    def cmd(self, name, **args):
        self.f.write(json.dumps({"execute": name, "arguments": args}) + "\n")
        self.f.flush()
        while True:
            r = json.loads(self.f.readline())
            if "return" in r or "error" in r:
                return r

    def shot(self, path):
        self.cmd("screendump", filename=path, format="png")

    def key(self, *keys):
        self.cmd("send-key", keys=[{"type": "qcode", "data": k} for k in keys])

    def type(self, text):
        table = {" ": "spc", "/": "slash", "(": ["shift", "9"], ")": ["shift", "0"], ",": "comma", "-": "minus", ".": "dot", "=": "equal"}
        for ch in text:
            k = table.get(ch, ch)
            self.key(*(k if isinstance(k, list) else [k]))
            time.sleep(0.05)


def png_stats(path):
    """(bytes, distinct-ish signature) of a screenshot: size is a cheap 'is anything drawn' measure."""
    try:
        return os.path.getsize(path)
    except OSError:
        return 0


def boot_once(n):
    vars_fd = f"/tmp/vars-{tag}-{n}.fd"
    shutil.copy(vars_src, vars_fd)
    sock = f"/tmp/qmp-{tag}-{n}.sock"
    cmd = ["qemu-system-x86_64", "-machine", "q35,smm=on", "-m", "4096", "-smp", "4",
           "-cpu", "host" if kvm else "max", "-accel", "kvm" if kvm else "tcg",
           "-global", "driver=cfi.pflash01,property=secure,value=" + ("on" if a.secure_boot else "off"),
           "-drive", f"if=pflash,format=raw,readonly=on,file={code}",
           "-drive", f"if=pflash,format=raw,file={vars_fd}",
           "-device", "qemu-xhci,id=xhci",
           "-drive", f"if=none,id=stick,format=raw,file={a.image}",
           "-device", "usb-storage,drive=stick,bus=xhci.0,bootindex=1,removable=on",
           "-device", "virtio-vga", "-display", "none", "-serial", "null",
           "-qmp", f"unix:{sock},server=on,wait=off", "-nic", "user,model=virtio-net-pci", "-no-reboot"]
    proc = subprocess.Popen(cmd, stdout=subprocess.DEVNULL, stderr=subprocess.STDOUT)
    ok = True
    try:
        q = Qmp(sock)
        # the Ubuntu ISO's GRUB boots its default entry by itself: just watch the screen
        t0 = time.time()
        sizes = []
        i = 0
        while time.time() - t0 < a.live_wait and proc.poll() is None:
            time.sleep(15)
            i += 1
            path = f"{a.shots}/{tag}-boot{n}-live-{i:03d}.png"
            q.shot(path)
            sizes.append(png_stats(path))
        if proc.poll() is not None:
            print(f"boot {n}: QEMU exited early", flush=True)
            ok = False
        print(f"boot {n}: screenshot sizes {sizes}", flush=True)
    finally:
        if proc.poll() is None:
            proc.kill()
            proc.wait()
    return ok


before = gpt_hash()
all_ok = True
for n in range(1, a.boots + 1):
    print(f"=== {tag}: boot {n}/{a.boots}", flush=True)
    all_ok &= boot_once(n)
    after = gpt_hash()
    if after != before:
        print(f"boot {n}: PARTITION TABLE CHANGED during the live session", flush=True)
        all_ok = False
    else:
        print(f"boot {n}: partition tables (primary + backup GPT) unchanged", flush=True)
print("=== USB boot test:", "no failure detected (QEMU alive, tables unchanged); judge the boot progress from the screenshots in " + a.shots if all_ok else "FAIL", flush=True)
sys.exit(0 if all_ok else 1)
