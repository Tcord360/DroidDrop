#!/usr/bin/env python3
"""This Mac's own notifications on a stand-in phone, read from the real Notification Center.
GitHub's Macs let the test read its database, which a person's Mac only does with Full Disk Access.

    notes_test.py <test program> <empty folder>
"""
import os, subprocess, sys, time, uuid

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "../../..")
sys.path.insert(0, os.path.join(ROOT, "android/app/src/test"))
from clip_peer import Phone

binary, folder = sys.argv[1], os.path.abspath(sys.argv[2])
os.makedirs(folder, exist_ok=True)
log = open(os.path.join(folder, "mac.log"), "w+")
mac = subprocess.Popen([binary, folder], stdin=subprocess.PIPE, stdout=log, stderr=subprocess.STDOUT, text=True)
DB = os.path.expanduser("~/Library/Group Containers/group.com.apple.usernoted/db2/db")


def output(): return open(log.name).read()
def tell(line): mac.stdin.write(line + "\n"); mac.stdin.flush()


def look():
    """What the database has, for when this fails."""
    for sql in (".schema app", ".schema record", "SELECT * FROM app", "SELECT app_id, delivered_date, presented, style, hex(data) FROM record ORDER BY rec_id DESC LIMIT 3"):
        r = subprocess.run(["sqlite3", DB, sql], capture_output=True, text=True)
        print(f"$ {sql}\n{r.stdout[-3000:]}{r.stderr}")


def fail(what):
    look()
    raise SystemExit(f"FAILED: {what}\n--- Mac log ---\n{output()}")


def wait(what, check, seconds=20):
    end = time.time() + seconds
    while time.time() < end:
        r = check()
        if r: return r
        time.sleep(0.3)
    fail("waiting for " + what)


def expect(w, kind):
    while True:
        try: h, p = w.recv()
        except TimeoutError: fail(f"no {kind} came")
        if h["t"] == kind: return h, p


def notify(title, text):
    subprocess.run(["osascript", "-e", f'display notification "{text}" with title "{title}"'], check=True)


try:
    def state():
        tell("state"); time.sleep(0.3)
        lines = [l for l in output().splitlines() if l.startswith("STATE")]
        return lines[-1] if lines else ""
    port = int(wait("the port", lambda: [p.split("=")[1] for p in state().split() if p.startswith("port=") and p != "port=0"])[0])
    phone = Phone(port=port, name="Test Phone")
    tell(f"invite {phone.id}"); time.sleep(0.5)
    phone.pair(lambda code: None)
    w = phone.connect()
    w.sock.settimeout(30)
    notify("Before", "This was there already")
    time.sleep(3)
    w.send({"t": "mac-notes-set", "on": True})
    about = expect(w, "mac")[0]
    if about["notes"] != "on": fail(f"macOS doesn't let the test read them: {about['notes']}")
    time.sleep(3)
    text = f"Hello {uuid.uuid4().hex[:8]}"
    notify("From this Mac", text)
    posted = time.time()
    h, icon = expect(w, "mac-note")
    print(f"    after {time.time() - posted:.1f} s")
    if (h["title"], h["text"]) != ("From this Mac", text) or abs(h["when"] / 1000 - time.time()) > 60: fail(f"wrong notification: {h}")
    print(f"ok  macOS {os.popen('sw_vers -productVersion').read().strip()}: a real notification of {h['app']} ({h['id']}) reaches the phone, icon of {len(icon)} bytes")
    w.send({"t": "mac-apps-ask"})
    apps = expect(w, "mac-apps")[0]["apps"]
    if h["id"] not in [a["id"] for a in apps]: fail(f"the app isn't listed: {apps}")
    if any(a["id"].startswith("_") for a in apps): fail(f"parts of macOS are listed: {apps}")
    print(f"ok  {len(apps)} apps to choose from: {', '.join(a['name'] for a in apps)}")
finally:
    mac.kill()
