#!/usr/bin/env python3
"""The Update button on a real Android system. This script stands in for GitHub: it serves a newer
build of the same app, and the installed one (built with UPDATE_BASE=http://10.0.2.2:8768) updates
itself. Android's own installer window must not appear, as it has the phone's colors.

    update_e2e.py <older.apk> <newer.apk> <newer build number> <folder for pictures>"""
import http.server, json, os, re, subprocess, sys, threading, time
import xml.etree.ElementTree as ET

PKG = "com.photosync.android"
OLD, NEW, BUILD, SHOTS = sys.argv[1], sys.argv[2], int(sys.argv[3]), sys.argv[4]
os.makedirs(SHOTS, exist_ok=True)


def adb(*a): return subprocess.run(["adb", "shell", *a], capture_output=True, text=True).stdout


def shot(name):
    with open(f"{SHOTS}/{name}.png", "wb") as f: subprocess.run(["adb", "exec-out", "screencap", "-p"], stdout=f)


def fail(what):
    shot("FAILED")
    print("On screen:", [n.get("text") for n in nodes() if n.get("text")])
    print(subprocess.run(["adb", "logcat", "-d", "-s", "Updater:V", "AndroidRuntime:E", "PackageInstallerSession:V", "PackageManager:W"],
                         capture_output=True, text=True).stdout[-6000:])
    raise SystemExit("FAILED: " + what)


class GitHub(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        body = json.dumps({"build": BUILD, "commit": "test"}).encode() if self.path == "/version.json" else open(NEW, "rb").read()
        self.send_response(200)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        for i in range(0, len(body), 1 << 18):  # slow enough to see the bar
            self.wfile.write(body[i:i + (1 << 18)])
            if len(body) > 1 << 18: time.sleep(8 / (len(body) / (1 << 18)))

    def log_message(self, *a): pass


def nodes():
    adb("uiautomator", "dump", "/sdcard/ui.xml")
    try: found = list(ET.fromstring(adb("cat", "/sdcard/ui.xml")).iter("node"))
    except ET.ParseError: return []
    # On a slow emulator the launcher can stop responding; its message covers ours.
    if any("isn't responding" in (n.get("text") or "") for n in found):
        tap_node(next(n for n in found if n.get("text") == "Wait"))
        return []
    return found


def tap_node(n):
    x1, y1, x2, y2 = map(int, re.findall(r"\d+", n.get("bounds")))
    adb("input", "tap", str((x1 + x2) // 2), str((y1 + y2) // 2))


def wait(what, check, seconds=60):
    end = time.time() + seconds
    while time.time() < end:
        r = check()
        if r is not None and r is not False: return r
        time.sleep(0.5)
    fail("waiting for " + what)


def find(text): return next((n for n in nodes() if text in (n.get("text") or "")), None)
def build(): return int(re.search(r"versionCode=(\d+)", adb("dumpsys", "package", PKG)).group(1))
def focus(): return " ".join(l for l in adb("dumpsys", "window").splitlines() if "mCurrentFocus" in l or "mFocusedApp" in l)


threading.Thread(target=http.server.ThreadingHTTPServer(("", 8768), GitHub).serve_forever, daemon=True).start()
adb("cmd", "uimode", "night", "yes")
adb("pm", "uninstall", PKG)
subprocess.run(["adb", "install", OLD], check=True)
adb("pm", "grant", PKG, "android.permission.POST_NOTIFICATIONS")
adb("appops", "set", PKG, "REQUEST_INSTALL_PACKAGES", "allow")
before = build()
assert before < BUILD
adb("am", "start", "-W", "-n", f"{PKG}/.MainActivity")
wait("the update banner", lambda: find(f"Version 1.0.{BUILD} is ready"))
shot("1-ready")
tap_node(wait("the Update button", lambda: next((n for n in nodes() if n.get("text") == "Update"), None)))

seen, n, end = set(), 0, time.time() + 120
while build() == before:
    if time.time() > end: fail("the update never arrived")
    seen.update(re.findall(r"[\w.]*packageinstaller[\w./]*", focus()))
    if n < 12: shot(f"2-updating-{n:02}")
    n += 1
    time.sleep(0.3)
assert build() == BUILD
if seen: fail(f"Android's installer opened: {seen}")
print("ok: updated itself, without Android's installer")

wait("the notification", lambda: "DroidDrop is updated" in adb("dumpsys", "notification", "--noredact"))
adb("cmd", "statusbar", "expand-notifications")
note = wait("the notification on screen", lambda: find("DroidDrop is updated"))
shot("3-notification")
tap_node(note)
wait("the new version on screen", lambda: PKG in focus() and find("Connect to your Mac") is not None)
if find("is ready") is not None: fail("it still offers the update")
if "DroidDrop is updated" in adb("dumpsys", "notification", "--noredact").split("Notification List:")[-1].split("mArchive")[0]:
    fail("the notification stayed")
shot("4-updated")
print("ok: the notification opens the new version")
