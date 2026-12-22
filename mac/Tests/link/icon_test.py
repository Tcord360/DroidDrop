#!/usr/bin/env python3
"""Notifications with the phone app's own icon, in macOS itself: allows them and clicks one like a person would.

    icon_test.py <test program, with NoteApp next to it> <empty folder> <folder for screenshots>
"""
import json, os, re, struct, subprocess, sys, time, zlib

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "../../..")
sys.path.insert(0, os.path.join(ROOT, "android/app/src/test"))
from clip_peer import Phone

binary, folder, shots = sys.argv[1], os.path.abspath(sys.argv[2]), os.path.abspath(sys.argv[3])
os.makedirs(folder, exist_ok=True); os.makedirs(shots, exist_ok=True)
log = open(os.path.join(folder, "mac.log"), "w+")
mac = subprocess.Popen([binary, folder], stdin=subprocess.PIPE, stdout=log, stderr=subprocess.STDOUT, text=True)
PKG = "com.example.testmail"
home = os.path.join(folder, "Notification Apps", PKG)


def output(): return open(log.name).read()
def tell(line): mac.stdin.write(line + "\n"); mac.stdin.flush()
def shot(name): subprocess.run(["screencapture", "-x", os.path.join(shots, name + ".png")])


def centre(what, words=""):
    """Runs through everything Notification Center has on screen: "list" it, "allow", or "press" the one with these words."""
    script = f'''
    set r to ""
    tell application "System Events"
      repeat with p in (every process whose bundle identifier is "com.apple.notificationcenterui")
        repeat with w in windows of p
          repeat with e in (entire contents of w)
            try
              set t to (role of e) & " | " & (subrole of e as text)
              try
                set t to t & " | " & (description of e as text)
              end try
              try
                set t to t & " | " & (value of e as text)
              end try
              set isIt to "{what}" is "press" and t contains "{words}" and t contains "AXNotificationCenter"
              repeat with a in actions of e
                set d to description of a
                set t to t & " [" & d & "]"
                if "{what}" is "allow" and d contains "Allow" and d does not contain "Don" then
                  perform a
                  return "done"
                end if
                if isIt and (name of a) is "AXPress" then
                  perform a
                  return "done"
                end if
              end repeat
              set r to r & t & linefeed
            end try
          end repeat
        end repeat
      end repeat
    end tell
    return r'''
    try: p = subprocess.run(["osascript", "-e", script], capture_output=True, text=True, timeout=40)
    except subprocess.TimeoutExpired: return "too slow"
    return (p.stdout + p.stderr).strip()


def fail(what):
    shot("FAILED")
    print(centre("list"))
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
    port = int(wait("the port", lambda: state(r"port=([1-9]\d*)")).group(1))
    phone = Phone(port=port, name="Test Phone")
    tell(f"invite {phone.id}"); time.sleep(0.5)
    phone.pair(lambda code: None)
    w = phone.connect()
    wait("online", lambda: state("online=1"))
    tell("opens webApp"); tell("icons on"); time.sleep(0.3)
    def note(n, text): w.send({"t": "note", "key": f"0|{PKG}|{n}|null|10123", "pkg": PKG, "app": "Test Mail", "title": "Anna", "text": text,
                               "photo": False, "site": "example.com", "time": time.time() * 1000})
    note(1, "First")
    if expect(w, "icon-ask")[0]["pkg"] != PKG: fail("asked for another icon")
    w.send({"t": "app-icon", "pkg": PKG}, icon())
    wait("its own app", lambda: os.path.isdir(os.path.join(home, "Test Mail.app")))
    subprocess.run(["codesign", "--verify", "--strict", os.path.join(home, "Test Mail.app")], check=True)
    time.sleep(35); shot("1-allow")  # the question has to stay until someone answers it
    wait("macOS to ask, and Allow", lambda: centre("allow") == "done", 60)
    wait("the answer", lambda: read("allowed") == "yes")
    print("ok  makes an app with the phone app's name and icon, and macOS asks about it")

    note(2, "Lunch tomorrow?")
    wait("it to be posted", lambda: not waiting())
    time.sleep(2); shot("2-notification")
    wait("the notification, and a click", lambda: centre("press", "Lunch tomorrow?") == "done", 60)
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
    wait("a click after it quit", lambda: centre("press", "After it quit") == "done", 60)
    wait("the website again", lambda: output().count("OPEN any") > before)
    print("ok  a click also works when the small app isn't running")
    print("ALL PASSED")
finally:
    mac.kill()
    subprocess.run(["pkill", "-x", "NoteApp"])
