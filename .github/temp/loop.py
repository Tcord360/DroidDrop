#!/usr/bin/env python3
"""The phone's storage in macOS itself: the Mac app's code mounts a folder shared by the phone app's code.

    storage_test.py <folder with linktest and storagephone.jar> <empty folder>
"""
import hashlib, os, re, shutil, signal, subprocess, sys, time

built, folder = map(os.path.abspath, sys.argv[1:3])
shared = os.path.join(folder, "phone")
os.makedirs(os.path.join(shared, "DCIM/Camera"))
open(os.path.join(shared, "DCIM/Camera/Één.jpg"), "wb").write(os.urandom(3_000_000))
open(os.path.join(shared, "note.txt"), "w").write("hello")


class Program:
    def __init__(self, name, *command):
        self.log = open(os.path.join(folder, name + ".log"), "w+")
        self.p = subprocess.Popen(command, stdin=subprocess.PIPE, stdout=self.log, stderr=subprocess.STDOUT, text=True)

    def tell(self, line): self.p.stdin.write(line + "\n"); self.p.stdin.flush()
    def said(self): return open(self.log.name).read()


programs = []
def start_mac(name):
    m = Program(name, os.path.join(built, "linktest"), os.path.join(folder, "mac"))
    programs.append(m)
    return m


def fail(what):
    print("--- mount ---", subprocess.run("mount", capture_output=True, text=True).stdout)
    for p in programs: print("---", p.log.name, "---\n" + p.said()[-4000:])
    raise SystemExit("FAILED: " + what)


def wait(what, check, seconds=30):
    end = time.time() + seconds
    while time.time() < end:
        r = check()
        if r: return r
        time.sleep(0.3)
    fail("waiting for " + what)


def state(pattern):
    mac.tell("state"); time.sleep(0.2)
    lines = [l for l in mac.said().splitlines() if l.startswith("STATE")]
    return bool(lines) and re.search(pattern, lines[-1])


def disk():
    found = re.findall(r"^http://127\.0\.0\.1:\d+/dropdroid-\S* on (/.*) \(", subprocess.run("mount", capture_output=True, text=True).stdout, re.M)
    return found[0] if found else None


def run(*command, seconds=60):
    try: r = subprocess.run(command, capture_output=True, text=True, timeout=seconds)
    except subprocess.TimeoutExpired: fail(f"{command} takes too long")
    if r.returncode: fail(f"{command}: {r.stderr or r.stdout}")
    return r.stdout


def digest(path): return hashlib.sha256(open(path, "rb").read()).hexdigest()


def menu():
    before = mac.said().count("MENU")
    mac.tell("menu")
    wait("the menu", lambda: mac.said().count("MENU") > before)
    return [l for l in mac.said().splitlines() if l.startswith("MENU")][-1]


os.makedirs(os.path.join(folder, "mac"))
mac = start_mac("mac")
def stuck():
    mac.tell("state"); time.sleep(0.3)
    print(mac.said().splitlines()[-3:], phone.said().splitlines()[-4:])
    ps = subprocess.run("ps -axo pid,ppid,stat,etime,command | grep -i webdav | grep -v grep", shell=True, capture_output=True, text=True).stdout
    print(ps)
    for l in ps.splitlines():
        pid = l.split()[0]
        print(subprocess.run(f"sudo sample {pid} 1 -mayDie 2>&1 | head -60; sudo lsof -nP -p {pid} | grep -E 'TCP|unix|Disks'", shell=True, capture_output=True, text=True).stdout)
    print(subprocess.run(f"sudo sample {mac.p.pid} 1 -mayDie 2>&1 | grep -iE 'thread|storage|mount|wait' | head -40; sudo lsof -nP -p {mac.p.pid} | grep TCP; ls -la '{folder}/mac/Disks'; log show --last 1m --predicate 'process CONTAINS \"webdav\" OR eventMessage CONTAINS \"webdav\"' --style compact | tail -40", shell=True, capture_output=True, text=True).stdout, flush=True)
try:
    port = wait("the port", lambda: state(r"port=([1-9]\d*)")).group(1)
    mac.tell("invite storage-phone"); time.sleep(0.5)
    phone = Program("phone", "java", "-cp", f"{built}/storagephone.jar:{built}/json.jar", "StoragePhoneKt", "link", port, "storage-phone", shared)
    programs.append(phone)
    wait("the phone", lambda: state("online=1"), 60); time.sleep(1)
    big = f"{folder}/From Finder.bin"
    with open(big, "wb") as f:
        for _ in range(100): f.write(os.urandom(1_000_000))
    mac.tell("open"); d = wait("the disk", disk); wait("open", lambda: state("storage=open"))
    slow, times = 0, []
    began, i = time.time(), 0
    while time.time() - began < 780 and slow < 3:
        i += 1
        if i % 2:
            try: subprocess.run(["osascript", "-e", f'tell application "Finder" to duplicate (POSIX file "{big}" as alias) to (POSIX file "{d}" as alias) with replacing'], capture_output=True, timeout=60)
            except subprocess.TimeoutExpired: print("finder slow")
        mac.tell("automatic off"); mac.tell("eject")
        t = time.time()
        while disk() or not state("storage=closed"):
            if time.time() - t > 30: print(i, "eject stuck"); stuck(); break
        e = time.time() - t
        t = time.time(); mac.tell("automatic on"); told = False
        while not disk():
            if time.time() - t > 6 and not told: told = True; slow += 1; print(f"--- round {i}: no disk after 6 s"); stuck()
            if time.time() - t > 60: print("never came"); break
            time.sleep(0.1)
        times.append(round(time.time() - t, 1))
        print(i, f"eject {e:.1f} mount {times[-1]}", flush=True)
        if told: stuck()
        if not disk(): mac.tell("automatic off"); mac.tell("automatic on"); d = wait("a retry", disk, 60)
        d = disk(); wait("open", lambda: state("storage=open"))
    print("rounds", i, "slow", slow, "max", max(times))
finally:
    for p in programs: p.p.kill()
    left = disk()
    if left: subprocess.run(["umount", "-f", left])
