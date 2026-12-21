#!/usr/bin/env python3
"""Stand-in for the Mac's end of Phone and Mac (LinkServer.swift), for the emulator test.

    link_mac.py <folder for received files> [--port 8768] [--control 8769]

The control port answers GET with everything the phone said. POST /send sends the JSON in the body
as a message, POST /file?<name> sends the body as a file, POST /drop loses the connection.
"""
import argparse, http.server, json, os, socket, sys, threading, time, urllib.parse, uuid

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from clip_peer import Mac, b64, unb64


class LinkMac(Mac):
    def __init__(self, folder, port, control):
        self.folder, self.messages, self.files = folder, [], []
        os.makedirs(folder, exist_ok=True)
        super().__init__(port, control)
        self.control.server_close()
        mac = self

        class Control(http.server.BaseHTTPRequestHandler):
            def do_GET(self):
                self._reply({"code": mac.code, "online": mac.live is not None, "messages": mac.messages, "files": mac.files})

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

    def _session(self, w, m):
        key = self.phones.get(m["id"])
        if not key: return w.write_plain({"t": "error", "code": "unknown-phone"})
        n_m = os.urandom(16)
        w.write_plain({"t": "hello-ok", "n": b64(n_m)})
        w.secure(key, unb64(m["n"]), n_m)
        w.send({"t": "ready", "name": "Test Mac"})
        assert w.recv()[0]["t"] == "ready"
        self.live, incoming = w, {}
        print("phone connected", flush=True)
        while True:
            h, p = w.recv()
            t = h["t"]
            if t == "ping": w.send({"t": "pong"}); continue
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
