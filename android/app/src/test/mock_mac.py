# Stand-in for the DroidDrop Mac app, speaking the same protocol as
# mac/Sources/DroidDropMac/SyncService.swift. Used by the Android emulator tests.
#
#   python3 mock_mac.py <folder for received files> [--port 8765] [--delay 0.0]
#
# Extra test-only endpoint: GET /_test/stats -> {"uploads": n, "duplicates": n, "done": n, "devices": [...]}
import argparse, json, os, socket, threading, time, urllib.parse

ap = argparse.ArgumentParser()
ap.add_argument("out")
ap.add_argument("--port", type=int, default=8765)
ap.add_argument("--code", default="123456")
ap.add_argument("--delay", type=float, default=0.0, help="seconds to wait per upload")
ap.add_argument("--link", type=int, default=0, help="port of link_mac.py, the encrypted connection")
args = ap.parse_args()
os.makedirs(args.out, exist_ok=True)

lock = threading.Lock()
devices = {}      # token -> {"id", "name", "settings"}
entries = {}      # raw key -> (device id, file name)
stats = {"uploads": 0, "duplicates": 0, "done": 0, "burstTagged": 0}


def resp(c, status, obj):
    b = json.dumps(obj).encode()
    c.sendall(f"HTTP/1.1 {status} X\r\nContent-Type: application/json\r\nContent-Length: {len(b)}\r\nConnection: close\r\n\r\n".encode() + b)
    c.close()


def handle(c):
    try:
        serve(c)
    except Exception as e:  # keep the server alive whatever a test does
        print("error", e, flush=True)
        try: c.close()
        except Exception: pass


def serve(c):
    buf = b""
    while b"\r\n\r\n" not in buf:
        d = c.recv(65536)
        if not d: c.close(); return
        buf += d
    head, rest = buf.split(b"\r\n\r\n", 1)
    lines = head.decode().split("\r\n")
    m, p = lines[0].split(" ")[:2]
    p = p.split("?")[0]
    h = {l.split(":", 1)[0].strip().lower(): l.split(":", 1)[1].strip() for l in lines[1:] if ":" in l}
    if "chunked" in h.get("transfer-encoding", ""):
        return resp(c, 411, {"error": "chunked"})
    n = int(h.get("content-length", "0"))
    tok = h.get("x-photosync-token")
    if p == "/_test/stats":
        with lock:
            return resp(c, 200, dict(stats, devices=[d["name"] for d in devices.values()], received=len(entries),
                                     files=sorted(fn for _, fn in entries.values())))
    if p not in ("/ping", "/pair") and tok not in devices:
        return resp(c, 401, {"error": "This phone isn't paired with this Mac"})
    body = rest
    while len(body) < n:
        d = c.recv(1 << 20)
        if not d: c.close(); return
        body += d
    body = body[:n]

    if p == "/ping":
        return resp(c, 200, dict({"app": "PhotoSync", "name": "Test Mac", "version": 1}, **({"link": args.link} if args.link else {})))
    if p == "/link":
        return resp(c, 200, {"port": args.link}) if args.link else resp(c, 404, {"error": "Not found"})
    if p == "/pair":
        j = json.loads(body)
        if j["code"] != args.code:
            return resp(c, 403, {"error": "Wrong pairing code"})
        with lock:
            prev = [{"id": d["id"], "name": d["name"], "pairedAt": int(time.time() * 1000),
                     "hasSettings": d["settings"] is not None} for d in devices.values()]
            t = "tok%d" % (len(devices) + stats["done"] + int(time.time() * 1000))
            devices[t] = {"id": "dev-" + t, "name": j["deviceName"], "settings": None}
        return resp(c, 200, {"token": t, "name": "Test Mac", "previous": prev})
    if p == "/settings":
        with lock: devices[tok]["settings"] = json.loads(body)
        return resp(c, 200, {"ok": True})
    if p == "/restore":
        old = json.loads(body)["fromDeviceId"]
        with lock:
            ot = [k for k, d in devices.items() if d["id"] == old and k != tok]
            if not ot: return resp(c, 404, {"error": "nope"})
            rec = devices.pop(ot[0])
            devices[tok] = {"id": rec["id"], "name": devices[tok]["name"], "settings": rec["settings"]}
        return resp(c, 200, {"name": "Test Mac", "settings": rec["settings"] or {}})
    if p == "/check":
        ks = json.loads(body)["keys"]
        with lock: missing = [k for k in ks if k not in entries]   # any pairing counts, like the Mac
        return resp(c, 200, {"missing": missing})
    if p == "/upload":
        k = urllib.parse.unquote(h["x-key"]); fn = urllib.parse.unquote(h["x-filename"])
        if args.delay: time.sleep(args.delay)
        with lock:
            if k in entries:
                stats["duplicates"] += 1
                return resp(c, 200, {"ok": True, "duplicate": True})
            entries[k] = (devices[tok]["id"], fn)
            stats["uploads"] += 1
            if h.get("x-burst-id"): stats["burstTagged"] += 1
        open(os.path.join(args.out, fn), "wb").write(body)
        print("UPLOAD", k, fn, len(body), h.get("x-mime"), h.get("x-date-taken"), flush=True)
        return resp(c, 200, {"ok": True})
    if p == "/done":
        with lock: stats["done"] += 1
        return resp(c, 200, {"ok": True})
    resp(c, 404, {"error": "not found"})


s = socket.socket()
s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
s.bind(("0.0.0.0", args.port))
s.listen(64)
print("mock Mac listening on", args.port, flush=True)
while True:
    c, _ = s.accept()
    threading.Thread(target=handle, args=(c,), daemon=True).start()
