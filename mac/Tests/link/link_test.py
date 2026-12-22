#!/usr/bin/env python3
"""End-to-end test: a stand-in phone against the real Mac code. Files land in the real Downloads folder.

    link_test.py <test program> <empty folder>
"""
import os, re, shutil, stat, subprocess, sys, time, uuid

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "../../..")
sys.path.insert(0, os.path.join(ROOT, "android/app/src/test"))
from clip_peer import Phone

binary, folder = sys.argv[1], os.path.abspath(sys.argv[2])
os.makedirs(folder, exist_ok=True)
log = open(os.path.join(folder, "mac.log"), "w+")
mac = subprocess.Popen([binary, folder], stdin=subprocess.PIPE, stdout=log, stderr=subprocess.STDOUT, text=True)
DOWNLOADS = os.path.expanduser("~/Downloads")
name = f"Test {uuid.uuid4().hex[:8]}.bin"


def output(): return open(log.name).read()
def tell(line): mac.stdin.write(line + "\n"); mac.stdin.flush()


def fail(what): raise SystemExit(f"FAILED: {what}\n--- Mac log ---\n{output()}")


def wait(what, check, seconds=20):
    end = time.time() + seconds
    while time.time() < end:
        try:
            r = check()
            if r: return r
        except (ConnectionError, OSError): pass
        time.sleep(0.2)
    fail("waiting for " + what)


def state(pattern):
    tell("state"); time.sleep(0.3)
    lines = [l for l in output().splitlines() if l.startswith("STATE")]
    return bool(lines) and re.search(pattern, lines[-1])


def expect(w, kind):
    while True:
        h, p = w.recv()
        if h["t"] == kind: return h, p


def send_file(w, fid, filename, data, chunk=500_000):
    w.send({"t": "file-begin", "id": fid, "name": filename, "size": len(data)})
    for i in range(0, len(data), chunk): w.send({"t": "file-data", "id": fid}, data[i:i + chunk])
    w.send({"t": "file-end", "id": fid})


def receive_file(w):
    begin, _ = expect(w, "file-begin")
    data = b""
    while True:
        h, p = w.recv()
        if h["t"] == "file-data": data += p
        elif h["t"] == "file-end": return begin, data


try:
    port = int(wait("the port", lambda: state(r"port=([1-9]\d*)")).group(1))
    phone, codes = Phone(port=port, name="Test Phone"), []
    try: phone.pair(); fail("a phone that wasn't invited could pair")
    except PermissionError: print("ok  a phone has to be invited over the photo connection first")
    tell(f"invite {phone.id}"); time.sleep(0.5)
    phone.pair(codes.append)
    wait("the phone to be saved", lambda: state("phones=1"))
    mode = stat.S_IMODE(os.stat(os.path.join(folder, "linked-phones.json")).st_mode)
    if mode != 0o600: fail(f"the keys are readable by others: {oct(mode)}")
    print("ok  pairs, and keeps the key to itself")
    try: phone.connect(key=bytes(32)); fail("wrong key accepted")
    except PermissionError: fail("known phone refused")
    except Exception as e: print("ok  the right id with a wrong key gets nothing:", type(e).__name__)

    w = phone.connect()
    wait("online", lambda: state("online=1"))
    w.send({"t": "status", "battery": 57, "charging": True})
    wait("the battery level", lambda: state("battery=57,true"))
    w.send({"t": "note", "key": "k", "pkg": "org.example", "app": "Example", "title": "Hi", "text": "there", "reply": True})
    w.send({"t": "something-new"})
    w.send({"t": "mac-ask"})
    about = expect(w, "mac")[0]
    print("    ", about)
    real = lambda key: subprocess.check_output(["sysctl", "-n", key], text=True).strip()
    if about["memory"] != int(real("hw.memsize")) or about["chip"] != real("machdep.cpu.brand_string"): fail("wrong memory or chip")
    if not about["model"] or not about["system"].startswith("macOS "): fail("no model or system")
    if not 0 < about["free"] <= about["disk"]: fail("wrong storage")
    print("ok  tells the phone about this Mac")
    print("ok  battery, and unknown messages do no harm")

    tell("ring")
    if expect(w, "ring")[0]["on"] is not True: fail("ring")
    w.send({"t": "ringing", "on": True})
    wait("ringing", lambda: state("ringing=1"))
    tell("ring")
    if expect(w, "ring")[0]["on"] is not False: fail("the second click should stop it")
    print("ok  the bell starts and stops ringing")

    data = os.urandom(9_000_001)
    send_file(w, "f1", f"../../{name}", data)
    if expect(w, "file-ok")[0]["id"] != "f1": fail("wrong confirmation")
    if open(os.path.join(DOWNLOADS, name), "rb").read() != data: fail("the file differs")
    send_file(w, "f1", name, data); expect(w, "file-ok")
    send_file(w, "f2", name, b"other"); expect(w, "file-ok")
    second = name.replace(".bin", " (2).bin")
    if open(os.path.join(DOWNLOADS, second), "rb").read() != b"other": fail("the second file overwrote something")
    if os.path.exists(os.path.join(DOWNLOADS, name.replace(".bin", " (3).bin"))): fail("a repeated file was saved twice")
    print("ok  files from the phone land in Downloads, never outside it or over another file")

    w.send({"t": "file-begin", "id": "f3", "name": "half.bin", "size": 10})
    w.send({"t": "file-data", "id": "f3"}, b"half")
    w.send({"t": "file-end", "id": "f3"})
    expect(w, "file-error")
    if os.path.exists(os.path.join(DOWNLOADS, "half.bin")): fail("an incomplete file was saved")
    print("ok  an incomplete file is refused")

    a, b = os.path.join(folder, "Één.bin"), os.path.join(folder, "empty.txt")
    big = os.urandom(20_000_000)
    open(a, "wb").write(big); open(b, "wb").close()
    tell(f"send {a}"); tell(f"send {b}")
    begin, got = receive_file(w)
    if got != big or begin["size"] != len(big): fail("the phone got another file")
    w.send({"t": "file-ok", "id": begin["id"]})
    begin, got = receive_file(w)
    if begin["name"] != "empty.txt" or got: fail(f"wrong second file {begin}")
    w.sock.close()  # gone before confirming
    time.sleep(1)
    w = phone.connect()
    again, _ = receive_file(w)
    if again["id"] != begin["id"]: fail("an unconfirmed file should be sent again")
    w.send({"t": "file-ok", "id": again["id"]})
    wait("both to be done", lambda: output().count("LOG Sent ") == 2)
    print("ok  files to the phone go one by one, and again after a lost connection")

    tell("forget")
    try:
        while True: w.recv()
    except Exception: pass
    try: phone.connect(); fail("a forgotten phone got in")
    except PermissionError: print("ok  unpairing ends the connection for good")
    print("ALL PASSED")
finally:
    mac.kill()
    for f in os.listdir(DOWNLOADS):
        if f.startswith(name[:-4]): os.remove(os.path.join(DOWNLOADS, f))
