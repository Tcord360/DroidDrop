#!/usr/bin/env python3
"""End-to-end test: a stand-in phone against the real Mac code. Files land in the real Downloads folder.

    link_test.py <test program> <empty folder>
"""
import json, os, re, shutil, stat, subprocess, sys, time, uuid

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "../../..")
sys.path.insert(0, os.path.join(ROOT, "android/app/src/test"))
from clip_peer import Phone, video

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


def picture_lag(phone, w, confirms, mbit=6, seconds=6):
    """How far behind the picture runs on slow Wi-Fi: what's still on its way when the screen stops moving, in seconds."""
    w.send({"t": "mac-screen-start", "seen": confirms, "pointer": confirms})
    s = phone.connect(tunnel=expect(w, "mac-screen")[0]["id"])
    tell("busy on")
    start = free = time.time()
    pictures = 0
    def take():
        nonlocal pictures
        h, p = s.recv()
        if h["t"] == "frame": pictures += 1
        if "n" in h: s.send({"t": "seen", "n": h["n"]})
        return len(p)
    while time.time() - start < seconds:
        free = max(free, time.time() - 0.01) + take() * 8 / (mbit * 1e6)
        time.sleep(max(0, free - time.time()))
    shown = pictures
    tell("busy off")
    rest = 0
    # Everything that's here within a moment was already underway.
    end = time.time() + 0.3
    s.sock.settimeout(1)
    try:
        while time.time() < end: rest += take()
    except OSError: pass
    w.send({"t": "mac-screen-stop"}); s.sock.close()
    time.sleep(1)
    print(f"    {'confirming' if confirms else 'not confirming'}, {mbit} Mbit/s: {shown / seconds:.0f} pictures/s, {rest * 8 / mbit / 1e6:.2f} s behind")
    return rest * 8 / mbit / 1e6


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

    # ---- Which apps send notifications, and what a click opens ----
    if output().count("APPS"): fail("no apps yet")
    def apps(): tell("apps-state"); time.sleep(0.3); return [l for l in output().splitlines() if l.startswith("APPS")][-1]
    if apps() != "APPS  1": fail(f"before the phone told its apps: {apps()}")
    a = {"org.muted": True, "org.example": True}
    def tell_apps(): w.send({"t": "apps", "apps": [{"pkg": k, "name": k, "on": v} for k, v in a.items()]})
    tell_apps()
    if expect(w, "apps-set")[0] != {"t": "apps-set", "pkg": "org.muted", "on": False}: fail("an app muted here before should go to the phone")
    if apps() != "APPS org.muted=false,org.example=true 0": fail(f"after handing it over: {apps()}")
    tell("app org.example off")
    if expect(w, "apps-set")[0] != {"t": "apps-set", "pkg": "org.example", "on": False}: fail("turning one app off")
    tell("apps on")
    if expect(w, "apps-set")[0] != {"t": "apps-set", "on": True}: fail("Select All")
    if apps() != "APPS org.muted=true,org.example=true 0": fail(f"after Select All: {apps()}")
    print("ok  the phone's apps can be chosen here, one by one or all at once")

    mail = json.dumps({"t": "note", "key": "m1", "pkg": "com.google.android.gm", "title": "Anna", "text": "Dinner", "sub": "me@gmail.com"})
    clock = json.dumps({"t": "note", "key": "c1", "pkg": "com.example.clock", "title": "Timer"})
    opened = lambda: [l for l in output().splitlines() if l.startswith("OPEN")]
    tell("click " + mail)
    wait("Gmail", lambda: opened() and opened()[-1].startswith("OPEN any https://mail.google.com/mail/?authuser=me%40gmail.com#search/from%3A%28anna%29%20subject%3A%28dinner%29"))
    tell("opens browser"); tell("click " + mail)
    wait("Gmail in the browser", lambda: opened()[-1].startswith("OPEN browser https://mail.google.com/"))
    tell("click " + clock)  # no website: the phone's screen
    ask = expect(w, "screen-ask")[0]
    if (ask["note"], ask["pkg"]) != ("c1", "com.example.clock"): fail(f"the screen should open the notification: {ask}")
    tell("screen-close"); expect(w, "touch-stop")
    tell("opens phone"); tell("click " + mail)
    if expect(w, "screen-ask")[0]["note"] != "m1": fail("the phone should open the mail")
    tell("screen-close"); expect(w, "touch-stop")
    if len(opened()) != 2: fail(f"opened too much: {opened()}")
    print("ok  a click opens the website, the browser, or the notification on the phone's screen")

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

    # ---- The phone as trackpad and keyboard ----
    def events(): return [l for l in output().splitlines() if l.startswith("EVENT")]
    def control(k, **m): w.send(dict(m, t="input", k=k))

    control("text", s="nobody asked")
    tell("control no")
    w.send({"t": "control-start"})
    if expect(w, "control")[0]["allowed"] is not False: fail("control without macOS's permission")
    tell("control yes")
    if expect(w, "control")[0]["allowed"] is not True: fail("the phone should hear when macOS allows it")
    if events(): fail(f"input before control started: {events()}")
    control("move", x=30, y=20)
    for _ in range(2): control("button", b="left", on=True); control("button", b="left", on=False)
    control("text", s="Hé 😀\n")
    control("key", key="c", mods=["cmd"])
    control("key", key="up", mods=["ctrl"])
    control("scroll", p="begin"); control("scroll", p="move", x=0, y=-20); control("scroll", p="end", x=0, y=-900)
    wait("scrolling to roll out", lambda: any("momentum=3" in e for e in events()))
    text = "\n".join(events())
    for want in (r"type=5 ", r"type=1 .*clicks=1", r"type=2 .*clicks=2", r"type=10 .*text=Hé 😀", r"type=10 .*code=36",
                 r"type=10 flags=1048576 code=8 ", r"type=10 flags=\d+ code=126", r"type=22 .*y=-36 phase=2", r"momentum=1"):
        if not re.search(want, text): fail(f"no {want} in:\n{text}")
    control("button", b="left", on=True)
    wait("the button to go down", lambda: events()[-1].startswith("EVENT type=1 "))
    w.sock.close()
    wait("the button to come up when the phone is gone", lambda: events()[-1].startswith("EVENT type=2 "))
    w = phone.connect(); wait("online", lambda: state("online=1"))
    print("ok  the phone moves, clicks, scrolls and types, and never leaves a button pressed")
    tell("control-real"); wait("macOS's answer", lambda: "MOVED" in output())
    said = {l.split(" ", 1)[0]: l for l in output().splitlines() if l.split(" ")[0] in ("PREFLIGHT", "REAL", "MOVED")}
    print("    on this Mac:", said)
    if "REAL true" == said["REAL"] and said["MOVED"] == "MOVED 0 0": fail("macOS allows it, but the pointer didn't move")
    if "REAL false" == said["REAL"] and said["MOVED"] != "MOVED 0 0": fail("the pointer moves, but it says macOS doesn't allow it")

    # ---- The Mac's trackpad and keyboard on the phone ----
    tell("touch"); expect(w, "touch-start")
    w.send({"t": "touch-state", "on": False, "allowed": False, "typing": True})
    wait("the window to explain", lambda: (tell("capture"), time.sleep(0.3), "CAPTURE notAllowed" in output())[-1])
    w.send({"t": "touch-state", "on": True, "allowed": True, "typing": True})
    def captured(): tell("capture"); time.sleep(0.3); return "CAPTURE controlling" in output()
    end = time.time() + 10
    while not captured() and time.time() < end: pass
    if captured():
        for e in ("move", "click", "right", "text"): tell("event " + e)
        got = []
        while len(got) < 8: got.append(expect(w, "touch")[0])
        short = [tuple(v for k, v in sorted(m.items()) if k != "t") for m in got]
        want = [("move", 7, -3), ("left", "button", True), ("left", "button", False), ("back", "do"), ("text", "a"),
                ("key", "return", False), ("back", "do"), ("home", "do")]
        if short != want and [sorted(map(str, a)) for a in short] != [sorted(map(str, a)) for a in want]: fail(f"the phone got {short}")
        tell("release"); wait("the pointer back", lambda: "CAPTURE ready" in output())
        print("ok  this Mac's trackpad and keyboard go to the phone, and come back")
    else:
        print("--  the window can't get the focus on this test Mac, so catching the pointer wasn't tested:", output().splitlines()[-1])

    # ---- The phone's screen in a window ----
    tell("screen")
    ask = expect(w, "screen-ask")[0]
    if expect(w, "touch-start")[0]["screen"] is not True: fail("the window should say it has its own pointer")
    w.send({"t": "touch-state", "on": True, "allowed": True, "typing": True})
    try: phone.connect(tunnel="made-up").recv(); fail("a made-up id got a connection")
    except (ConnectionError, OSError): pass
    s = phone.connect(tunnel=ask["id"])
    config, pictures = video()
    s.send({"t": "format", "w": 640, "h": 400}, config)
    s.send({"t": "frame", "key": False}, pictures[1][1])  # nothing to build on yet: skipped
    for key, p in pictures: s.send({"t": "frame", "key": key}, p); time.sleep(0.01)
    def screen(): tell("screen-state"); time.sleep(0.3); return [l for l in output().splitlines() if l.startswith("SCREEN")][-1]
    wait("the pictures", lambda: screen() == f"SCREEN showing true {len(pictures)} 640")
    tell("opens phone"); tell("click " + mail)
    if expect(w, "note-open")[0] != {"t": "note-open", "key": "m1", "pkg": "com.google.android.gm"}: fail("a click while the screen shows")
    s.sock.close()
    wait("the window to say it ended", lambda: screen().startswith("SCREEN ended"))
    tell("screen-close"); expect(w, "touch-stop")
    print("ok  the phone's screen plays in a window")

    # ---- This Mac's screen ----
    tell("may-capture"); wait("macOS's answer", lambda: "MAYCAPTURE" in output())
    w.send({"t": "mac-screen-start", "seen": True, "pointer": True})
    m = expect(w, "mac-screen")[0]
    if "MAYCAPTURE true" not in output():
        if m["allowed"]: fail("it promised a picture macOS doesn't allow")
        print("--  this test Mac doesn't allow screen recording, so only the refusal was tested")
    else:
        s = phone.connect(tunnel=m["id"])
        h, config = s.recv()
        while h["t"] == "pointer": h, config = s.recv()  # may come before the first picture is ready
        if h["t"] != "format" or h["w"] < 600: fail(f"no format first: {h}")
        if not (0 <= m["x"] <= 1 and 0 <= m["y"] <= 1): fail(f"no place for the pointer: {m}")
        h, p = expect(s, "frame")
        if h != {"t": "frame", "key": True, "n": 1} or p[:4] != b"\0\0\0\1" or p[4] & 31 not in (5, 6): fail(f"the first picture doesn't stand on its own: {h} {p[:8]}")
        open(os.path.join(folder, "mac-screen.h264"), "wb").write(config + p)
        w.send({"t": "control-start"}); expect(w, "control")
        before = len(events())
        control("to", x=0.5, y=0.5)
        wait("the pointer in the middle", lambda: len(events()) > before)
        control("button", b="left", on=True); control("button", b="left", on=False)
        control("button", b="left", on=True, drag=True)
        control("to", x=0.6, y=0.5); control("button", b="left", on=False, drag=True)
        wait("a drag that isn't half a double click", lambda: [e.split()[1] + e.split()[-1] for e in events()[-5:]] ==
             ["type=1clicks=1", "type=2clicks=1", "type=1clicks=1", "type=6clicks=1", "type=2clicks=1"])
        w.send({"t": "mac-screen-stop"})
        try:
            while True: s.recv()
        except (ConnectionError, OSError): pass
        w.send({"t": "control-stop"})
        picture_lag(phone, w, confirms=False)  # how it was, for comparison
        lag = picture_lag(phone, w, confirms=True)
        if lag > 0.4: fail(f"on slow Wi-Fi the picture runs {lag:.2f} s behind")
        print(f"ok  this Mac's screen goes to the phone, {len(p)} bytes for the first picture")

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
