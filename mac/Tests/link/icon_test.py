#!/usr/bin/env python3
"""Notifications with the phone app's own icon, in macOS itself: allows them and clicks one like a person would.

    icon_test.py <test program, with NoteApp next to it> <empty folder> <folder for screenshots>
"""
import os, re, struct, subprocess, sys, time, zlib

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "../../..")
sys.path.insert(0, os.path.join(ROOT, "android/app/src/test"))
from clip_peer import Phone
import Quartz  # pip install pyobjc-framework-Quartz

binary, folder, shots = sys.argv[1], os.path.abspath(sys.argv[2]), os.path.abspath(sys.argv[3])
os.makedirs(folder, exist_ok=True); os.makedirs(shots, exist_ok=True)
log = open(os.path.join(folder, "mac.log"), "w+")
mac = subprocess.Popen([binary, folder], stdin=subprocess.PIPE, stdout=log, stderr=subprocess.STDOUT, text=True)
PKG = "com.example.testmail"
home = os.path.join(folder, "Notification Apps", PKG)


def output(): return open(log.name).read()
def tell(line): mac.stdin.write(line + "\n"); mac.stdin.flush()
def shot(name): subprocess.run(["screencapture", "-x", os.path.join(shots, name + ".png")])


def mouse(x, y, click=True):
    """Moves there like a hand would, because macOS only shows a notification's buttons under the pointer."""
    at = Quartz.CGEventGetLocation(Quartz.CGEventCreate(None))
    def send(kind, px, py):
        Quartz.CGEventPost(Quartz.kCGHIDEventTap, Quartz.CGEventCreateMouseEvent(None, kind, (px, py), Quartz.kCGMouseButtonLeft)); time.sleep(0.02)
    for i in range(1, 21): send(Quartz.kCGEventMouseMoved, at.x + (x - at.x) * i / 20, at.y + (y - at.y) * i / 20)
    time.sleep(0.8)
    if click: send(Quartz.kCGEventLeftMouseDown, x, y); time.sleep(0.05); send(Quartz.kCGEventLeftMouseUp, x, y)


def key(code):
    for down in (True, False): Quartz.CGEventPost(Quartz.kCGHIDEventTap, Quartz.CGEventCreateKeyboardEvent(None, code, down)); time.sleep(0.05)


# The newest notification is at the top right of the screen.
WIDTH = Quartz.CGDisplayBounds(Quartz.CGMainDisplayID()).size.width
MIDDLE, OPTIONS, CLOSE = (WIDTH - 200, 70), (WIDTH - 50, 95), (WIDTH - 356, 46)


def fail(what):
    shot("FAILED")
    for root, _, files in os.walk(os.path.join(folder, "Notification Apps")): print(root, files)
    raise SystemExit(f"FAILED: {what}\n--- Mac log ---\n{output()}")


def wait(what, check, seconds=20):
    end = time.time() + seconds
    while time.time() < end:
        r = check()
        if r: return r
        time.sleep(0.3)
    fail("waiting for " + what)


def state(pattern):
    tell("state"); time.sleep(0.3)
    lines = [l for l in output().splitlines() if l.startswith("STATE")]
    return bool(lines) and re.search(pattern, lines[-1])


def expect(w, kind):
    while True:
        h, p = w.recv()
        if h["t"] == kind: return h, p


def icon(size=512):
    """A red square with a white one in it."""
    def pixel(x, y): return b"\xff\xff\xff" if abs(x - size / 2) < size / 5 and abs(y - size / 2) < size / 5 else b"\xd2\x28\x28"
    rows = b"".join(b"\0" + b"".join(pixel(x, y) for x in range(size)) for y in range(size))
    def part(kind, data): return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))
    return b"\x89PNG\r\n\x1a\n" + part(b"IHDR", struct.pack(">2I5B", size, size, 8, 2, 0, 0, 0)) + part(b"IDAT", zlib.compress(rows)) + part(b"IEND", b"")


def read(name):
    try: return open(os.path.join(home, name)).read()
    except OSError: return None


def waiting(): return [n for n in os.listdir(os.path.join(home, "in")) if n.endswith(".json")]


try:
    # GitHub's Macs start with a message about their own background item.
    mouse(*MIDDLE, click=False); mouse(*CLOSE); mouse(WIDTH / 2, 500, click=False); time.sleep(1)
    port = int(wait("the port", lambda: state(r"port=([1-9]\d*)")).group(1))
    phone = Phone(port=port, name="Test Phone")
    tell(f"invite {phone.id}"); time.sleep(0.5)
    phone.pair(lambda code: None)
    w = phone.connect()
    w.sock.settimeout(60)
    wait("online", lambda: state("online=1"))
    tell("opens webApp"); tell("icons on"); time.sleep(0.3)
    def note(n, text): w.send({"t": "note", "key": f"0|{PKG}|{n}|null|10123", "pkg": PKG, "app": "Test Mail", "title": "Anna", "text": text,
                               "photo": False, "site": "example.com", "time": time.time() * 1000})
    note(1, "First")
    if expect(w, "icon-ask")[0]["pkg"] != PKG: fail("asked for another icon")
    w.send({"t": "app-icon", "pkg": PKG}, icon())
    wait("its own app", lambda: os.path.isdir(os.path.join(home, "Test Mail.app")))
    # The folder is there a moment before its signature.
    wait("its signature", lambda: subprocess.run(["codesign", "--verify", "--strict", os.path.join(home, "Test Mail.app")], capture_output=True).returncode == 0)
    time.sleep(35); shot("1-allow")  # the question has to stay until someone answers it
    mouse(*MIDDLE, click=False); time.sleep(1); shot("1-hover")
    mouse(*OPTIONS); time.sleep(1); shot("1-options")
    key(125); time.sleep(0.3); key(36)  # down to Allow, and return
    wait("the answer", lambda: read("allowed") == "yes")
    print("ok  makes an app with the phone app's name and icon, and macOS asks about it")

    note(2, "Lunch tomorrow?")
    wait("it to be posted", lambda: not waiting())
    time.sleep(2); shot("2-notification")
    mouse(*MIDDLE); time.sleep(1); shot("2-clicked")
    wait("the website", lambda: "OPEN any https://example.com/" in output())
    print("ok  a click on it opens the app's website")

    note(3, "Third"); note(4, "Fourth")
    wait("them to be posted", lambda: not waiting())
    time.sleep(2); w.send({"t": "note-gone", "key": f"0|{PKG}|4|null|10123"})
    time.sleep(3)
    if waiting(): fail("a notification that's gone on the phone stays")
    # The last click counts even when the small app has quit.
    subprocess.run(["pkill", "-x", "NoteApp"]); time.sleep(1)
    before = output().count("OPEN any")
    note(5, "After it quit")
    wait("it to be posted", lambda: not waiting())
    time.sleep(1.5); subprocess.run(["pkill", "-x", "NoteApp"])
    mouse(*MIDDLE)
    wait("the website again", lambda: output().count("OPEN any") > before)
    print("ok  a click also works when the small app isn't running")

    # A banner stays for only five seconds. On a slow Mac it can be gone before the pointer is there, so there are more tries.
    w.sock.settimeout(8)
    for n in range(6, 12):
        note(n, f"Close {n}")
        wait("it to be posted", lambda: not waiting())
        mouse(*MIDDLE, click=False); mouse(*CLOSE)
        try: key_closed = expect(w, "note-dismiss")[0]["key"]
        except TimeoutError: continue
        if key_closed != f"0|{PKG}|{n}|null|10123": fail(f"closed another one on the phone: {key_closed}")
        break
    else: fail("closing one here doesn't reach the phone")
    print("ok  closing one here clears it on the phone")
    tell("icons off"); time.sleep(3); shot("3-off")
    if waiting(): fail("turning it off leaves notifications")
    print("ALL PASSED")
except BaseException:
    shot("FAILED")
    print("--- Mac log ---\n" + output()[-3000:])
    raise
finally:
    mac.kill()
    subprocess.run(["pkill", "-x", "NoteApp"])
