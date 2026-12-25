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


def what_mounting_does():
    """Where macOS's own disk programs are, for when a disk doesn't come."""
    listed = subprocess.run(["ps", "-axo", "pid,stat,etime,command"], capture_output=True, text=True).stdout.splitlines()
    for line in listed:
        if "webdav" not in line: continue
        print("---", line)
        try: r = subprocess.run(["sudo", "-n", "sample", line.split()[0], "1", "-mayDie"], capture_output=True, text=True, timeout=20)
        except (OSError, subprocess.TimeoutExpired): continue
        print(r.stdout[:3000])


def fail(what):
    if "disk" in what: mac.tell("state"); what_mounting_does()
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
try:
    port = wait("the port", lambda: state(r"port=([1-9]\d*)")).group(1)
    mac.tell("invite storage-phone"); time.sleep(0.5)
    phone = Program("phone", "java", "-cp", f"{built}/storagephone.jar:{built}/json.jar", "StoragePhoneKt", "link", port, "storage-phone", shared)
    programs.append(phone)
    wait("the phone", lambda: state("online=1"), 60)
    time.sleep(1)
    m = menu()
    for text in ("Test Phone: connected (off)", "Send Files…", "Open Phone Storage", "Open Camera Photos", "Ring Phone", "DroidDrop Settings…"):
        if text not in m: fail(f"'{text}' is missing from the menu: {m}")
    mac.tell("menu-off ring"); mac.tell("menu-up storage")
    m = menu()
    if "Ring Phone" in m or m.index("Open Phone Storage") > m.index("Send Files…"): fail(f"the menu ignores the choices: {m}")
    print("ok  the phone icon's menu follows the settings")

    phone.tell("deny"); time.sleep(1)
    mac.tell("open")
    wait("the phone to be asked", lambda: "asked" in phone.said())
    if disk(): fail("mounted without permission")
    start = time.time()
    phone.tell("allow")
    d = wait("the disk", disk)
    wait("the app to know", lambda: state(r"storage=open"))
    print(f"ok  opens as soon as the phone allows it, as {d}, in {time.time() - start:.1f} s")
    if os.path.basename(d) != "Test Phone": fail(f"wrong name {d}")

    if sorted(n for n in os.listdir(d) if not n.startswith(".")) != ["DCIM", "note.txt"]: fail(f"wrong contents {os.listdir(d)}")
    run("cp", f"{d}/DCIM/Camera/Één.jpg", f"{folder}/copy.jpg")
    if digest(f"{folder}/copy.jpg") != digest(f"{shared}/DCIM/Camera/Één.jpg"): fail("the copy from the phone differs")
    big = f"{folder}/Big file é.bin"
    with open(big, "wb") as f:
        for _ in range(300): f.write(os.urandom(1_000_000))
    start = time.time()
    run("cp", big, d, seconds=120)
    print(f"ok  300 MB to the phone in {time.time() - start:.1f} s")
    copied = [n for n in os.listdir(shared) if n.startswith("Big")]
    if len(copied) != 1 or digest(f"{shared}/{copied[0]}") != digest(big): fail(f"the copy on the phone differs: {copied}")
    os.mkdir(f"{d}/New folder")
    os.rename(f"{d}/note.txt", f"{d}/New folder/renamed.txt")
    open(f"{d}/New folder/renamed.txt", "a").write(" world")
    if open(f"{shared}/New folder/renamed.txt").read() != "hello world": fail("renaming or adding to a file")
    run("xattr", "-w", "com.example.test", "x", f"{d}/New folder/renamed.txt")
    run("cp", "-R", f"{d}/New folder", f"{d}/Second")
    shutil.rmtree(f"{d}/New folder")
    if os.path.exists(f"{shared}/New folder") or open(f"{shared}/Second/renamed.txt").read() != "hello world": fail("copying or deleting a folder")
    litter = [n for _, ds, fs in os.walk(shared) for n in ds + fs if n.startswith(".")]
    if litter: fail(f"the Mac left files on the phone: {litter}")
    print("ok  copies, renames, changes and deletes, and leaves nothing behind on the phone")

    # macOS doesn't know this disk's free space, and that mustn't keep Finder from copying to it.
    os.rename(big, f"{folder}/From Finder.bin")
    script = f'tell application "Finder" to duplicate (POSIX file "{folder}/From Finder.bin" as alias) to (POSIX file "{d}/Second" as alias)'
    run("osascript", "-e", script, seconds=90)
    if digest(f"{shared}/Second/From Finder.bin") != digest(f"{folder}/From Finder.bin"): fail("Finder's copy differs")
    print("ok  Finder copies a big file to the phone too")

    if "Eject Phone Storage" not in menu(): fail("no Eject in the menu")
    mac.tell("eject")
    wait("it to be ejected", lambda: not disk() and state("storage=closed"))
    mac.tell("automatic on")
    d = wait("the disk to come by itself", disk)
    try: print("    Finder's disks:", subprocess.run(["osascript", "-e", 'tell application "Finder" to get name of every disk'],
                                                    capture_output=True, text=True, timeout=15).stdout.strip())
    except subprocess.TimeoutExpired: print("    Finder doesn't answer on this machine")
    run("diskutil", "unmount", d, seconds=30)  # like Finder's eject button
    wait("the app to notice", lambda: state("storage=closed"))
    phone.tell("away"); wait("the phone to be gone", lambda: state("online=0")); phone.tell("back")
    wait("the phone to be back", lambda: state("online=1")); time.sleep(3)
    if disk(): fail("came back right after it was ejected in Finder")
    mac.tell("automatic off"); mac.tell("automatic on")
    d = wait("the disk again", disk)
    print("ok  mounts by itself, but not after someone ejected it")

    phone.tell("away"); wait("the phone to be gone", lambda: state("online=0"))
    time.sleep(4); phone.tell("back")
    if open(f"{d}/Second/renamed.txt").read() != "hello world": fail("reading after a short interruption")
    if disk() != d: fail("a short interruption shouldn't remove the disk")
    phone.tell("away")
    wait("the phone to be gone", lambda: state("online=0"))
    m = menu()
    if "Send Files When Connected…" not in m or "Ring Phone (off)" not in m and "Ring Phone" in m: fail(f"the menu doesn't say what works without the phone: {m}")
    start = time.time()
    wait("the disk to go when the phone stays away", lambda: not disk(), 40)
    print(f"ok  survives a short interruption, and goes {time.time() - start:.0f} s after the phone does")
    phone.tell("back")
    wait("the disk when the phone is back", disk)

    mac.p.send_signal(signal.SIGKILL); mac.p.wait()
    if not disk(): fail("the test needs a disk left behind by the crash")
    mac = start_mac("mac-again")
    wait("the disk from before the crash to be cleaned up", lambda: not disk())
    if os.listdir(os.path.join(folder, "mac/Disks")): fail("empty folders were left behind")
    if not os.path.exists(f"{shared}/Second/renamed.txt"): fail("removing the disk removed files on the phone")
    print("ok  cleans up after a crash, and never touches the phone's files")
    print("ALL PASSED")
finally:
    for p in programs: p.p.kill()
    left = disk()
    if left: subprocess.run(["umount", "-f", left])
