#!/usr/bin/env python3
"""End-to-end test: a stand-in phone against the real Mac code. Files land in the real Downloads folder.

    link_test.py <test program> <empty folder>
"""
import faulthandler, glob, hashlib, json, os, plistlib, re, shutil, socket, socketserver, sqlite3, stat, subprocess, sys, threading, time, uuid

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "../../..")
sys.path.insert(0, os.path.join(ROOT, "android/app/src/test"))
from clip_peer import Phone, video
import cable_peer
from steady_peer import SteadyPhone

faulthandler.dump_traceback_later(600, exit=True)  # says where it hangs, instead of waiting for GitHub to stop it
binary, folder = sys.argv[1], os.path.abspath(sys.argv[2])
os.makedirs(folder, exist_ok=True)
log = open(os.path.join(folder, "mac.log"), "w+")
# Notification Center's database, made up (notes_test.py reads the real one).
NOTES_DB = os.path.join(folder, "notifications.db")
mac = subprocess.Popen([binary, folder], stdin=subprocess.PIPE, stdout=log, stderr=subprocess.STDOUT, text=True,
                       env=dict(os.environ, DROIDDROP_NOTIFICATIONS_DB=NOTES_DB))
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


class Adb:
    """Answers like adb's server, with one phone on the cable."""
    def __init__(self):
        self.mode, self.refuses, self.lines = "default", False, []
        adb = self

        class Talk(socketserver.StreamRequestHandler):
            def handle(self):
                text = lambda s: self.wfile.write(b"OKAY" + f"{len(s):04x}{s}".encode())
                while size := self.rfile.read(4):
                    line = self.rfile.read(int(size, 16)).decode()
                    adb.lines.append(line)
                    if line == "host:version": return text("0029")
                    if line == "host:devices-l": return text("R5CX                   device usb:1-1 model:SM_S721B transport_id:1\n")
                    self.wfile.write(b"OKAY")
                    if line.startswith("shell:appops set"):
                        if adb.refuses: self.wfile.write(b"java.lang.SecurityException: not allowed\n")
                        else: adb.mode = line.split()[-1]
                        return
                    if line.startswith("shell:appops get"):
                        self.wfile.write(b"No operations.\n" if adb.mode == "default" else b"PROJECT_MEDIA: allow\n")
                        return

        class Server(socketserver.ThreadingTCPServer): daemon_threads = allow_reuse_address = True
        self.server = Server(("127.0.0.1", 5037), Talk)
        threading.Thread(target=self.server.serve_forever, daemon=True).start()


class Gmail:
    """Answers like Gmail's mail server (IMAP), with two emails close together."""
    def __init__(self):
        self.password, self.empty, self.lines = "goodpassword", False, []
        gmail = self

        class Talk(socketserver.StreamRequestHandler):
            def handle(self):
                say = lambda text: self.wfile.write(text.encode() + b"\r\n")
                say("* OK Gimap ready")
                for raw in self.rfile:
                    tag, _, line = raw.decode().strip().partition(" ")
                    gmail.lines.append(line)
                    done = "OK done"
                    if line.startswith("LOGIN"):
                        if line != f'LOGIN "me@gmail.com" "{gmail.password}"': done = "NO [AUTHENTICATIONFAILED] Invalid credentials (Failure)"
                    elif line.startswith("LIST"):
                        say('* LIST (\\HasNoChildren) "/" "INBOX"')
                        say('* LIST (\\All \\HasNoChildren) "/" "[Gmail]/All Mail"')
                    elif line.startswith("UID SEARCH"):
                        say("+ go ahead")
                        size = int(re.search(r"\{(\d+)\}$", line)[1])
                        gmail.lines.append(self.rfile.read(size).decode()); self.rfile.readline()
                        say("* SEARCH" if gmail.empty else "* SEARCH 7 8")
                    elif line.startswith("UID FETCH"):
                        at = lambda ago: time.strftime("%d-%b-%Y %H:%M:%S +0000", time.gmtime(time.time() - ago))
                        say(f'* 1 FETCH (X-GM-THRID 1111111111111111111 UID 7 INTERNALDATE "{at(3000)}")')
                        say(f'* 2 FETCH (X-GM-THRID {0x18c2f0a1b2c3d4e5} UID 8 INTERNALDATE "{at(5)}")')
                    say(f"{tag} {done}")

        class Server(socketserver.ThreadingTCPServer): daemon_threads = True
        server = Server(("127.0.0.1", 0), Talk)
        self.port = server.server_address[1]
        threading.Thread(target=server.serve_forever, daemon=True).start()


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
    data = bytearray()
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
    for percent, charging in ((19, False), (18, False), (100, True)):
        w.send({"t": "status", "battery": percent, "charging": charging})
    wait("the alert for a low battery", lambda: "ALERT low 19" in output())
    wait("the alert for a full one", lambda: "ALERT high 100" in output())
    if "ALERT low 18" in output(): fail("it said twice that the battery is low")
    tell("macbattery 15 0")
    level = expect(w, "mac-battery")[0]
    if level["battery"] != 15 or level["charging"]: fail(f"wrong Mac battery: {level}")
    print("ok  battery alerts, and the phone hears this Mac's battery")
    w.send({"t": "note", "key": "k", "pkg": "org.example", "app": "Example", "title": "Hi", "text": "there", "reply": True})
    w.send({"t": "something-new"})
    w.send({"t": "mac-ask"})
    about = expect(w, "mac")[0]
    print("    ", about)
    real = lambda key: subprocess.check_output(["sysctl", "-n", key], text=True).strip()
    if about["memory"] != int(real("hw.memsize")) or about["chip"] != real("machdep.cpu.brand_string"): fail("wrong memory or chip")
    if not about["model"] or not about["system"].startswith("macOS "): fail("no model or system")
    if not 0 < about["free"] <= about["disk"]: fail("wrong storage")
    if about["locked"]: fail("it says this Mac is locked")
    print("ok  tells the phone about this Mac")
    w.send({"t": "mac-lock"})
    if not expect(w, "mac")[0]["locked"]: fail("the phone doesn't hear that the Mac is locked")
    tell("unlock")
    if expect(w, "mac")[0]["locked"]: fail("the phone doesn't hear that the Mac is unlocked")
    print("ok  the phone locks this Mac")

    # ---- This Mac's notifications on the phone ----
    if about["notes"] != "off": fail("this Mac's notifications should be off at first")
    db = sqlite3.connect(NOTES_DB, isolation_level=None)
    db.execute("PRAGMA journal_mode=WAL")
    db.execute("CREATE TABLE app (app_id INTEGER PRIMARY KEY, identifier VARCHAR, badge INTEGER)")
    db.execute("CREATE TABLE record (rec_id INTEGER PRIMARY KEY, app_id INTEGER, uuid BLOB, data BLOB, delivered_date REAL)")
    for i, app in enumerate(("com.apple.mobilesms", "com.apple.mail", "com.tcord360.macmods", "com.photosync.note.org.example",
                             "_system_center_:com.apple.tmhelperagent"), 1):
        db.execute("INSERT INTO app VALUES (?, ?, NULL)", (i, app))
    def add(app, key, title, text, ago=0):
        now = time.time() - 978307200 - ago  # macOS counts from 2001
        data = plistlib.dumps({"date": now, "req": {"titl": title, "body": text}}, fmt=plistlib.FMT_BINARY)
        db.execute("INSERT INTO record (app_id, uuid, data, delivered_date) VALUES (?, ?, ?, ?)", (app, key * 16, data, now))
    add(1, b"a", "Old", "was there already")
    w.send({"t": "mac-notes-set", "on": True})
    if expect(w, "mac")[0]["notes"] != "on": fail("the phone should hear that they're on")
    time.sleep(3)
    add(3, b"b", "Own", "would go back and forth")
    add(4, b"c", "Own", "came from the phone")
    add(1, b"d", "Yesterday", "too old to be news", ago=86_400)
    add(1, b"h", "Late", "shown before it was turned on, written down after", ago=8)
    add(1, b"e", "Anna", "Lunch?")
    h, icon = expect(w, "mac-note")
    if (h["title"], h["text"], h["id"], h["key"]) != ("Anna", "Lunch?", "com.apple.mobilesms", "65" * 16): fail(f"wrong notification: {h}")
    if abs(h["when"] / 1000 - time.time()) > 60: fail(f"wrong time: {h}")
    print(f"ok  a new notification reaches the phone, from {h['app']}, with an icon of {len(icon)} bytes")
    db.execute("DELETE FROM record WHERE uuid = ?", (b"e" * 16,))
    if expect(w, "mac-note-gone")[0]["key"] != "65" * 16: fail("cleared on the Mac")
    print("ok  clearing it on the Mac clears it on the phone")
    w.send({"t": "mac-apps-ask"})
    listed = {a["id"]: a["on"] for a in expect(w, "mac-apps")[0]["apps"]}
    if listed != {"com.apple.mobilesms": True, "com.apple.mail": True}: fail(f"wrong apps: {listed}")
    w.send({"t": "mac-apps-set", "id": "com.apple.mobilesms", "on": False})
    if [a["on"] for a in expect(w, "mac-apps")[0]["apps"] if a["id"] == "com.apple.mobilesms"] != [False]: fail("one app off")
    add(1, b"f", "Anna", "muted")
    add(2, b"g", "Mail", "from another app")
    h = expect(w, "mac-note")[0]
    if h["text"] != "from another app": fail(f"an app that's off sent: {h}")
    print("ok  apps can be chosen from the phone")
    w.send({"t": "mac-notes-set", "on": False})
    if expect(w, "mac")[0]["notes"] != "off": fail("off again")
    db.close()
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
    tell("opens webApp"); tell("gmail phone"); tell("click " + mail)
    if expect(w, "screen-ask")[0]["note"] != "m1": fail("only Gmail should open on the phone")
    tell("screen-close"); expect(w, "touch-stop"); tell("gmail search")
    if len(opened()) != 2: fail(f"opened too much: {opened()}")
    print("ok  a click opens the website, the browser, or the notification on the phone's screen")

    def click_opens(what, pkg, **m):
        count[0] += 1
        tell("click " + json.dumps(dict({"t": "note", "key": "a1", "pkg": pkg, "title": "Anna", "text": "Hi", "msg": True}, **m)))
        wait(f"{what}, not {opened()[-1:]}", lambda: len(opened()) == count[0] and opened()[-1] == what)
    count = [len(opened())]
    dm = dict(chat="123456789012345678")
    click_opens("OPEN any https://discord.com/channels/@me/123456789012345678", "com.discord", **dm)
    tell("mac-app com.hnc.Discord=Discord.app")
    click_opens("OPEN app Discord.app discord://-/channels/@me/123456789012345678", "com.discord", **dm)
    click_opens("OPEN app Discord.app -", "com.discord", title="#general (Our server)", group=True, **dm)
    tell("opens browser"); click_opens("OPEN browser https://discord.com/channels/@me/123456789012345678", "com.discord", **dm); tell("opens webApp")
    tell("mac-app net.whatsapp.WhatsApp=WhatsApp.app")
    click_opens("OPEN app WhatsApp.app whatsapp://send?phone=31612345678", "com.whatsapp", chat="31612345678@s.whatsapp.net")
    tell("mac-app org.whispersystems.signal-desktop=Signal.app")
    click_opens("OPEN app Signal.app -", "org.thoughtcrime.securesms")
    tell("mac-app com.hnc.Discord=Broken.app")
    count[0] += 1  # the app, and then the website
    click_opens("OPEN any https://discord.com/channels/@me/123456789012345678", "com.discord", **dm)
    tell("mac-app none=none")
    print("ok  a click opens the Mac's own app when it's there, at the conversation when that's known")
    base = len(opened()) - 2  # what the Gmail part counts from

    gmail = Gmail()
    tell(f"gmail-server {gmail.port}"); tell("gmail mail")
    tell("gmail-connect me@gmail.com wrong")
    wait("Gmail to say no", lambda: "GMAIL Gmail doesn't accept this" in output())
    tell("gmail-connect me@gmail.com good pass word")  # Google shows them in groups
    wait("Gmail to be connected", lambda: "GMAIL connected" in output())
    tell("click " + mail)
    wait("the email itself", lambda: opened()[-1] == "OPEN any https://mail.google.com/mail/?authuser=me%40gmail.com#inbox/18c2f0a1b2c3d4e5")
    if not any('EXAMINE "[Gmail]/All Mail"' in l for l in gmail.lines) or any(re.search(r"SELECT|STORE", l) for l in gmail.lines): fail(f"should only look in all mail: {gmail.lines}")
    def gmail_state(): tell("gmail-state"); time.sleep(0.3); return [l for l in output().splitlines() if l.startswith("GMAIL-STATE")][-1][12:]
    if gmail_state().split() != ["others"]: fail(f"nothing is wrong: {gmail_state()}")
    gmail.empty = True; tell("click " + mail)
    wait("a search when it isn't found", lambda: len(opened()) == base + 4 and "#search/" in opened()[-1])
    if gmail_state().split() != ["me@gmail.com=notFound", "others"]: fail(f"Settings should say it wasn't found: {gmail_state()}")
    gmail.empty = False; gmail.password = "changed"; tell("click " + mail)
    wait("a search when the password is refused", lambda: len(opened()) == base + 5 and "#search/" in opened()[-1])
    if gmail_state().split() != ["me@gmail.com=signIn", "others"]: fail(f"Settings should say the password is refused: {gmail_state()}")
    # The phone can write the same address differently; another address has to be connected too.
    gmail.password = "goodpassword"; tell("click " + mail.replace("me@gmail.com", "M.e@googlemail.com"))
    wait("the same address with a dot", lambda: len(opened()) == base + 6 and "#inbox/" in opened()[-1])
    n = len(gmail.lines); tell("click " + mail.replace("me@gmail.com", "work@gmail.com"))
    wait("a search in another address", lambda: len(opened()) == base + 7 and "authuser=work%40gmail.com#search/" in opened()[-1])
    if len(gmail.lines) != n: fail("looked in the wrong mailbox")
    if gmail_state().split() != ["others", "work@gmail.com"]: fail(f"Settings should offer to connect it: {gmail_state()}")
    tell("gmail-disconnect me@gmail.com"); tell("click " + mail)
    wait("a search after disconnecting", lambda: len(opened()) == base + 8 and "#search/" in opened()[-1])
    tell("gmail search")
    print("ok  with Gmail connected, a click opens the email itself, and a search when that fails, which Settings explains")

    adb = Adb()
    screen = lambda: [l for l in output().splitlines() if l.startswith("SCREEN")]
    tell("screen-look"); wait("the phone to be asked", lambda: screen() and "asks: true" in screen()[-1])
    tell("screen-asks no"); wait("the phone to stop asking", lambda: "asks: false" in screen()[-1])
    tell("screen-asks yes"); wait("the phone to ask again", lambda: len(screen()) == 3 and "asks: true" in screen()[-1])
    if [l for l in adb.lines if "appops set" in l] != [f"shell:appops set com.photosync.android PROJECT_MEDIA {m}" for m in ("allow", "default")]: fail(f"adb: {adb.lines}")
    adb.refuses = True; tell("screen-asks no"); wait("the phone's refusal", lambda: "SecurityException" in screen()[-1])
    adb.server.shutdown(); adb.server.server_close()
    print("ok  a phone on the cable can be told to stop asking about its screen")
    # ---- Alarms ----
    def alarms(): tell("alarms-state"); time.sleep(0.3); return [l for l in output().splitlines() if l.startswith("ALARMS")][-1][7:]
    def alarm(kind, id, **m): w.send(dict({"t": kind, "id": id}, **m)); time.sleep(0.3)
    evening = time.mktime((2026, 1, 5, 19, 5, 0, 0, 0, -1)) * 1000
    alarm("alarm", "a1", title="Wake up", time=evening)
    if alarms(): fail("alarms are off")
    tell("alarms on")
    alarm("alarm", "a1", title="Wake up", time=evening)  # said again, as after a lost connection
    alarm("alarm", "a2", title="", time=time.time() * 1000)
    if alarms() != "Wake up,Alarm": fail(f"two alarms ring: {alarms()}")
    for clock, text in (("twelve", "7:05 PM"), ("twentyFour", "19:05")):
        tell("clock " + clock); time.sleep(0.3)
        if f"CLOCK {text} · Ringing" not in output(): fail(f"the time as {text}")
    tell("alarm snooze")
    if expect(w, "alarm-snooze")[0] != {"t": "alarm-snooze", "id": "a1", "minutes": 0}: fail("snoozing as the clock does")
    tell("snooze-for 10"); tell("alarm snooze")
    if expect(w, "alarm-snooze")[0]["minutes"] != 10: fail("snoozing for a chosen time")
    tell("alarm dismiss")
    if expect(w, "alarm-dismiss")[0] != {"t": "alarm-dismiss", "id": "a1"}: fail("dismissing")
    if alarms() != "Wake up,Alarm": fail("an alarm went away before the phone said it stopped")
    alarm("alarm-stuck", "a1")
    if alarms() != "Wake up!,Alarm": fail(f"the clock didn't react: {alarms()}")
    if "MISSED" in output(): fail("an alarm that was answered isn't missed")
    tell("alarm swipe"); time.sleep(0.3)
    if "MISSED Missed alarm Wake up" not in output(): fail("swiped away without an answer, so missed")
    if "· 19:05 on " not in output(): fail("the time of a missed alarm")
    tell("clock system")
    if alarms() != "Wake up!,Alarm": fail("the phone still rings")
    alarm("alarm-gone", "a1"); alarm("alarm-gone", "nothing")
    if alarms() != "Alarm": fail(f"stopped on the phone: {alarms()}")
    w.sock.close(); wait("offline", lambda: state("online=0"))
    if alarms(): fail("nobody knows whether an alarm still rings without a connection")
    w = phone.connect(); wait("online again", lambda: state("online=1"))
    tell("alarms off")
    print("ok  alarms show while they ring, and Dismiss and Snooze go to the phone")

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

    own = os.path.join(folder, "From my phone"); os.makedirs(own)
    tell(f"inbox {own}")
    if expect(w, "mac")[0]["inbox"] != "From my phone": fail("the phone doesn't hear where files go")
    send_file(w, "own1", name, b"chosen"); expect(w, "file-ok")
    if open(os.path.join(own, name), "rb").read() != b"chosen": fail("the file isn't in the chosen folder")
    shutil.rmtree(own)  # as with a disk that's away
    send_file(w, "own2", "away-" + name, b"away"); expect(w, "file-ok")
    away = os.path.join(DOWNLOADS, "away-" + name)
    if os.path.exists(own) or open(away, "rb").read() != b"away": fail("without the chosen folder it should go to Downloads")
    os.remove(away)
    tell("inbox")
    if expect(w, "mac")[0]["inbox"] != "Downloads": fail("back to Downloads")
    print("ok  files go to the folder chosen on the Mac, and to Downloads while it isn't there")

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

    # ---- Mirrored on the whole screen, turning, with the fingers ----
    w.send({"t": "dex-state", "ready": True})
    time.sleep(0.5)
    tell("mirror")
    ask = expect(w, "screen-ask")[0]
    if expect(w, "touch-start")[0].get("quiet") is not True: fail("mirroring shouldn't ask to control the phone")
    s = phone.connect(tunnel=ask["id"])
    s.send({"t": "format", "w": 400, "h": 640, "r": 0}, config)
    fingers = phone.connect(tunnel=expect(w, "touches-open")[0]["id"])
    fingers.send({"t": "touches", "screens": 1})
    fingers.send({"t": "touch", "k": "down", "i": 0, "x": 0.5, "y": 0.25})
    fingers.send({"t": "touch", "k": "move", "i": 0, "x": 0.5, "y": 0.5})
    fingers.send({"t": "touch", "k": "up", "i": 0, "x": 0.5, "y": 0.5})
    for key, p in pictures: s.send({"t": "frame", "key": key}, p); time.sleep(0.01)
    def mirror(): tell("mirror-state"); time.sleep(0.3); return [l for l in output().splitlines() if l.startswith("MIRROR")][-1]
    # The count goes on from the window before.
    wait("the mirrored pictures and the tap", lambda: mirror() == f"MIRROR showing true {2 * len(pictures)} 400 1")
    s.send({"t": "format", "w": 640, "h": 400, "r": 1}, config)
    for key, p in pictures: s.send({"t": "frame", "key": key}, p); time.sleep(0.01)
    wait("the turned picture", lambda: mirror() == f"MIRROR showing true {3 * len(pictures)} 640 1")
    tell("screen-close"); expect(w, "touch-stop")
    w.send({"t": "dex-state", "ready": False}); s.sock.close(); fingers.sock.close()
    print("ok  the phone's screen is mirrored, turns, and shows the fingers")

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

    # ---- A display of the phone's own ----
    if "MAYCAPTURE true" in output():
        def displays():
            tell("displays"); time.sleep(0.4)
            return [l for l in output().splitlines() if l.startswith("DISPLAYS")][-1].split()[1:]
        def extra(tall):
            w.send({"t": "mac-screen-start", "extra": True, "w": 2340, "h": 1080, "tall": tall, "seen": True, "pointer": False})
            while True:
                m = expect(w, "mac-screen")[0]
                if m.get("failed"): fail(f"no extra display: {displays()}")
                if "id" in m: return m
                print("     macOS asks about the display, or is slow")
        def first_picture(s):
            h, config = expect(s, "format")
            if (h["w"], h["h"]) != (2340, 1080): fail(f"the picture should have the phone's pixels: {h}")
            h, p = expect(s, "frame")
            s.send({"t": "seen", "n": h["n"]})
            return config + p
        own = displays()
        started = time.time()
        m = extra(720)
        if not m["extra"] or m["wide"] != 1560: fail(f"wrong answer: {m}")
        now = displays()
        print("    ", own, "->", now, f"in {time.time() - started:.1f} s")
        # GitHub's Macs give their own display another size as soon as there are two, so only the new one has to be right.
        new = [d for d in now if d.endswith("1560x720@3120x1440")]
        if len(now) != len(own) + 1 or len(new) != 1: fail(f"no display of 1560x720 points with twice the pixels: {now}")
        s = phone.connect(tunnel=m["id"])
        video_file = first_picture(s)
        # What's on it is what the phone gets: a red window there. The file is for looking at.
        tell("paint 1560"); wait("a window on it", lambda: "PAINTED yes" in output())
        s.sock.settimeout(1)
        end = time.time() + 2
        while time.time() < end:
            try: h, p = s.recv()
            except OSError: break
            if h["t"] == "frame": video_file += p; s.send({"t": "seen", "n": h["n"]})
        open(os.path.join(folder, "second-display.h264"), "wb").write(video_file)
        w.send({"t": "control-start"}); expect(w, "control")
        before = len(events())
        control("to", x=0.5, y=0.5)
        wait("the touch", lambda: len(events()) > before)
        x, y = map(int, new[0].split(",")[:2])
        went = re.search(r"x=(-?\d+) y=(-?\d+)", events()[-1])
        if abs(int(went[1]) - (x + 779.5)) > 1 or abs(int(went[2]) - (y + 359.5)) > 1: fail(f"a touch in the middle of {new[0]} went to {events()[-1]}")
        # Out of sight for a moment, it stays, and the same one comes back.
        w.send({"t": "mac-screen-stop", "keep": True}); s.sock.close(); time.sleep(3)
        if displays() != now: fail(f"it should stay for a while: {displays()}")
        m = extra(720)
        if displays() != now: fail(f"coming back changed the displays: {displays()}")
        s = phone.connect(tunnel=m["id"]); first_picture(s)
        w.send({"t": "mac-screen-stop", "keep": True}); s.sock.close()
        m = extra(900)
        other = displays()
        if len(other) != len(own) + 1 or len([d for d in other if d.endswith("1950x900@3900x1800")]) != 1: fail(f"another size: {other}")
        s = phone.connect(tunnel=m["id"]); first_picture(s)
        w.send({"t": "mac-screen-stop"}); s.sock.close()
        wait("the display to go", lambda: len(displays()) == len(own) and "1950x900" not in str(displays()))
        w.send({"t": "control-stop"})
        print("ok  the phone gets a display of its own, which goes away with it")

    # ---- This Mac's files on the phone ----
    HOME = os.path.join(os.path.expanduser("~"), f"DroidDrop test {uuid.uuid4().hex[:8]}")
    base = "home/" + os.path.basename(HOME)
    os.makedirs(os.path.join(HOME, "Sub"))
    def put(name, data):
        with open(os.path.join(HOME, name), "wb") as f: f.write(data)
    def disk(name): return open(os.path.join(HOME, name), "rb").read()
    put("a.txt", b"first"); put(".secret", b"no"); put("Sub/pic.png", b"no picture")
    os.makedirs(os.path.join(HOME, "Some.app/Contents")); put("Some.app/Contents/x", b"x")
    os.symlink("/etc", os.path.join(HOME, "etc")); os.symlink(os.path.join(HOME, "Sub"), os.path.join(HOME, "link"))
    os.symlink(os.path.expanduser("~/Library"), os.path.join(HOME, "lib"))

    def ask(t, payload=b"", on=None, **m):
        c = on or f
        c.send(dict(m, t=t), payload)
        return c.recv()
    def refused(code, *a, **m):
        h = ask(*a, **m)[0]
        if h["t"] != "error" or h["code"] != code: fail(f"{a} {m} should be refused as {code}: {h}")
    def fine(*a, **m):
        h, p = ask(*a, **m)
        if h["t"] != "ok": fail(f"{a} {m}: {h}")
        return h, p
    def upload(data, **m):
        """Sends a file the way the phone does. `sha` and `size` can be made wrong."""
        fine("write-begin", **{k: v for k, v in m.items() if k in ("path", "name")})
        for i in range(0, len(data), 500_000): fine("write", data[i:i + 500_000])
        return ask("write-end", **{"size": len(data), "sha": hashlib.sha256(data).hexdigest(), **m})[0]

    f = phone.connect(tunnel="files")
    refused("ask", "roots")
    w.send({"t": "files-ask"}); time.sleep(1)
    refused("ask", "roots")
    tell("files on")
    if expect(w, "mac")[0]["files"] != "on": fail("the phone should hear that it's allowed")
    roots = fine("roots")[0]["roots"]
    print("    ", roots)
    if roots[0]["path"] != "home" or not roots[0]["write"]: fail(f"no home folder: {roots}")
    print("ok  the phone gets no files until someone at the Mac allows it")

    items = {i["name"]: i for i in json.loads(fine("list", path=base)[1])}
    if {k: v["kind"] for k, v in items.items()} != {"a.txt": "file", "Sub": "folder", "Some.app": "package", "link": "folder"}: fail(f"wrong list: {items}")
    if "Library" in [i["name"] for i in json.loads(fine("list", path="home")[1])]: fail("the Library folder is in the list")
    for path in ("home/Library", "home/library/Preferences", "home/../..", base + "/.secret", base + "/etc/hosts", base + "/lib", base + "/lib/Preferences",
                 base + "/Some.app/Contents"):
        refused("refused", "list", path=path); refused("refused", "stat", path=path); refused("refused", "trash", path=path)
    refused("refused", "list", path=base + "/Some.app")
    refused("refused", "trash", path="home"); refused("refused", "move", path="home", name="other")
    refused("gone", "stat", path=base + "/nothing"); refused("gone", "stat", path="disk-made-up/x")
    for name in (".zshrc", "../x", "a/b", ""): refused("name", "mkdir", path=base, name=name)
    refused("name", "write-begin", path=base, name="../../x")
    print("ok  hidden files, the Library folder, the inside of apps and links to elsewhere stay out of reach")

    big = os.urandom(3_000_001); put("big.bin", big)
    rev = fine("stat", path=base + "/big.bin")[0]["item"]["rev"]
    got = b"".join(fine("read", path=base + "/big.bin", at=i, n=512 * 1024, rev=rev)[1] for i in range(0, len(big), 512 * 1024))
    if got != big: fail("the file differs")
    if fine("read", path=base + "/big.bin", at=2_999_999, n=100, rev=rev)[1] != big[-2:]: fail("the end of the file")
    if fine("read", path=base + "/link/pic.png", at=0, n=100)[1] != b"no picture": fail("through a link")
    put("big.bin", b"changed")
    refused("changed", "read", path=base + "/big.bin", at=0, n=100, rev=rev)
    print("ok  reads files, and notices when one changes halfway")

    os.chmod(os.path.join(HOME, "a.txt"), 0o600)
    rev = items["a.txt"]["rev"] if fine("stat", path=base + "/a.txt")[0]["item"]["rev"] == items["a.txt"]["rev"] else fail("another revision without a change")
    # Interrupted, incomplete and damaged: the original stays as it was, and nothing is left behind.
    before = sorted(os.listdir(HOME))
    fine("write-begin", path=base + "/a.txt"); fine("write", b"half of")
    f.sock.close(); time.sleep(1)
    if disk("a.txt") != b"first" or sorted(os.listdir(HOME)) != before: fail(f"an interrupted edit left {os.listdir(HOME)}, {disk('a.txt')}")
    f = phone.connect(tunnel="files")
    for wrong in ({"size": 99}, {"sha": "0" * 64}):
        if upload(b"wrong", path=base + "/a.txt", rev=rev, **wrong).get("code") != "incomplete": fail(f"accepted a damaged file: {wrong}")
    if disk("a.txt") != b"first" or sorted(os.listdir(HOME)) != before: fail("a damaged edit changed something")
    print("ok  an interrupted or damaged edit leaves the original alone")

    new = os.urandom(1_200_000)
    path = os.path.join(HOME, "a.txt")
    h = upload(new, path=base + "/a.txt", rev=rev)
    if h["t"] != "ok" or h["conflict"] or disk("a.txt") != new: fail(f"the edit wasn't saved: {h}")
    if stat.S_IMODE(os.stat(os.path.join(HOME, "a.txt")).st_mode) != 0o600: fail("the edit changed who can read the file")
    tell("versions " + path)
    wait("the versions", lambda: "VERSIONS" in output())
    if [l for l in output().splitlines() if l.startswith("VERSIONS")][-1] != 'VERSIONS ["first"]': fail("the version before the edit is gone: " + output().splitlines()[-1])
    if upload(new, path=base + "/a.txt", rev=rev)["conflict"] or os.path.exists(os.path.join(HOME, "a (from phone).txt")): fail("the same edit twice")
    if upload(b"again", path=base + "/a.txt", rev=h["item"]["rev"])["conflict"] or disk("a.txt") != b"again": fail("a second edit")
    h = upload(b"old", path=base + "/a.txt", rev=rev)
    if not h["conflict"] or h["item"]["name"] != "a (from phone).txt" or disk("a.txt") != b"again" or disk("a (from phone).txt") != b"old": fail(f"both should be kept: {h}")
    if upload(b"1", path=base + "/Sub", name="New.txt")["item"]["name"] != "New.txt": fail("a new file")
    if upload(b"1", path=base + "/Sub", name="New.txt")["item"]["name"] != "New.txt": fail("the same new file twice")
    if upload(b"2", path=base + "/Sub", name="New.txt")["item"]["path"] != base + "/Sub/New (2).txt": fail("a second new file")
    if disk("Sub/New.txt") + disk("Sub/New (2).txt") != b"12": fail("the new files differ")
    print("ok  edits replace the original in one step, and never what someone else changed meanwhile")

    if fine("mkdir", path=base, name="Map é")[0]["item"]["kind"] != "folder": fail("a new folder")
    fine("move", path=base + "/Sub/New.txt", to=base + "/Map é", name="Moved.txt")
    fine("move", path=base + "/Map é/Moved.txt", name="moved.txt")
    if os.listdir(os.path.join(HOME, "Map é")) != ["moved.txt"]: fail("moving and renaming")
    refused("exists", "move", path=base + "/a.txt", name="big.bin")
    subprocess.run(["sips", "-s", "format", "png", "/System/Library/CoreServices/DefaultDesktop.heic", "--resampleWidth", "600", "--out", os.path.join(HOME, "p.png")],
                   capture_output=True)
    if os.path.exists(os.path.join(HOME, "p.png")):
        if fine("thumb", path=base + "/p.png", px=128)[1][:3] != b"\xff\xd8\xff": fail("no thumbnail")
    fine("trash", path=base + "/big.bin")
    if os.path.exists(os.path.join(HOME, "big.bin")): fail("it's still there")
    trashed = [t for t in glob.glob(os.path.expanduser("~/.Trash/big*.bin")) if open(t, "rb").read() == b"changed"]
    for t in trashed: os.remove(t)
    print("ok  new folders, moving, renaming, thumbnails, and the Trash", "" if trashed else "(this test can't look inside the Trash)")

    tell("files off")
    if expect(w, "mac")[0]["files"] != "off": fail("the phone should hear that it's off")
    try: f.recv(); fail("the connection stayed open after turning it off")
    except (ConnectionError, OSError): pass
    f = phone.connect(tunnel="files"); refused("off", "list", path="home")
    print("ok  turning it off closes everything at once")

    # ---- Calendars ----
    events, calls = {}, []
    day = int(time.time()) // 86400 * 86400_000
    def put(title, hours): i = str(len(events) + 1); events[i] = {"id": i, "cal": "5", "title": title, "start": day + hours * 3600_000, "end": day + (hours + 1) * 3600_000, "zone": "Europe/Amsterdam"}
    def answer(h, payload=b"", **m): w.send(dict(m, t="cal-answer", id=h["id"]), payload)
    def calendars(until, seconds=20):
        """Answers as the phone does, until the Mac is where it should be."""
        end = time.time() + seconds
        w.sock.settimeout(0.4)
        while time.time() < end:
            tell("calendar state"); time.sleep(0.1)
            now = [l for l in output().splitlines() if l.startswith("CALENDAR ")]
            if now and re.fullmatch(until, now[-1]): break
            try: h, _ = w.recv()
            except (TimeoutError, socket.timeout): continue  # the same thing, but not before Python 3.10
            if not h["t"].startswith("cal-"): continue
            calls.append(h["t"])
            if h["t"] == "cal-list": answer(h, json.dumps([{"id": "5", "name": "anna@example.com", "account": "anna@example.com", "color": "#4285F4"}]).encode())
            elif h["t"] == "cal-read":
                lines = [json.dumps(e).encode() + b"\n" for e in events.values()]
                for l in lines: answer(h, l, more=True)  # in pieces
                answer(h)
            elif h["t"] in ("cal-add", "cal-change"):
                e = dict(h["event"], cal="5")
                if h["t"] == "cal-add": e["id"] = str(len(events) + 1)
                events[e["id"]] = e
                answer(h, json.dumps(e).encode())
            else: fail(f"the Mac asked {h}")
        else: fail(f"calendars should be {until}: {now[-1:]} after {calls}")
        w.sock.settimeout(None)
    put("Dinner", 40); put("Gym", 60)
    tell("calendar put 12 Dentist"); tell("calendar put 60 Gym")
    w.send({"t": "cal-state", "on": True}); time.sleep(1.5)
    calendars("CALENDAR off .*")
    if calls: fail(f"asked for calendars while it's off: {calls}")
    tell("calendar on")
    calendars("CALENDAR ready Dentist,Gym 0 Home")
    if set(calls) != {"cal-list", "cal-read"}: fail(f"did more than look before the person agreed: {calls}")
    tell("calendar merge")
    calendars("CALENDAR upToDate Dentist,Dinner,Gym 0 Home,From Phone")
    if sorted(e["title"] for e in events.values()) != ["Dentist", "Dinner", "Gym"]: fail(f"on the phone: {events}")
    print("ok  calendars: looks first, then both sides show everything once")
    next(e for e in events.values() if e["title"] == "Dinner")["title"] = "Late dinner"
    calls.clear(); w.send({"t": "cal-changed"})
    calendars("CALENDAR upToDate Dentist,Gym,Late dinner 0 .*")
    if {"cal-add", "cal-change", "cal-remove"} & set(calls): fail(f"a change on the phone came back: {calls}")
    events.clear(); w.send({"t": "cal-changed"}); calls.clear(); time.sleep(6)
    tell("calendar check"); time.sleep(1); calendars("CALENDAR upToDate Dentist,Gym,Late dinner 0 .*")
    time.sleep(1)
    if {"cal-add", "cal-change", "cal-remove"} & set(calls): fail(f"what was deleted on the phone came back: {calls}")
    if stat.S_IMODE(os.stat(glob.glob(os.path.join(folder, "calendars-*.json"))[0]).st_mode) != 0o600: fail("others can read the calendar file")
    print("ok  a change on the phone reaches the Mac, and what's deleted on the phone stays on the Mac")
    def quietly(id, title, hours): put(title, hours); events[id] = dict(events.pop(str(len(events))), id=id)  # no "cal-changed"
    quietly("90", "Woken", 84); tell("calendar wake")
    calendars("CALENDAR upToDate Dentist,Gym,Late dinner,Woken 0 .*", seconds=30)
    print("ok  calendars: merges again after the Mac wakes up")
    quietly("91", "Yoga", 108); tell("calendar every 8")  # longer than the 5 seconds it waits for things to settle
    calendars("CALENDAR upToDate Dentist,Gym,Late dinner,Woken,Yoga 0 .*", seconds=30)
    tell("calendar every 1800")
    print("ok  calendars: merges again every so often")
    w.send({"t": "cal-state", "on": False}); calendars("CALENDAR needsPhone .*")

    # ---- The cable. A socket stands in for it: GitHub's Macs have no phone plugged in. ----
    tell("files on"); expect(w, "mac")
    door = socket.create_server(("127.0.0.1", 0))
    tell(f"cable {door.getsockname()[1]}")
    c = cable_peer.Cable(door.accept()[0], phone=phone.id, name="Test Phone", paired=cable_peer.token_hash("secret"))
    if not c.up.wait(10): fail("the Mac didn't answer over the cable")
    if c.hello.get("proof") != cable_peer.proof("secret", c.session): fail(f"no proof that it's the paired Mac: {c.hello}")
    def cables(): tell("cable-state"); time.sleep(0.3); return [l for l in output().splitlines() if l.startswith("CABLE")][-1]
    wait("the Mac to know which phone it is", lambda: phone.id in cables())

    f = phone.connect(tunnel="files"); fine("roots")
    wired = Phone(port=c.forward("link"), name="Test Phone")
    wired.id, wired.key = phone.id, phone.key
    w2 = wired.connect()
    try:
        while True: w.recv()
    except (ConnectionError, OSError): pass
    w = w2
    w.send({"t": "status", "battery": 58, "charging": True})
    wait("the battery level over the cable", lambda: state("online=1 battery=58,true"))
    fine("roots")
    print("ok  moves to the cable, and what has a connection of its own goes on")

    path = os.path.join(folder, "cable.bin")
    data = os.urandom(150_000_000)
    open(path, "wb").write(data)
    start = time.time()
    tell(f"send {path}")
    begin, got = receive_file(w)
    if got != data: fail("the file differs")
    print(f"ok  150 MB over the cable, {150 / (time.time() - start):.0f} MB/s with this test's slow end")
    w.send({"t": "file-ok", "id": begin["id"]})
    for s in (c.open("nothing"), c.open("clip")):
        s.settimeout(5)
        if s.recv(1): fail("something answered")
    print("ok  only leads to this app's own ports")

    # ---- One connection, over the cable and Wi-Fi in turn, while files go both ways. ----
    ways = {"Wi-Fi": lambda: socket.create_connection(("127.0.0.1", port), 5), "cable": lambda: c.open("link")}
    steady = SteadyPhone(phone.id, phone.key, ways["Wi-Fi"])
    going = Phone(port=steady.forward("link"), name="Test Phone")
    going.id, going.key = phone.id, phone.key
    w, f = going.connect(), going.connect(tunnel="files")
    fine("roots")
    wait("online", lambda: state("online=1"))
    up, up_name, moving = os.urandom(60_000_000), f"Up {uuid.uuid4().hex[:8]}.bin", [True]
    def switch():
        n = 0
        while moving or n < 6:
            time.sleep(0.15); n += 1
            steady.way = ways["cable" if n % 2 else "Wi-Fi"]
            steady.switch()
        print(f"    changed ways {n} times")
    switching = threading.Thread(target=switch, daemon=True); switching.start()
    start = time.time()
    tell(f"send {path}")
    sending = threading.Thread(target=send_file, args=(w, "up", up_name, up), daemon=True); sending.start()
    begin, got = receive_file(w)
    if got != data: fail("the file to the phone differs after changing ways")
    w.send({"t": "file-ok", "id": begin["id"]})
    sending.join()
    arrived = os.path.join(DOWNLOADS, up_name)
    wait("the file from the phone", lambda: os.path.exists(arrived) and os.path.getsize(arrived) == len(up), 60)
    moving.clear(); switching.join()
    if open(arrived, "rb").read() != up: fail("the file from the phone differs after changing ways")
    os.remove(arrived)
    fine("roots")
    print(f"ok  files and what else is open go on over another way, {210 / (time.time() - start):.0f} MB/s")
    try: steady.attach("other", "link", 1, 0, key=b"x" * 32); fail("somebody else got in")
    except (ConnectionError, OSError): pass
    if steady.attach("gone", "link", 5, 100)[1]["gone"] is not True: fail("it knows a connection it can't know")
    if steady.attach("nowhere", "clip", 1, 0)[1]["gone"] is not True: fail("it leads to something else")
    print("ok  only the paired phone can go on with a connection")
    w = wired.connect(); wait("online", lambda: state("online=1"))

    c.start_over()
    w.sock.settimeout(5)
    until = time.time() + 5
    try:
        while time.time() < until: w.recv()  # what the Mac said before
        fail("a connection survived starting over")
    except TimeoutError: fail("a connection survived starting over")
    except (ConnectionError, OSError): pass
    if not c.up.wait(5): fail("it doesn't start over")
    w = wired.connect(); wait("online", lambda: state("online=1"))
    # Something else than a greeting, as after this app was restarted.
    c.raw(b"\xff" * 100)
    time.sleep(1.5); c.say(cable_peer.PING)
    wait("the Mac to ask for a new greeting", lambda: c.hello["session"] == c.session and c.up.is_set())
    wait("another connection", lambda: wired.connect())
    c.pull()
    wait("the Mac to notice that it's out", lambda: phone.id not in cables())
    w = phone.connect(); wait("online over Wi-Fi", lambda: state("online=1"))
    tell("cable-usb"); time.sleep(0.5)
    print("ok  starts over, and goes on over Wi-Fi when it's pulled;", [l for l in output().splitlines() if l.startswith("USB")])

    # ---- Bluetooth, with a socket for it too. ----
    w.send({"t": "bluetooth", "on": True})
    # This test program has no text for macOS's question, like an old MacMod's.
    while expect(w, "mac")[0]["bluetooth"] != "missing": pass
    door = socket.create_server(("127.0.0.1", 0))
    tell(f"near {door.getsockname()[1]}")
    b = cable_peer.Cable(door.accept()[0])
    if not b.up.wait(10): fail("the Mac didn't answer by Bluetooth")
    if set(b.hello) != {"v", "session"}: fail(f"everyone nearby can hear who this Mac is: {b.hello}")
    s = b.open("photos"); s.settimeout(5)
    if s.recv(1): fail("photos may go by Bluetooth")
    air = Phone(port=b.forward("link"), name="Test Phone")
    air.id, air.key = phone.id, phone.key
    w = air.connect(way="bluetooth")
    w.send({"t": "status", "battery": 21, "charging": False})
    wait("the battery level by Bluetooth", lambda: state("online=1 battery=21,false"))
    def menu():
        tell("menu"); time.sleep(0.3)
        return [l for l in output().splitlines() if l.startswith("MENU")][-1]
    if "by Bluetooth" not in menu() or not re.search(r"Show Phone Screen \(off\)", menu()): fail(f"the menu: {menu()}")
    print("ok  connects by Bluetooth, without photos, storage and screens")

    def make(n, size):
        path = os.path.join(folder, n)
        with open(path, "wb") as f: f.write(os.urandom(size))
        return path, open(path, "rb").read()
    path, data = make("near.bin", 900_000)
    tell(f"send {path}")
    begin, _ = expect(w, "file-begin")
    if not begin.get("ack"): fail("it doesn't want to hear how much arrived")
    got = b""
    w.sock.settimeout(2)
    try:
        while True:
            h, p = w.recv()
            if h["t"] == "file-data": got += p
    except TimeoutError: pass
    if not 32_000 <= len(got) <= 64 * 1024: fail(f"{len(got)} bytes underway, so the rest would have to wait for them")
    w.sock.settimeout(15)
    w.send({"t": "file-got", "id": begin["id"], "got": len(got)})
    while True:
        h, p = w.recv()
        if h["t"] == "file-end": break
        if h["t"] == "file-data": got += p; w.send({"t": "file-got", "id": begin["id"], "got": len(got)})
    if got != data: fail("the file differs")
    w.send({"t": "file-ok", "id": begin["id"]})
    fid = str(uuid.uuid4())
    w.send({"t": "file-begin", "id": fid, "name": name, "size": 20_000, "ack": True})
    w.send({"t": "file-data", "id": fid}, data[:20_000])
    if expect(w, "file-got")[0]["got"] != 20_000: fail("the Mac doesn't say how much arrived")
    w.send({"t": "file-end", "id": fid}); expect(w, "file-ok")
    print("ok  a small file goes in small pieces, with little underway")

    def nothing(kind, seconds=3):
        w.sock.settimeout(seconds)
        try:
            while True:
                if w.recv()[0]["t"] == kind: fail(f"got a {kind}")
        except TimeoutError: w.sock.settimeout(15)
    path, data = make("large.bin", 5_000_000)
    tell("slow cancel"); tell(f"send {path}"); nothing("file-begin")
    if "ASKED 1 5000000 about 2 minutes" not in output(): fail("it didn't ask about a large file")
    tell("slow wait"); tell(f"send {path}"); nothing("file-begin")
    small, _ = make("small.txt", 10)
    tell(f"send {small}")  # doesn't wait behind it
    begin = expect(w, "file-begin")[0]; expect(w, "file-end"); w.send({"t": "file-ok", "id": begin["id"]})
    if begin["name"] != "small.txt": fail(f"sent {begin}")
    w = phone.connect()
    begin, got = receive_file(w)
    if begin["name"] != "large.bin" or got != data or begin.get("ack"): fail("what waited didn't come over Wi-Fi")
    w.send({"t": "file-ok", "id": begin["id"]}); time.sleep(0.5)
    w = air.connect(way="bluetooth"); time.sleep(1)
    tell("slow send"); tell(f"send {path}")
    begin = expect(w, "file-begin")[0]
    w = phone.connect()  # halfway: it starts over there
    if receive_file(w)[1] != data: fail("the file differs")
    w.send({"t": "file-ok", "id": begin["id"]}); time.sleep(0.5)
    w = air.connect(way="bluetooth"); time.sleep(1)
    tell("slow wait"); tell(f"send {path}"); nothing("file-begin")
    tell("anyway"); expect(w, "file-begin")
    w = phone.connect(); begin = receive_file(w)[0]; w.send({"t": "file-ok", "id": begin["id"]})
    b.pull()
    print("ok  a large file asks first, and waits for Wi-Fi or goes anyway")

    tell("forget")
    try:
        while True: w.recv()
    except Exception: pass
    try: phone.connect(); fail("a forgotten phone got in")
    except PermissionError: print("ok  unpairing ends the connection for good")
    print("ALL PASSED")
finally:
    mac.kill()
    if "HOME" in globals(): shutil.rmtree(HOME, ignore_errors=True)
    for f in os.listdir(DOWNLOADS):
        if f.startswith(name[:-4]): os.remove(os.path.join(DOWNLOADS, f))
