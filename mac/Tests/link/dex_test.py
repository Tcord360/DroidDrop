#!/usr/bin/env python3
"""DeX on the Mac without a phone: the real Mac code against a stand-in for adb's server.

    dex_test.py <test program> <empty folder>
"""
import json, os, re, socket, struct, subprocess, sys, threading, time

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "../../..")
sys.path.insert(0, os.path.join(ROOT, "android/app/src/test"))
from clip_peer import Phone, video

binary, folder = sys.argv[1], os.path.abspath(sys.argv[2])
os.makedirs(folder, exist_ok=True)
devices = ""
services, streams, helpers = [], [], []


def exactly(c, n):
    out = b""
    while len(out) < n:
        part = c.recv(n - len(out))
        if not part: raise ConnectionError
        out += part
    return out


def serve(c):
    try:
        while True:
            ask = exactly(c, int(exactly(c, 4), 16)).decode()
            c.sendall(b"OKAY")
            if ask.startswith("host:transport:"): continue
            if ask.startswith("host:"):
                text = {"host:version": "0029", "host:devices-l": devices}[ask]
                c.sendall(b"%04x" % len(text) + text.encode())
                return c.close()
            if "DexHelper" in ask:
                helpers.append(ask)
                return c.close()
            services.append(ask)
            return streams.append(c)
    except ConnectionError: pass


server = socket.create_server(("127.0.0.1", 5037))
def accept():
    while True: threading.Thread(target=serve, args=(server.accept()[0],), daemon=True).start()
threading.Thread(target=accept, daemon=True).start()

log = open(os.path.join(folder, "mac.log"), "w+")
mac = subprocess.Popen([binary, folder], stdin=subprocess.PIPE, stdout=log, stderr=subprocess.STDOUT, text=True)
def tell(line): mac.stdin.write(line + "\n"); mac.stdin.flush()
def output(): return open(log.name).read()
def fail(what): mac.kill(); raise SystemExit(f"FAILED: {what}\n--- Mac log ---\n{output()}")
def wait(what, check, seconds=20):
    end = time.time() + seconds
    while time.time() < end:
        r = check()
        if r: return r
        time.sleep(0.2)
    fail("waiting for " + what)
def dex():
    tell("dex-state"); time.sleep(0.2)
    return ([l for l in output().splitlines() if l.startswith("DEX")] or [""])[-1]
def send(c, header, payload=b""):
    j = json.dumps(header).encode()
    c.sendall(struct.pack(">II", 4 + len(j) + len(payload), len(j)) + j + payload)
def heard(c):
    c.settimeout(10)
    body = exactly(c, struct.unpack(">I", exactly(c, 4))[0])
    return json.loads(body[4:4 + struct.unpack(">I", body[:4])[0]])


tell("dex Samsung SM-S721B")
wait("the steps", lambda: dex().startswith("DEX plugIn"))
devices = "R5CX           unauthorized usb:1-1 transport_id:1\n"
wait("the question on the phone", lambda: dex().startswith("DEX allow"))
devices = "R5CX           device usb:1-1 product:r12s model:SM_S721B device:r12s transport_id:1\n"
c = wait("DeX to be started", lambda: streams and streams[-1])
if "exec app_process / com.photosync.android.dex.DexServer " not in services[-1]: fail(f"another command: {services}")
print("ok  asks for the phone, then starts DeX on it")

config, pictures = video()
send(c, {"t": "dex", "dex": True, "display": 2, "way": "display"})
send(c, {"t": "locked", "on": True})
send(c, {"t": "format", "w": 640, "h": 400}, config)
for key, p in pictures: send(c, {"t": "frame", "key": key}, p); time.sleep(0.01)
now = wait("the picture", lambda: dex().startswith(f"DEX showing {len(pictures)} 640 display locked") and dex())
send(c, {"t": "locked", "on": False})
wait("it to be unlocked", lambda: " open " in dex())
print("ok  the picture shows, and whether the phone is locked")

if "controls" not in dex():
    print("--  this Mac doesn't give the window the keyboard, so that part wasn't tested")
else:
    tell("dex-event copy"); tell("dex-event click")
    got = [heard(c) for _ in range(5)]
    want = [{"t": "keys", "m": 1, "k": []}, {"t": "keys", "m": 1, "k": [6]}, {"t": "keys", "m": 0, "k": []}] + \
           [{"t": "mouse", "b": b, "x": 0, "y": 0, "w": 0, "h": 0} for b in (1, 0)]
    if [m for m in got if m["t"] == "keys" or m["x"] == m["y"] == 0] != want: fail(f"the keys and clicks were {got}")
    tell("dex-event release")
    wait("the pointer to be the Mac's again", lambda: "free" in dex())
    tell("dex-event click")
    wait("DeX to have the pointer again", lambda: "controls" in dex())
    tell("dex-event release-both")
    wait("control and command to give it back", lambda: "free" in dex())
    print("ok  command-C and a click arrive, and command-escape or control-command gives the pointer back")

c.close()
wait("the end", lambda: dex().startswith("DEX ended"))
tell("dex-close"); wait("the window to close", lambda: dex().startswith("DEX off"))
tell("dex Samsung SM-S721B")
c = wait("a second start", lambda: len(streams) > 1 and streams[-1])
c.close()  # what happens when the phone's app is too old
wait("the advice to update", lambda: "up to date" in dex())
tell("dex-close"); time.sleep(0.5)
tell("dex Samsung SM-S721B")
c = wait("a third start", lambda: len(streams) > 2 and streams[-1])
send(c, {"t": "error", "code": "old-one-ui"})
wait("the reason", lambda: "One UI 8" in dex())
tell("dex-close")
print("ok  says why when it stops or can't start")


def expect(w, kind):
    while True:
        h, _ = w.recv()
        if h["t"] == kind: return h
def state():
    tell("state"); time.sleep(0.3)
    return ([l for l in output().splitlines() if l.startswith("STATE")] or [""])[-1]
def show(s):
    s.send({"t": "dex", "dex": True, "display": 3, "way": "display"})
    s.send({"t": "format", "w": 640, "h": 400}, config)
    for key, p in pictures: s.send({"t": "frame", "key": key}, p); time.sleep(0.01)
    wait("the picture without a cable", lambda: dex().startswith(f"DEX showing {len(pictures)} 640 display"))

phone = Phone(port=int(wait("the port", lambda: re.search(r"port=([1-9]\d*)", state()))[1]), name="Samsung SM-S721B")
tell(f"invite {phone.id}"); time.sleep(0.5)
phone.pair()
w = phone.connect()
wait("the phone", lambda: "online=1" in state())
w.send({"t": "dex-state", "ready": False})
known = len(streams)
helpers.clear()
tell("dex Samsung SM-S721B")
c = wait("DeX over the cable", lambda: len(streams) > known and streams[-1])
helper = wait("the helper to be started", lambda: helpers and helpers[-1])
if not helper.startswith("shell:") or "setsid" not in helper: fail(f"another command: {helper}")
send(c, {"t": "dex", "dex": True, "display": 2, "way": "display"})
send(c, {"t": "format", "w": 640, "h": 400}, config)
for key, p in pictures: send(c, {"t": "frame", "key": key}, p)
wait("the picture", lambda: dex().startswith("DEX showing"))
w.send({"t": "dex-state", "ready": True}); time.sleep(0.5)
print("ok  the cable comes first, and leaves a helper on the phone")

devices = ""
c.close()  # the cable comes out
ask = expect(w, "dex-open")
if not re.fullmatch(r"\d+x\d+/\d+", ask["size"]): fail(f"asked for {ask}")
s = phone.connect(tunnel=ask["id"])
show(s)
if "controls" in dex():
    tell("dex-event click")
    if expect(s, "mouse")["b"] != 1: fail("the click didn't arrive")
expect(s, "here")
tell("dex-close")
try:
    while True: s.recv()
except (ConnectionError, OSError): pass
print("ok  goes on without the cable, and hangs up when the window closes")

w.send({"t": "dex-start"})  # Start DeX on the phone
w.send({"t": "dex-state", "ready": True, "id": expect(w, "dex-open")["id"]})
wait("the reason", lambda: "start it. Try again" in dex())
tell("dex-close"); time.sleep(0.5)
tell("dex Samsung SM-S721B")
w.send({"t": "dex-state", "ready": False, "id": expect(w, "dex-open")["id"]})
wait("the steps when the helper is gone", lambda: dex().startswith("DEX plugIn"))
tell("dex-close")
w.send({"t": "dex-state", "ready": True}); time.sleep(0.5)
tell("dex-wireless off")
expect(w, "dex-quit")
tell("dex Samsung SM-S721B")
wait("the steps when it's turned off", lambda: dex().startswith("DEX plugIn"))
tell("dex-close"); tell("dex-wireless on"); time.sleep(0.5)
print("ok  says what to do without the helper, and can be turned off")

# After a restart of the phone, plugging it in is enough.
def cabled():
    count = len(helpers)
    tell("dex-cabled USB1"); time.sleep(2)
    return len(helpers) - count
w.send({"t": "dex-state", "ready": False}); time.sleep(0.5)
if cabled() != 1: fail("the cable didn't start the helper again")
w.send({"t": "dex-state", "ready": True}); time.sleep(0.5)
if cabled() != 0: fail("it started a second helper")
w.send({"t": "dex-state", "ready": False}); tell("dex-wireless off"); time.sleep(0.5)
if cabled() != 0: fail("it started the helper while DeX without the cable is off")
tell("dex-wireless on")
print("ok  plugging the cable in puts the helper back")
mac.stdin.close(); mac.wait(10)
