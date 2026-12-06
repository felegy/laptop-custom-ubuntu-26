#!/usr/bin/env python3
"""Boot the test disk in QEMU/OVMF, unlock it with the recovery key over the
serial console and wait for the in-guest self test."""
import argparse, os, re, select, shutil, subprocess, sys, time

p = argparse.ArgumentParser()
p.add_argument("--disk", required=True)
p.add_argument("--recovery", required=True)
p.add_argument("--secure-boot", action="store_true")
p.add_argument("--timeout", type=int, default=600)
p.add_argument("--smbios", action="append", default=[], help="extra SMBIOS type 11 string (key=value) for the guest selftest; repeatable")
p.add_argument("--persist", action="store_true", help="write to the disk (default: snapshot=on, nothing is kept)")
a = p.parse_args()

key = re.search(r"([cbdefghijklnrtuv]{8}(-[cbdefghijklnrtuv]{8}){7})", open(a.recovery).read())
if not key:
    sys.exit("no recovery key found in " + a.recovery)

fw = "/usr/share/OVMF/"
code = fw + ("OVMF_CODE_4M.secboot.fd" if a.secure_boot else "OVMF_CODE_4M.fd")
vars_src = fw + ("OVMF_VARS_4M.ms.fd" if a.secure_boot else "OVMF_VARS_4M.fd")
shutil.copy(vars_src, "/tmp/vars.fd")

kvm = os.path.exists("/dev/kvm")
cmd = ["qemu-system-x86_64", "-machine", "q35,smm=on", "-m", "4096", "-smp", "4",
       "-cpu", "host" if kvm else "max", "-accel", "kvm" if kvm else "tcg",
       "-global", "driver=cfi.pflash01,property=secure,value=" + ("on" if a.secure_boot else "off"),
       "-drive", f"if=pflash,format=raw,readonly=on,file={code}",
       "-drive", "if=pflash,format=raw,file=/tmp/vars.fd",
       "-drive", f"if=none,id=d,format=raw,file={a.disk}" + ("" if a.persist else ",snapshot=on"),
       "-device", "nvme,drive=d,serial=wstest",
       "-smbios", "type=11,value=workstation-test-secureboot=" + ("on" if a.secure_boot else "off"),
       *[x for kv in a.smbios for x in ("-smbios", "type=11,value=workstation-test-" + kv.replace(",", ",,"))],
       "-device", "virtio-vga", "-display", "none", "-monitor", "none",
       "-serial", "stdio", "-nic", "user,model=virtio-net-pci", "-no-reboot"]

proc = subprocess.Popen(cmd, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
buf, result, last_sent, deadline = "", None, 0.0, time.time() + a.timeout
try:
    while time.time() < deadline:
        ready, _, _ = select.select([proc.stdout], [], [], 1)
        if ready:
            chunk = os.read(proc.stdout.fileno(), 4096)
            if not chunk:
                break
            text = chunk.decode(errors="replace")
            sys.stdout.write(text)
            sys.stdout.flush()
            buf = (buf + text)[-8000:]
        if re.search(r"(?i)(passphrase|recovery key)[^\n]*:", buf) and time.time() - last_sent > 15:
            time.sleep(1)
            proc.stdin.write((key.group(1) + "\r").encode())
            proc.stdin.flush()
            last_sent, buf = time.time(), ""
        m = re.search(r"SELFTEST-RESULT: (PASS|FAIL)", buf)
        if m:
            result = m.group(1)
            break
    if result:
        try:
            proc.wait(timeout=60)
        except subprocess.TimeoutExpired:
            pass
finally:
    if proc.poll() is None:
        proc.kill()

print(f"\n=== QEMU test: {result or 'TIMEOUT / no result'}")
sys.exit(0 if result == "PASS" else 1)
