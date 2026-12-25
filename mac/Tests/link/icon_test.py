#!/usr/bin/env python3
"""Notifications with the phone app's own icon, in macOS itself: allows them and clicks one like a person would.

    icon_test.py <test program, with NoteApp next to it> <empty folder> <folder for screenshots> [alarms]

With "alarms" it only looks at alarms, which are DroidDrop's own windows, so macOS has nothing to ask.
"""
import base64, json, os, re, struct, subprocess, sys, time, zlib

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "../../..")
sys.path.insert(0, os.path.join(ROOT, "android/app/src/test"))
from clip_peer import Phone
import Quartz, Vision  # pip install pyobjc-framework-Quartz pyobjc-framework-Vision
from Foundation import NSURL

binary, folder, shots = sys.argv[1], os.path.abspath(sys.argv[2]), os.path.abspath(sys.argv[3])
ONLY = sys.argv[4] if len(sys.argv) > 4 else None
os.makedirs(folder, exist_ok=True); os.makedirs(shots, exist_ok=True)
log = open(os.path.join(folder, "mac.log"), "w+")
mac = subprocess.Popen([binary, folder], stdin=subprocess.PIPE, stdout=log, stderr=subprocess.STDOUT, text=True)
PKG = "com.example.testmail"
home = os.path.join(folder, "Notification Apps", PKG)


def output(): return open(log.name).read()
def tell(line): mac.stdin.write(line + "\n"); mac.stdin.flush()
def shot(name): subprocess.run(["screencapture", "-x", os.path.join(shots, name + ".png")])


places = {}  # where that text is


def words(name):
    """Takes a picture of the top right, where notifications are, and reads the text in it. The log gets the picture too."""
    path = os.path.join(shots, name + ".jpg")
    subprocess.run(["screencapture", "-x", "-t", "jpg", "-R", f"{WIDTH - 420:.0f},0,420,260", path])
    ask = Vision.VNRecognizeTextRequest.alloc().init()
    Vision.VNImageRequestHandler.alloc().initWithURL_options_(NSURL.fileURLWithPath_(path), None).performRequests_error_([ask], None)
    places.clear()
    for r in ask.results() or []:
        box = r.boundingBox()
        places[r.topCandidates_(1)[0].string()] = (WIDTH - 420 + (box.origin.x + box.size.width / 2) * 420, (1 - box.origin.y - box.size.height / 2) * 260)
    text = " | ".join(places)
    print(f"    {name}: {text}\nPICTURE {name} {base64.b64encode(open(path, 'rb').read()).decode()}", flush=True)
    return text


def mouse(x, y, click=True):
    """Moves there like a hand would, because macOS only shows a notification's buttons under the pointer."""
    at = Quartz.CGEventGetLocation(Quartz.CGEventCreate(None))
    def send(kind, px, py):
        Quartz.CGEventPost(Quartz.kCGHIDEventTap, Quartz.CGEventCreateMouseEvent(None, kind, (px, py), Quartz.kCGMouseButtonLeft)); time.sleep(0.02)
    for i in range(1, 21): send(Quartz.kCGEventMouseMoved, at.x + (x - at.x) * i / 20, at.y + (y - at.y) * i / 20)
    time.sleep(0.8)
    if click: send(Quartz.kCGEventLeftMouseDown, x, y); time.sleep(0.05); send(Quartz.kCGEventLeftMouseUp, x, y)


def drag(x, y, by):
    mouse(x, y, click=False)
    def send(kind, px): Quartz.CGEventPost(Quartz.kCGHIDEventTap, Quartz.CGEventCreateMouseEvent(None, kind, (px, y), Quartz.kCGMouseButtonLeft)); time.sleep(0.02)
    send(Quartz.kCGEventLeftMouseDown, x)
    for i in range(1, 21): send(Quartz.kCGEventLeftMouseDragged, x + by * i / 20)
    send(Quartz.kCGEventLeftMouseUp, x + by)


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


def notifications():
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
    mouse(*MIDDLE, click=False); time.sleep(1); words("1-hover")
    # Its height depends on the language. A key press without the menu would end up somewhere else.
    mouse(*next((at for text, at in places.items() if text.startswith(("Options", "Opties"))), OPTIONS)); time.sleep(1)
    words("1-options")
    if not any(text.startswith(("Allow", "Sta toe")) for text in places): fail("the menu with Allow didn't open")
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
    w.sock.settimeout(60)
    print("ok  closing one here clears it on the phone")
    # What this Mac shows by itself stays away when it also comes from the phone.
    def twins():
        def answers(): return [l for l in output().splitlines() if l.startswith("TWINS")]
        n = len(answers()); tell("twins-state")
        return wait("its answer", lambda: answers()[n:])[0]
    tell("twins on"); print("   ", twins())
    if "sees=true" in twins():
        def native(n, title, text): tell("native " + json.dumps({"t": "note", "key": f"0|{PKG}|{n}|null|10123", "pkg": PKG, "app": "Test Mail", "title": title, "text": text}))
        time.sleep(7); mouse(WIDTH / 2, 500, click=False)
        native(30, "Anna", "Lunch at noon tomorrow?"); time.sleep(4); words("2-native")
        note(31, "Lunch at noon tomorrow?")
        wait("the phone's copy to stay away", lambda: "hidden=1" in twins())
        note(32, "Something else entirely"); wait("another one to come", lambda: not waiting()); time.sleep(3)
        note(33, "Something else entirely"); time.sleep(1)
        if "hidden=1" not in twins(): fail(f"its own notification isn't a twin: {twins()}")
        time.sleep(10)  # until the banners are gone, or the next one has to wait for them
        w.send({"t": "note", "key": "d1", "pkg": "com.discord", "app": "Discord", "title": "Anna", "text": "Are you coming later?", "msg": True, "time": time.time() * 1000})
        time.sleep(0.5); native(34, "Anna", "Are you coming later?")
        wait("the phone's copy to stay away when it's first", lambda: "hidden=2" in twins(), 6)
        print("ok  what this Mac also shows by itself comes once")
        time.sleep(7)
    else: print("--  macOS doesn't let this test read notifications")
    tell("twins off")

    # An alarm makes room for macOS's own notifications, when macOS lets us see where those are.
    tell("signals"); time.sleep(0.3)
    print([l for l in output().splitlines() if l.startswith("SIGNALS")][-1])
    if "follows=true" in output():
        tell("alarms on"); tell("stay 0"); mouse(WIDTH / 2, 500, click=False)
        w.send({"t": "alarm", "id": "room", "title": "Make room", "pkg": PKG, "app": "Test Mail", "time": time.time() * 1000}); time.sleep(2)
        words("3-room-before"); top = places["Make room"][1]
        note(20, "Coming through")
        def both(): words("3-room"); return "Coming through" in places and "Make room" in places
        wait("both on screen", both, 40)
        time.sleep(0.6); words("3-room-moved")
        if "Coming through" in places and places["Make room"][1] < places["Coming through"][1] + 30: fail(f"on top of each other: {places}")
        wait("the alarm to move back", lambda: "Coming through" not in words("3-room-after") and abs(places["Make room"][1] - top) < 4, 30)
        w.send({"t": "alarm-gone", "id": "room"}); time.sleep(1); tell("alarms off")
        print("ok  an alarm makes room for macOS's own notifications")
    else: print("--  macOS doesn't let this test see where notifications are")

    # An alarm of that app that nobody answers.
    tell("alarms on"); tell("stay 0")
    w.send({"t": "alarm", "id": "missed", "title": "Wake up early", "pkg": PKG, "app": "Test Mail", "time": time.time() * 1000}); time.sleep(2)
    if "Wake up early" not in words("3-alarm"): fail("no alarm on screen")
    tell("alarm swipe"); time.sleep(0.5)
    wait("the missed alarm to be posted", lambda: not waiting())
    mouse(WIDTH / 2, 500, click=False); time.sleep(1.5)
    w.send({"t": "note", "key": f"0|{PKG}|77|null|10123", "pkg": PKG, "app": "Test Mail", "title": "Missed alarm", "text": "7:00, Wake up early", "photo": False,
            "time": time.time() * 1000}); time.sleep(0.5)
    if waiting(): fail("the phone's own word about it came twice")
    # Earlier ones may still be waiting for their turn.
    wait("the missed alarm among macOS's notifications", lambda: "Missed alarm" in words("3-missed"), 40)
    w.send({"t": "alarm-gone", "id": "missed"}); time.sleep(5); tell("alarms off")
    print("ok  an alarm that nobody answered is in Notification Center, once")

    tell("icons off"); time.sleep(3); shot("3-off")
    if waiting(): fail("turning it off leaves notifications")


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
    if ONLY != "alarms": notifications()
    w.sock.settimeout(8)

    # ---- Alarms, in a window of DroidDrop's own ----
    CLOCK = "com.example.clock"
    tell("alarms on"); tell("stay 0")
    def ring(id, title):
        mouse(WIDTH / 2, 500, click=False)
        w.send({"t": "alarm", "id": id, "title": title, "pkg": CLOCK, "time": time.time() * 1000}); time.sleep(2)
        if title not in words(f"4-{id}"): fail(f"no alarm called {title} on screen")
    def gone(id, title):
        time.sleep(1.5); mouse(WIDTH / 2, 500, click=False)
        if title in words(f"4-{id}-gone"): fail(f"{title} is still on screen")
    def choose(id, title, button, kind):
        ring(id, title)
        mouse(*places[button])
        if expect(w, kind)[0]["id"] != id: fail(f"{kind} for another alarm")
        time.sleep(0.5); words(f"4-{id}-chosen")
        w.send({"t": "alarm-gone", "id": id}); gone(id, title)
    ring("ring1", "Wake up")
    while expect(w, "icon-ask")[0]["pkg"] != CLOCK: pass  # the other test's alarm asked for one too
    w.send({"t": "app-icon", "pkg": CLOCK}, icon())
    time.sleep(20)
    if "Wake up" not in words("4-ring1-later"): fail("an alarm doesn't stay on screen until it stops")
    tell("glass clear"); time.sleep(1)
    if "Wake up" not in words("4-ring1-clear"): fail("clear glass can't be read")
    tell("glass regular")
    w.send({"t": "alarm-gone", "id": "ring1"}); gone("ring1", "Wake up")
    print("ok  an alarm shows with the clock's icon, and goes away when it stops on the phone")
    # A Mac without speakers can't play it.
    if subprocess.run(["afplay", "/System/Library/Sounds/Tink.aiff"], capture_output=True).returncode == 0:
        def playing(): return subprocess.run(["pgrep", "-f", "afplay /System/Library/Sounds/Tink"], capture_output=True).returncode == 0
        tell("sound again"); ring("ring9", "Loud")
        wait("the sound, again and again", playing, 5); time.sleep(2); wait("the sound to repeat", playing, 5)
        w.send({"t": "alarm-gone", "id": "ring9"}); time.sleep(2)
        if any(playing() or time.sleep(0.2) for _ in range(10)): fail("it still sounds after the alarm stopped")
        print("ok  the alarm's sound repeats, and stops with it")
    else: print("--  this Mac can't play sound")
    tell("sound none")
    choose("ring2", "Swimming", "Dismiss", "alarm-dismiss")
    choose("ring3", "Groceries", "Snooze", "alarm-snooze")
    print("ok  one click on Dismiss or Snooze goes to the phone")
    # Two at once, one with a long name.
    long = "Take the bread out of the oven and call back about the appointment on Thursday afternoon"
    ring("ring6", "Tea"); ring("ring7", long[:20])
    w.send({"t": "alarm", "id": "ring8", "title": long, "pkg": CLOCK, "time": time.time() * 1000}); time.sleep(2)
    subprocess.run(["screencapture", "-x", "-R", f"{WIDTH - 420:.0f},0,420,500", os.path.join(shots, "4-three.png")])
    for id in ("ring6", "ring7", "ring8"): w.send({"t": "alarm-gone", "id": id})
    gone("ring8", "Tea")
    print("ok  several alarms at once")
    before = output().count("MISSED")
    ring("ring4", "Laundry")
    drag(WIDTH - 250, places["Laundry"][1], 200); gone("ring4", "Laundry")
    tell("stay 5"); time.sleep(0.3)
    ring("ring5", "Dentist"); time.sleep(5); gone("ring5", "Dentist")
    tell("alarms-state"); time.sleep(0.3)
    if "ALARMS Laundry,Dentist" not in output(): fail("the menu forgot an alarm that still rings")
    if "MISSED Missed alarm Laundry" not in output() or "MISSED Missed alarm Dentist" not in output(): fail("they weren't answered, so missed")
    if output().count("MISSED") != before + 2: fail("only alarms without an answer are missed")
    print("ok  swiping an alarm away, and how long it stays")
    tell("alarms off")

    print("ALL PASSED")
except BaseException:
    shot("FAILED")
    print("--- Mac log ---\n" + output()[-3000:])
    raise
finally:
    mac.kill()
    subprocess.run(["pkill", "-x", "NoteApp"])
