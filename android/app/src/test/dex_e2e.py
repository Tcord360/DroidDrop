#!/usr/bin/env python3
"""DeX's phone side on a real Android system, started the way the Mac does it. An emulator has no DeX, but Android's own
desktop comes up on the same kind of display, and everything else is the same.

    dex_e2e.py <folder for pictures> <the app's apk> <the phone's id>:<its key>

The last round goes without adb, through the app's connection with link_mac.py, which got the same id and key.
"""
import base64, json, os, re, socket, struct, subprocess, sys, threading, time, urllib.request
import xml.etree.ElementTree as ET

SHOTS, APK, PHONE = sys.argv[1:]
os.makedirs(SHOTS, exist_ok=True)
W, H = 1600, 1008


def adb(command): return subprocess.run(["adb", "shell", command], capture_output=True, text=True).stdout.strip()


class Mac:
    """What DexScreen.swift does."""
    def __init__(self, more="", touches=False):
        self.lock = threading.Lock()
        self.said, self.config, self.video, self.pictures, self.over = [], b"", b"", 0, False
        if more == " wifi":
            self.s = socket.create_connection(("127.0.0.1", 8771))
            self.tell(size="touches" if touches else f"{W}x{H}/160")
        else:
            self.s = socket.create_connection(("127.0.0.1", 5037))
            self.ask("host:transport-any")
            self.ask("exec:CLASSPATH=$(pm path com.photosync.android | head -n 1 | cut -d: -f2) exec app_process / "
                     + ("com.photosync.android.dex.TouchServer" if touches else f"com.photosync.android.dex.DexServer {W}x{H}/160{more}")
                     + " 2>/data/local/tmp/dex.log")
        threading.Thread(target=self.listen, daemon=True).start()
        threading.Thread(target=self.stay, daemon=True).start()

    def stay(self):
        """Without it, the phone thinks the Mac is gone."""
        try:
            while not self.over: self.tell(t="here"); time.sleep(10)
        except OSError: pass

    def ask(self, service):
        self.s.sendall(b"%04x" % len(service) + service.encode())
        if self.read(4) != b"OKAY": raise SystemExit("adb said no: " + service)

    def read(self, n):
        out = b""
        while len(out) < n:
            part = self.s.recv(n - len(out))
            if not part: raise ConnectionError
            out += part
        return out

    def listen(self):
        try:
            while True:
                body = self.read(struct.unpack(">I", self.read(4))[0])
                n = struct.unpack(">I", body[:4])[0]
                m, rest = json.loads(body[4:4 + n]), body[4 + n:]
                if m["t"] == "format": self.config = rest; self.said.append(m)
                elif m["t"] == "frame":
                    self.video = (self.config if m["key"] else self.video) + rest  # from the last picture that stands on its own
                    self.pictures += 1
                else: self.said.append(m)
        except (ConnectionError, OSError): self.over = True

    def tell(self, **m):
        j = json.dumps(m).encode()
        with self.lock: self.s.sendall(struct.pack(">II", 4 + len(j), len(j)) + j)

    def mouse(self, b=0, x=0, y=0, w=0): self.tell(t="mouse", b=b, x=x, y=y, w=w, h=0)

    def move(self, x, y):
        """In small steps, like a hand: Android can speed up big ones."""
        while x or y:
            dx, dy = max(-4, min(4, x)), max(-4, min(4, y))
            self.mouse(x=dx, y=dy); time.sleep(0.01)
            x, y = x - dx, y - dy

    def click(self): self.mouse(b=1); time.sleep(0.05); self.mouse()

    def type(self, text):
        for c in text:
            self.tell(t="keys", m=0, k=[4 + ord(c) - 97]); time.sleep(0.05)
            self.tell(t="keys", m=0, k=[]); time.sleep(0.05)

    def get(self, t): return next((m for m in self.said if m["t"] == t), None)

    def shot(self, name):
        open("/tmp/dex.h264", "wb").write(self.video)
        subprocess.run(["ffmpeg", "-loglevel", "error", "-y", "-i", "/tmp/dex.h264", "-update", "1", f"{SHOTS}/{name}.png"])
        # Small, in the log too, for whoever can't download GitHub's artifacts.
        small = subprocess.run(["ffmpeg", "-loglevel", "error", "-i", f"{SHOTS}/{name}.png", "-vf", "scale=800:-2", "-q:v", "9", "-f", "mjpeg", "-"], capture_output=True).stdout
        print(f"PICTURE {name} {base64.b64encode(small).decode()}")


display = None


def fail(what):
    print("Said:", mac.said, mac.pictures, "over" if mac.over else "open")
    mac.shot("FAILED-" + re.sub(r"\W+", "-", what)[:40])
    print("Its log:", adb("cat /data/local/tmp/dex.log"))
    print(adb("dumpsys display | grep -E 'mDisplayId|DisplayInfo\\{' | cut -c1-300"))
    print("Running:", adb("pgrep -fl 'dex[.]Dex'"), adb("pidof com.photosync.android"))
    print("The Mac heard:", heard()[-10:])
    print(adb("logcat -d -s Link:V DexHelper:V ActivityManager:W | tail -n 40 | cut -c1-300"))
    print(adb("dumpsys input | grep -iE 'droiddrop|focused|associations' | cut -c1-300"))
    print(adb("logcat -d -b crash | tail -n 60 | cut -c1-300"))
    print(adb("logcat -d | grep -iE 'DexServer|AndroidRuntime|uhid|DroidDrop|lowmemorykiller' | tail -n 60 | cut -c1-300"))
    for n in nodes(display or 0):
        if n.get("text") or n.get("focused") == "true": print("    ", n.get("class"), n.get("text"), n.get("bounds"), "focused" if n.get("focused") == "true" else "")
    raise SystemExit("FAILED: " + what)


def wait(what, check, seconds=30):
    end = time.time() + seconds
    while time.time() < end:
        r = check()
        if r is not None and r is not False and r != []: return r
        time.sleep(0.5)
    fail("waiting for " + what)


def nodes(display):
    adb("rm -f /sdcard/ui.xml; uiautomator dump --windows /sdcard/ui.xml")
    try: root = ET.fromstring(adb("cat /sdcard/ui.xml"))
    except ET.ParseError: return []
    return [n for d in root.iter("display") if d.get("id") == str(display) for n in d.iter("node")]


def middle(n):
    a, b, c, d = map(int, re.findall(r"\d+", n.get("bounds")))
    return (a + c) // 2, (b + d) // 2


def find(display, text): return next((n for n in nodes(display) if n.get("text") == text), None)


def pointer(display):
    """Where the test page last saw it."""
    text = next((n.get("text") for n in nodes(display) if (n.get("text") or "").startswith("pointer ")), "")
    return [int(p) for p in re.findall(r"\d+", text)]


def go_to(display, node):
    x, y = middle(node)
    gain, asked, last = 1, None, None
    for _ in range(12):
        at = pointer(display)
        if asked and max(map(abs, asked)) > 20:  # Android 36 moves it further than it's told to
            axis = 0 if abs(asked[0]) > abs(asked[1]) else 1
            gain = max(0.3, min(6, (at[axis] - last[axis]) / asked[axis]))
        print("     pointer at", at, "going to", (x, y), f"moves {gain:.2f} times as far")
        if abs(at[0] - x) < 20 and abs(at[1] - y) < 20: return
        asked, last = (round((x - at[0]) / gain), round((y - at[1]) / gain)), at
        mac.move(*asked)
        time.sleep(0.5)
    fail("the pointer doesn't get there")


def settings():
    return [adb(f"settings get {s}") for s in ("global overlay_display_devices", "system mouse_pointer_acceleration_enabled", "system pointer_speed")]


def heard():
    try: return json.load(urllib.request.urlopen("http://127.0.0.1:8769/", timeout=5))["messages"]
    except OSError as e: return [{"t": repr(e)}]


def ready():
    """What the app last said about the helper."""
    return next((m["ready"] for m in reversed(heard()) if m["t"] == "dex-state"), None)


def go_wireless():
    """Pairs the app with the stand-in Mac, starts the helper like DexScreen.swift, and takes the cable out."""
    phone, key = PHONE.split(":")
    prefs = {"photosync": f'<string name="host">10.0.2.2</string><string name="token">test</string><boolean name="autoSync" value="false" />',
             "link": f'<string name="phoneId">{phone}</string><string name="key">{key}</string><string name="macName">Test Mac</string>'}
    adb("am force-stop com.photosync.android")
    adb("pm grant com.photosync.android android.permission.POST_NOTIFICATIONS")
    adb("run-as com.photosync.android mkdir -p shared_prefs")
    for name, content in prefs.items():
        text = base64.b64encode(f"<?xml version='1.0' encoding='utf-8' standalone='yes' ?>\n<map>{content}</map>".encode()).decode()
        adb(f"echo {text} | base64 -d | run-as com.photosync.android sh -c 'cat > shared_prefs/{name}.xml'")
    adb("am start -n com.photosync.android/.MainActivity")
    wait("the app to say there's no helper", lambda: ready() is False, 60)
    swift = open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "../../../../mac/Sources/DroidDropMac/DexScreen.swift")).read()
    adb("".join(re.findall(r'"(.*)"', re.search(r"let helperCommand = (.*\n.*)", swift)[1])))
    wait("the helper", ready)
    subprocess.run(["adb", "kill-server"], check=True)
    time.sleep(5)
    subprocess.run(["adb", "wait-for-device"], check=True)  # it takes a moment to find the emulator again
    if not ready(): fail("the helper ended with adb's connection")
    print("ok  the helper stays without adb's connection")


for way in ("", " overlay", " wifi"):
    if way == " wifi": go_wireless()
    before = settings()
    mac = Mac(way)
    dex = wait("it to start", lambda: mac.get("dex") or (mac.get("error") and fail("it gave up")))
    print("    ", dex)
    if way == " overlay" and dex["way"] != "overlay": fail("the other way wasn't used")
    display = dex["display"]
    def settings_app(): adb(f"am start --display {display} -a android.settings.SETTINGS")
    settings_app()
    # Only now, because there's nothing to film while a display is empty. An emulator's home screen doesn't always come up there.
    wait("a picture", lambda: mac.get("format") and mac.pictures > 0)
    # Android's desktop can come up after it and close it.
    wait("Settings on it", lambda: find(display, "Connected devices") is not None or settings_app(), 90)
    mac.shot(f"dex-1{way.strip()}")
    print("ok  a display of its own, and its picture")

    adb(f"am start --display {display} -f 0x10008000 -n com.photosync.android/com.photosync.android.dex.DexTestPage")
    # It starts anew each time (0x10008000), because Android 37 keeps the one of the round before.
    wait("the test page", lambda: find(display, "not clicked"), 40)
    mac.mouse(x=-5000, y=-5000); time.sleep(0.2)
    mac.move(300, 200)
    wait("the pointer on it", lambda: pointer(display), 20)
    mac.shot(f"dex-2{way.strip()}")
    go_to(display, find(display, "not clicked"))
    mac.click()
    wait("the click", lambda: find(display, "clicked"), 20)
    print("ok  the mouse points and clicks there")

    go_to(display, next(n for n in nodes(display) if "EditText" in n.get("class", "")))
    mac.click(); time.sleep(1)
    mac.type("hello")
    wait("what was typed", lambda: find(display, "hello"), 20)
    mac.shot(f"dex-3{way.strip()}")
    print("ok  the keyboard types there")

    mac.s.close()
    wait("it to end", lambda: not adb("pgrep -f 'dex[.]DexServer'"))
    wait("the display to go", lambda: f"mDisplayId={display}" not in adb("dumpsys display"), 10)
    after = settings()
    if "droiddrop:" in adb("dumpsys input"): fail("the mouse is still tied to the display")
    if after != before: fail(f"settings were {before} and are {after}")
    print("ok  hanging up puts everything back")

def finger(way, x, y):
    """Where the fingers are, which PhoneTouches.swift gets while the screen is mirrored."""
    global mac
    mac = Mac(way, touches=True)
    screens = wait("the touchscreen", lambda: mac.get("touches"))["screens"]
    if not screens: fail("no touchscreen found: " + adb("getevent -lp"))
    width, height = map(int, re.findall(r"\d+", adb("wm size"))[:2])
    adb("settings put system accelerometer_rotation 0")
    # x from the left and y down the screen as it's built, then the same spot after it turned.
    for turn, want in ((0, (x, y)), (1, (y, 1 - x))):
        adb(f"settings put system user_rotation {turn}"); time.sleep(3)
        said = len(mac.said)
        for down in (1, 0):
            subprocess.run(["adb", "emu", "event", "mouse", str(round(width * x)), str(round(height * y)), "0", str(down)], check=True, capture_output=True)
            time.sleep(0.3)
        got = wait("the finger to go up", lambda: (t := [m for m in mac.said[said:] if m["t"] == "touch"]) and t[-1]["k"] == "up" and t)
        print("    ", turn, got[0], got[-1])
        if got[0]["k"] != "down" or abs(got[0]["x"] - want[0]) > 0.03 or abs(got[0]["y"] - want[1]) > 0.03: fail(f"the finger should be at {want}")
    adb("settings put system user_rotation 0")
    # close() alone sends nothing while listen() still waits on the socket, and no picture comes in to wake it.
    mac.s.shutdown(socket.SHUT_RDWR)
    mac.s.close()
    wait("it to end", lambda: not adb("pgrep -f 'dex[.]TouchServer'"))
    print("ok  says where the fingers are" + way)


# Two spots, because Linux only says what changed: a place that's touched twice in a row comes without its numbers.
finger(" wifi", 0.25, 0.75)  # through the helper
finger("", 0.4, 0.6)

helper = adb("pgrep -f 'dex[.]DexHelper'")
said = len(heard())
subprocess.run(["adb", "install", "-r", APK], check=True, capture_output=True)
wait("the helper after an update", lambda: any(m["t"] == "dex-state" and m["ready"] for m in heard()[said:]), 90)
if adb("pgrep -f 'dex[.]DexHelper'") == helper: fail("the helper is still the one from before the update")
mac = Mac(" wifi")
wait("DeX after an update", lambda: mac.get("dex"))
mac.s.close()
wait("it to end", lambda: not adb("pgrep -f 'dex[.]DexServer'"))
print("ok  after an update of the app, the helper is there again")

urllib.request.urlopen(urllib.request.Request("http://127.0.0.1:8769/send", data=b'{"t": "dex-quit"}'), timeout=5)
wait("the helper to go", lambda: ready() is False and not adb("pgrep -f 'dex[.]DexHelper'"))
print("ok  the Mac can end the helper")
