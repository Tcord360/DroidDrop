#!/usr/bin/env python3
"""Stand-in for the Mac's end of Phone and Mac (LinkServer.swift), for the emulator test.

    link_mac.py <folder for received files> [--port 8768] [--control 8769]

The control port answers GET with everything the phone said. POST /send sends the JSON in the body
as a message, POST /file?<name> sends the body as a file, POST /drop loses the connection.
POST /slow with a number of seconds takes that long for every piece of a file from the phone. POST /away with on or off
is a Mac that's asleep or awake again.
The phone sees the folder <folder>-home as the Mac's files; POST /files with on, off or ask changes whether it may.
Port 8770 is the phone's storage: WebDAV, passed on to the phone like LinkServer does. Port 8771 is DeX over the phone's own
connection: {"size": ...} first, then what DexServer says and hears. --phone <id>:<key> is a phone that's paired already.
"""
import argparse, base64, hashlib, http.server, json, os, shutil, socket, struct, sys, threading, time, urllib.parse, uuid

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from clip_peer import Mac, b64, unb64, video
from steady_peer import SteadyMac


BASE = "/dropdroid-0123456789abcdef/Test Phone"


ABOUT = {"t": "mac", "locked": False, "bluetooth": "on", "model": "MacBook Air (13-inch, M3, 2024)", "chip": "Apple M3", "system": "macOS 27.3",
         "memory": 16 << 30, "disk": 494_384_795_648, "free": 212_700_000_000,
         "screens": [{"name": "Built-in Retina Display", "builtin": True, "inches": 13.6, "width": 2560, "height": 1664},
                     {"name": "Studio Display", "builtin": False, "inches": 27, "width": 5120, "height": 2880}]}

THUMBNAIL = base64.b64decode("/9j/4AAQSkZJRgABAQAAAQABAAD/2wBDAA0JCgsKCA0LCgsODg0PEyAVExISEyccHhcgLikxMC4pLSwzOko+MzZGNywtQFdBRkxOUlNSMj5aYVpQYEpRUk//2wBDAQ4ODhMREyYVFSZPNS01T09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT0//wAARCAAgACADASIAAhEBAxEB/8QAHwAAAQUBAQEBAQEAAAAAAAAAAAECAwQFBgcICQoL/8QAtRAAAgEDAwIEAwUFBAQAAAF9AQIDAAQRBRIhMUEGE1FhByJxFDKBkaEII0KxwRVS0fAkM2JyggkKFhcYGRolJicoKSo0NTY3ODk6Q0RFRkdISUpTVFVWV1hZWmNkZWZnaGlqc3R1dnd4eXqDhIWGh4iJipKTlJWWl5iZmqKjpKWmp6ipqrKztLW2t7i5usLDxMXGx8jJytLT1NXW19jZ2uHi4+Tl5ufo6erx8vP09fb3+Pn6/8QAHwEAAwEBAQEBAQEBAQAAAAAAAAECAwQFBgcICQoL/8QAtREAAgECBAQDBAcFBAQAAQJ3AAECAxEEBSExBhJBUQdhcRMiMoEIFEKRobHBCSMzUvAVYnLRChYkNOEl8RcYGRomJygpKjU2Nzg5OkNERUZHSElKU1RVVldYWVpjZGVmZ2hpanN0dXZ3eHl6goOEhYaHiImKkpOUlZaXmJmaoqOkpaanqKmqsrO0tba3uLm6wsPExcbHyMnK0tPU1dbX2Nna4uPk5ebn6Onq8vP09fb3+Pn6/9oADAMBAAIRAxEAPwC5RRRXyB9YFFFFABRRRQAUUUUAf//Z")  # an orange square


class LinkMac(Mac):
    def __init__(self, folder, port, control):
        self.folder, self.messages, self.files, self.screen = folder, [], [], None
        os.makedirs(folder, exist_ok=True)
        super().__init__(port, control)
        self.control.server_close()
        mac = self
        self.waiting, self.seen, self.connects, self.way = {}, 0, 0, None
        self.steady = SteadyMac({"link": port, "photos": 8765}, lambda phone: self.phones.get(phone), port)
        self.home, self.may, self.cut = folder.rstrip("/") + "-home", "ask", False
        self.notes, self.apps = "off", {"com.apple.MobileSMS": True, "com.apple.mail": True}
        self.slow, self.away = 0, False
        shutil.rmtree(self.home, ignore_errors=True)
        os.makedirs(self.home + "/Documents")
        threading.Thread(target=self._storage, args=(socket.create_server(("127.0.0.1", 8770)),), daemon=True).start()
        threading.Thread(target=self._dex, args=(socket.create_server(("127.0.0.1", 8771)),), daemon=True).start()

        class Control(http.server.BaseHTTPRequestHandler):
            def do_GET(self):
                self._reply({"code": mac.code, "online": mac.live is not None, "messages": mac.messages, "files": mac.files, "screen": mac.screen, "seen": mac.seen, "connects": mac.connects, "ways": mac.steady.ways, "way": mac.way})

            def do_POST(self):
                body = self.rfile.read(int(self.headers.get("Content-Length", 0)))
                path, _, query = self.path.partition("?")
                if path == "/away":
                    mac.away = body == b"on"
                    live = mac.live
                    if mac.away: mac.live = None
                    if mac.away and live: live.sock.shutdown(socket.SHUT_RDWR)
                    return self._reply({"ok": True})
                if path == "/slow":
                    mac.slow = float(body)
                    return self._reply({"ok": True})
                if not mac.live: return self._reply({"ok": False})
                if path == "/drop": mac.live.sock.shutdown(socket.SHUT_RDWR)
                elif path == "/files":
                    mac.may = body.decode()
                    mac.live.send(dict(ABOUT, files=mac.may))
                elif path == "/cut": mac.cut = True  # lose the connection halfway through the next file from the phone
                elif path == "/send": mac.live.send(json.loads(body))
                elif path == "/picture": mac.live.send(json.loads(urllib.parse.unquote(query)), body)  # a message with something after it
                elif path == "/file":
                    fid = str(uuid.uuid4())
                    mac.live.send({"t": "file-begin", "id": fid, "name": urllib.parse.unquote(query), "size": len(body), "ack": mac.way == "bluetooth"})
                    for i in range(0, len(body), 512 * 1024):
                        mac.live.send({"t": "file-data", "id": fid}, body[i:i + 512 * 1024])
                    mac.live.send({"t": "file-end", "id": fid})
                self._reply({"ok": True})

            def _reply(self, o):
                b = json.dumps(o).encode()
                self.send_response(200); self.send_header("Content-Length", str(len(b))); self.end_headers()
                self.wfile.write(b)

            def log_message(self, *a): pass
        self.control = http.server.ThreadingHTTPServer(("", control), Control)

    def _storage(self, srv):
        while True:
            client, _ = srv.accept()
            tid = str(uuid.uuid4())
            self.waiting[tid] = client
            if self.live: self.live.send({"t": "storage-open", "id": tid, "base": BASE})
            else: client.close()

    def _dex(self, srv):
        while True:
            client, _ = srv.accept()
            tid = "dex-" + str(uuid.uuid4())
            size = self._frame(client)[0]["size"]
            self.waiting[tid] = client
            if self.live: self.live.send({"t": "dex-open", "id": tid, "size": size})
            else: client.close()

    @staticmethod
    def _frame(client):
        def read(n):
            out = b""
            while len(out) < n:
                part = client.recv(n - len(out))
                if not part: raise ConnectionError("closed")
                out += part
            return out
        body = read(struct.unpack(">I", read(4))[0])
        n = struct.unpack(">I", body[:4])[0]
        return json.loads(body[4:4 + n]), body[4 + n:]

    def _carry_dex(self, w, client):
        def to_phone():
            try:
                while True: w.send(*self._frame(client))
            except OSError: pass
            try: w.sock.shutdown(socket.SHUT_RDWR)
            except OSError: pass
        threading.Thread(target=to_phone, daemon=True).start()
        try:
            while True:
                h, p = w.recv()
                j = json.dumps(h).encode()
                client.sendall(struct.pack(">II", 4 + len(j) + len(p), len(j)) + j + p)
        finally: client.close()

    def _show_screen(self, w):
        """What the phone's screen sends. The control port gives its size and the number of pictures; the video goes to a file."""
        self.screen = {"pictures": 0, "formats": [], "open": True}
        try:
            with open(os.path.join(self.folder, "screen.h264"), "wb") as f:
                while True:
                    h, p = w.recv()
                    if h["t"] == "format": self.screen["formats"].append([h["w"], h["h"]])
                    else: self.screen["pictures"] += 1
                    f.write(p); f.flush()
        finally: self.screen["open"] = False

    def _send_screen(self, w):
        config, pictures = video()
        w.send({"t": "format", "w": 640, "h": 400}, config)
        self.seen = n = 0
        def confirmed():
            try:
                while True:
                    h = w.recv()[0]
                    if h["t"] == "seen": self.seen = h["n"]
            except Exception: pass
        threading.Thread(target=confirmed, daemon=True).start()
        while True:
            for key, p in pictures:
                n += 1
                end = time.time() + 10
                while n - self.seen > 3:  # like the Mac: no more than three underway
                    if time.time() > end: raise TimeoutError("the phone doesn't confirm pictures")
                    time.sleep(0.002)
                w.send({"t": "frame", "key": key, "n": n}, p); time.sleep(1 / 30)

    def _files(self, w):
        """What MacFiles.swift does, as far as the phone can tell."""
        def real(path):
            if not path.startswith("home") or "/." in path: raise PermissionError("refused")
            return self.home + path[4:]
        def rev(p): s = os.stat(p); return f"{s.st_ino}-{s.st_size}-{s.st_mtime_ns}"
        def item(path):
            p = real(path)
            if not os.path.exists(p): raise FileNotFoundError("gone")
            i = {"name": os.path.basename(p), "path": path, "write": True, "modified": int(os.stat(p).st_mtime * 1000), "kind": "folder"}
            if p.endswith(".app"): i["kind"] = "package"
            elif os.path.isfile(p): i.update(kind="file", size=os.path.getsize(p), rev=rev(p))
            return i
        part = None
        while True:
            h, data = w.recv()
            t, path = h["t"], h.get("path", "")
            out, payload = {}, b""
            if t != "write": self.messages.append(h)
            try:
                if self.may != "on": raise PermissionError(self.may)
                if t == "roots": out["roots"] = [{"path": "home", "name": "anna", "write": True}, {"path": "disk-1", "name": "Backup", "write": False}]
                elif t == "list": payload = json.dumps([item(f"{path}/{n}") for n in os.listdir(real(path))]).encode()
                elif t == "stat": out["item"] = item(path)
                elif t == "read":
                    if h["rev"] != rev(real(path)): raise PermissionError("changed")
                    with open(real(path), "rb") as f: f.seek(h["at"]); payload = f.read(h["n"])
                elif t == "thumb": payload = THUMBNAIL
                elif t == "write-begin": part = b""
                elif t == "write":
                    part += data
                    if self.cut:
                        self.cut = False
                        print("cut off after", len(part), flush=True)
                        self.live.sock.shutdown(socket.SHUT_RDWR)
                        return w.sock.close()
                elif t == "write-end":
                    assert (len(part), hashlib.sha256(part).hexdigest()) == (h["size"], h["sha"]), "damaged"
                    out["conflict"] = False
                    if "name" in h: path += "/" + h["name"]
                    elif os.path.exists(real(path)) and rev(real(path)) != h.get("rev"):
                        root, ext = os.path.splitext(path)
                        path, out["conflict"] = root + " (from phone)" + ext, True
                    with open(self.home + ".part", "wb") as f: f.write(part)
                    os.replace(self.home + ".part", real(path))
                    out["item"] = item(path)
                elif t == "mkdir": os.mkdir(real(path + "/" + h["name"])); out["item"] = item(path + "/" + h["name"])
                elif t == "move":
                    to = h.get("to", os.path.dirname(path)) + "/" + h.get("name", os.path.basename(path))
                    os.rename(real(path), real(to)); out["item"] = item(to)
                elif t == "trash": item(path); os.rename(real(path), self.home + ".trash")
                w.send(dict(out, t="ok"), payload)
            except (PermissionError, FileNotFoundError) as e:
                w.send({"t": "error", "code": e.args[0] if len(e.args) == 1 else "gone", "error": f"Test Mac says {e}"})

    def _tunnel(self, w, client):
        def to_phone():
            try:
                while data := client.recv(256 * 1024): w.send({"t": "data"}, data)
            except OSError: pass
            try: w.sock.shutdown(socket.SHUT_RDWR)
            except OSError: pass
        threading.Thread(target=to_phone, daemon=True).start()
        try:
            while True: client.sendall(w.recv()[1])
        finally: client.close()

    def _session(self, w, m):
        if self.away: return
        key = self.phones.get(m["id"])
        if not key: return w.write_plain({"t": "error", "code": "unknown-phone"})
        n_m = os.urandom(16)
        w.write_plain({"t": "hello-ok", "n": b64(n_m)})
        w.secure(key, unb64(m["n"]), n_m)
        w.send({"t": "ready", "name": "Test Mac"})
        ready = w.recv()[0]
        assert ready["t"] == "ready"
        if ready.get("tunnel") == "phone-screen": return self._show_screen(w)
        if ready.get("tunnel") == "mac-screen": return self._send_screen(w)
        if ready.get("tunnel") == "files": return self._files(w)
        if ready.get("tunnel", "").startswith("dex-"): return self._carry_dex(w, self.waiting.pop(ready["tunnel"]))
        if "tunnel" in ready: return self._tunnel(w, self.waiting.pop(ready["tunnel"]))
        self.live, incoming = w, {}
        self.connects += 1
        self.way = ready.get("way")
        print("phone connected", flush=True)
        while True:
            h, p = w.recv()
            t = h["t"]
            if t == "ping": w.send({"t": "pong"}); continue
            if t == "mac-lock": w.send(dict(ABOUT, files=self.may, locked=True))
            if t == "mac-ask": w.send(dict(ABOUT, files=self.may, notes=self.notes)); continue
            if t == "mac-notes-set":
                self.notes = "on" if h["on"] else "off"
                w.send(dict(ABOUT, files=self.may, notes=self.notes))
            if t in ("mac-apps-ask", "mac-apps-set"):
                for app in self.apps:
                    if t == "mac-apps-set" and h.get("id", app) == app: self.apps[app] = h["on"]
                names = {"com.apple.MobileSMS": "Messages", "com.apple.mail": "Mail"}
                w.send({"t": "mac-apps", "apps": [{"id": a, "name": names[a], "on": on} for a, on in self.apps.items()]})
            if t == "file-begin": incoming[h["id"]] = (h, bytearray())
            elif t == "file-data":
                begin, data = incoming[h["id"]]
                data.extend(p)
                if begin.get("ack"): w.send({"t": "file-got", "id": h["id"], "got": len(data)})
                time.sleep(self.slow); continue
            elif t == "file-got": continue
            elif t == "file-end":
                begin, data = incoming.pop(h["id"])
                if len(data) == begin["size"]:
                    open(os.path.join(self.folder, os.path.basename(begin["name"])), "wb").write(data)
                    self.files.append(begin["name"])
                    w.send({"t": "file-ok", "id": h["id"]})
                else: w.send({"t": "file-error", "id": h["id"], "error": "The file arrived incomplete"})
            self.messages.append(dict(h, payload=p.decode() if t == "cal-answer" else len(p)))
            print(h, len(p), flush=True)


if __name__ == "__main__":
    a = argparse.ArgumentParser()
    a.add_argument("folder")
    a.add_argument("--port", type=int, default=8768)
    a.add_argument("--control", type=int, default=8769)
    a.add_argument("--phone")
    a = a.parse_args()
    mac = LinkMac(a.folder, a.port, a.control)
    if a.phone:
        phone, key = a.phone.split(":")
        mac.phones[phone] = unb64(key)
    mac.control.serve_forever()
