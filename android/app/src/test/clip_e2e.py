#!/usr/bin/env python3
"""Clipboard sync on a real Android system: drives the installed app with adb, against the
stand-in Mac (clip_peer.py mac). Copies and pastes in Android's own Settings search field."""
import json, os, re, subprocess, sys, time, urllib.request
import xml.etree.ElementTree as ET

PKG = "com.photosync.android"
SHOTS = sys.argv[1] if len(sys.argv) > 1 else "screens-clip"
os.makedirs(SHOTS, exist_ok=True)


def adb(*a, check=False): return subprocess.run(["adb", "shell", *a], capture_output=True, text=True, check=check).stdout
def mac(): return json.load(urllib.request.urlopen("http://127.0.0.1:8767/", timeout=5))
def post(path, body): return json.load(urllib.request.urlopen(urllib.request.Request("http://127.0.0.1:8767" + path, data=body), timeout=10))


def shot(name):
    with open(f"{SHOTS}/{name}.png", "wb") as f: subprocess.run(["adb", "exec-out", "screencap", "-p"], stdout=f)


def fail(what):
    shot("FAILED")
    print("On screen:", [n.get("text") for n in nodes() if n.get("text")])
    print(subprocess.run(["adb", "logcat", "-d", "-s", "ClipSync:V", "AndroidRuntime:E", "ActivityManager:E"], capture_output=True, text=True).stdout)
    print("Reading the screen:", adb("uiautomator", "dump", "/sdcard/ui.xml", "2>&1"))
    print(adb("dumpsys", "accessibility")[:3000])
    raise SystemExit("FAILED: " + what)


def wait(what, check, seconds=30):
    end = time.time() + seconds
    while time.time() < end:
        r = check()
        if r is not None and r is not False and r != []: return r  # (an XML element can be falsy)
        time.sleep(0.5)
    fail("waiting for " + what)


def nodes(*options):
    adb("uiautomator", "dump", *options, "/sdcard/ui.xml")
    try: found = list(ET.fromstring(adb("cat", "/sdcard/ui.xml")).iter("node"))
    except ET.ParseError: return []
    # On a slow emulator another app, such as the launcher, can stop responding; its message covers ours.
    if any("isn't responding" in (n.get("text") or "") for n in found):
        adb("input", "tap", *map(str, center(next(n for n in found if n.get("text") == "Wait"))))
        time.sleep(1)
        return []
    return found


def center(n):
    x1, y1, x2, y2 = map(int, re.findall(r"\d+", n.get("bounds")))
    return (x1 + x2) // 2, (y1 + y2) // 2


def find(text=None, cls=None):
    """An exact match if there is one, otherwise the first that contains the text."""
    all = [n for n in nodes() if cls is None or n.get("class") == cls]
    exact = [n for n in all if text is None or text in (n.get("text"), n.get("content-desc"))]
    return next(iter(exact or [n for n in all if text in (n.get("text") or "")]), None)


def type_text(text):
    """One letter at a time; the emulator drops some when they come all at once."""
    for c in text:
        adb("input", "text", c)


def tap(text, scroll=False):
    for _ in range(12):
        n = find(text)
        if n is not None:
            adb("input", "tap", *map(str, center(n)))
            return
        if scroll: adb("input", "swipe", "500", "1600", "500", "900", "300")
        time.sleep(0.7)
    fail(f"no '{text}' on screen")


def search_field(text=None):
    """Android's Settings search, with an empty text field in focus."""
    for _ in range(3):
        adb("am", "force-stop", "com.google.android.settings.intelligence")
        adb("am", "start", "-W", "-a", "android.settings.APP_SEARCH_SETTINGS")
        time.sleep(3)  # the first time, it can still close or redraw itself
        n = find(cls="android.widget.EditText")
        if n is None: continue
        adb("input", "tap", *map(str, center(n)))
        time.sleep(1)
        if find(cls="android.widget.EditText") is not None: break
    else: fail("no text field in Settings search")
    if text: type_text(text)
    time.sleep(1)


def sent(text): return any(c["text"] == text for c in mac()["clips"])


# A slow emulator's launcher can stop responding again and again, and the message about it covers our app.
adb("settings", "put", "global", "hide_error_dialogs", "1")

# ---- Pair ----
adb("pm", "grant", PKG, "android.permission.POST_NOTIFICATIONS")
adb("am", "start", "-W", "-n", f"{PKG}/.MainActivity")
for _ in range(20):  # the offer to update moves the rest down
    if find("is ready") is not None: break
    time.sleep(1)
tap("Mac")
tap("Set up clipboard sync", scroll=True)
time.sleep(7)  # the search ends without a Mac: Bonjour doesn't reach out of the emulator
for _ in range(3): adb("input", "swipe", "500", "1600", "500", "700", "300")
if find("Or type the Mac") is None: adb("input", "swipe", "500", "900", "500", "1500", "300")  # scrolled past it
tap("Or type the Mac")
time.sleep(2)  # the keyboard slides in
for _ in range(3):
    type_text("10.0.2.2")
    time.sleep(0.5)
    if find("10.0.2.2", "android.widget.EditText") is not None: break
    # The first letter can still get lost while the keyboard opens. Start over.
    adb("input", "keyevent", "KEYCODE_MOVE_END")
    adb("input", "keyevent", *["KEYCODE_DEL"] * len("10.0.2.2"))
    time.sleep(1)
else: fail("the address field lost a letter")
adb("input", "keyevent", "KEYCODE_BACK")  # hides the keyboard
time.sleep(1)
shot("1-setup")
tap("Connect", scroll=True)
wait("the code", lambda: find("Does Test Mac show this code?") is not None)
code = mac()["code"]
if find(f"{code[:3]} {code[3:]}") is None: fail("the phone shows another code than the Mac")
shot("2-code")
tap("Yes, same code")
wait("the connection", lambda: mac()["online"])
time.sleep(1)
shot("3-connected")
print("ok  paired with the same code on both sides, and connected")

# ---- Mac to phone, with the app in the background ----
search_field()
post("/text", b"fromthemac")
wait("the phone's ack", lambda: mac()["acks"])
time.sleep(1)
for _ in range(4):
    adb("input", "keyevent", "279")  # paste
    time.sleep(1)
    if find("fromthemac", "android.widget.EditText") is not None: break
    search_field()  # a freshly started emulator can close Settings search by itself
else: fail("the Mac's text couldn't be pasted")
shot("4-pasted")
print("ok  text from the Mac can be pasted in another app")

# ---- Phone to Mac by hand ----
adb("am", "start", "-W", "-a", "android.intent.action.PROCESS_TEXT", "-t", "text/plain",
    "--es", "android.intent.extra.PROCESS_TEXT", "selectedtext", "-n", f"{PKG}/.clip.ClipSendActivity")
wait("selected text on the Mac", lambda: sent("selectedtext"))
print("ok  Send to Mac from the text menu")


def copy_word(word, watched=False):
    """Selects a word in Settings search and taps Copy. Settings search sometimes closes by itself, so it tries again."""
    for _ in range(3):
        search_field(word)
        field = find(word, "android.widget.EditText")
        if field is None: continue
        x, y = int(re.findall(r"\d+", field.get("bounds"))[0]) + 60, center(field)[1]
        adb("input", "swipe", str(x), str(y), str(x), str(y), "900")  # long press
        time.sleep(1)
        # The bar with Copy and Paste is a window of its own.
        button = next((n for n in nodes("--windows") if "Copy" in (n.get("text"), n.get("content-desc"))), None)
        if button is None: continue
        # Reading the screen pauses accessibility services; wait until ours is back.
        if watched: wait("the accessibility service", watcher_bound)
        time.sleep(1)
        shot("5-copy-" + word)
        # It can have closed since, and then the tap would copy nothing. Reading the screen
        # again would pause our service again, so this asks which app has the focus instead.
        if not search_in_front(): continue
        adb("input", "tap", *map(str, center(button)))
        return
    fail("couldn't copy a word in Settings search")


def search_in_front():
    return any("mCurrentFocus" in line and "com.google.android.settings.intelligence" in line
               for line in adb("dumpsys", "window").splitlines())


def watcher_bound():
    bound = re.search(r"Bound services:\{(.*)", adb("dumpsys", "accessibility"))
    return bool(bound) and "send what I copy" in bound.group(1)


copy_word("byhandword")
time.sleep(3)
if sent("byhandword"): fail("sent without permission")
adb("am", "start", "-W", "-a", f"{PKG}.SEND_CLIPBOARD", "-n", f"{PKG}/.clip.ClipSendActivity")
wait("the clipboard on the Mac", lambda: sent("byhandword"))
print("ok  Send clipboard (tile and notification)")

# ---- Phone to Mac by itself ----
adb("settings", "put", "secure", "enabled_accessibility_services", f"{PKG}/{PKG}.clip.CopyWatcherService")
adb("settings", "put", "secure", "accessibility_enabled", "1")
wait("the accessibility service", watcher_bound)
copy_word("automaticword", watched=True)
wait("copied text to arrive by itself", lambda: sent("automaticword"), 15)
shot("6-automatic")
print("ok  copying on the phone sends it by itself")
print(subprocess.run(["adb", "logcat", "-d", "-s", "ClipSync:V"], capture_output=True, text=True).stdout[-3000:])

n = len(mac()["clips"])
post("/text", b"noecho")
time.sleep(4)
if len(mac()["clips"]) != n: fail("the Mac's own text was sent back")
print("ok  text from the Mac isn't sent back")

# ---- Pictures and reconnecting ----
post("/drop", b"")
wait("the phone to reconnect", lambda: mac()["online"], 40)
shot_png = open(f"{SHOTS}/2-code.png", "rb").read()
acks = len(mac()["acks"])
post("/image", shot_png)
wait("the picture's ack", lambda: len(mac()["acks"]) > acks)
adb("am", "start", "-W", "-n", f"{PKG}/.MainActivity")
for i in range(12):
    if find("Got a picture from your Mac") is not None: break
    y = ("1600", "900") if i % 6 < 3 else ("900", "1600")  # down, then up again
    adb("input", "swipe", "500", y[0], "500", y[1], "300")
else: fail("the picture didn't reach the clipboard")
shot("7-picture")
print("ok  reconnects by itself, and takes pictures")
crashes = subprocess.run(["adb", "logcat", "-d", "-s", "AndroidRuntime:E"], capture_output=True, text=True).stdout
if f"Process: {PKG}" in crashes: fail("the app crashed along the way")
print("ALL PASSED")
