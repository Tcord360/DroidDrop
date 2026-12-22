#!/usr/bin/env python3
"""Stand-in for the Mac's end of Phone and Mac (LinkServer.swift), for the emulator test.

    link_mac.py <folder for received files> [--port 8768] [--control 8769]

The control port answers GET with everything the phone said. POST /send sends the JSON in the body
as a message, POST /file?<name> sends the body as a file, POST /drop loses the connection.
Port 8770 is the phone's storage: WebDAV, passed on to the phone like LinkServer does.
"""
import argparse, http.server, json, os, socket, sys, threading, time, urllib.parse, uuid

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from clip_peer import Mac, b64, unb64, video


BASE = "/dropdroid-0123456789abcdef/Test Phone"


ABOUT = {"t": "mac", "model": "MacBook Air (13-inch, M3, 2024)", "chip": "Apple M3", "system": "macOS 27.3",
         "memory": 16 << 30, "disk": 494_384_795_648, "free": 212_700_000_000,
         "screens": [{"name": "Built-in Retina Display", "builtin": True, "inches": 13.6, "width": 2560, "height": 1664},
                     {"name": "Studio Display", "builtin": False, "inches": 27, "width": 5120, "height": 2880}]}


class LinkMac(Mac):
    def __init__(self, folder, port, control):
        self.folder, self.messages, self.files, self.screen = folder, [], [], None
        os.makedirs(folder, exist_ok=True)
        super().__init__(port, control)
        self.control.server_close()
        mac = self
        self.waiting, self.seen = {}, 0
        threading.Thread(target=self._storage, args=(socket.create_server(("127.0.0.1", 8770)),), daemon=True).start()

        class Control(http.server.BaseHTTPRequestHandler):
            def do_GET(self):
                self._reply({"code": mac.code, "online": mac.live is not None, "messages": mac.messages, "files": mac.files, "screen": mac.screen, "seen": mac.seen})

            def do_POST(self):
                body = self.rfile.read(int(self.headers.get("Content-Length", 0)))
                path, _, query = self.path.partition("?")
                if not mac.live: return self._reply({"ok": False})
                if path == "/drop": mac.live.sock.shutdown(socket.SHUT_RDWR)
                elif path == "/send": mac.live.send(json.loads(body))
                elif path == "/file":
                    fid = str(uuid.uuid4())
                    mac.live.send({"t": "file-begin", "id": fid, "name": urllib.parse.unquote(query), "size": len(body)})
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
        if "tunnel" in ready: return self._tunnel(w, self.waiting.pop(ready["tunnel"]))
        self.live, incoming = w, {}
        print("phone connected", flush=True)
        while True:
            h, p = w.recv()
            t = h["t"]
            if t == "ping": w.send({"t": "pong"}); continue
            if t == "mac-ask": w.send(ABOUT); continue
            if t == "file-begin": incoming[h["id"]] = (h, bytearray())
            elif t == "file-data": incoming[h["id"]][1].extend(p); continue
            elif t == "file-end":
                begin, data = incoming.pop(h["id"])
                assert len(data) == begin["size"], "incomplete file"
                open(os.path.join(self.folder, os.path.basename(begin["name"])), "wb").write(data)
                self.files.append(begin["name"])
                w.send({"t": "file-ok", "id": h["id"]})
            self.messages.append(dict(h, payload=len(p)))
            print(h, len(p), flush=True)


if __name__ == "__main__":
    a = argparse.ArgumentParser()
    a.add_argument("folder")
    a.add_argument("--port", type=int, default=8768)
    a.add_argument("--control", type=int, default=8769)
    a = a.parse_args()
    LinkMac(a.folder, a.port, a.control).control.serve_forever()
