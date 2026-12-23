#!/usr/bin/env python3
"""The cable's protocol in Python (CableMux.swift, CableMux.kt), for tests: either end of it, over a socket.

    cable_peer.py mac <port on this computer> photos=8765 link=8768 [--token <token>] [--rate <MB/s>]
        a stand-in Mac that waits for a phone there, or with "adb" instead of a port, connects to the app
        through adb like the real one. Commands on standard input: "out" pulls the cable, "in" plugs it in.
"""
import base64, hashlib, hmac, json, os, socket, struct, subprocess, sys, threading, time, uuid

HELLO, PING, PONG, OPEN, DATA, CREDIT, END, RESET, PAD, AGAIN = range(10)
MAGIC, LARGEST, WINDOW = b"DroidDrop cable\n", 16384, 512 * 1024


def b64(b): return base64.b64encode(b).decode()
def token_hash(token): return b64(hashlib.sha256(b"droiddrop-cable-token " + token.encode()).digest())
def proof(token, session): return b64(hmac.new(token.encode(), b"droiddrop-cable-mac " + session.encode(), "sha256").digest())


class Cable:
    """`ports` makes it a Mac: names and where they lead. Without, it's a phone."""
    def __init__(self, sock, ports=None, tokens=(), **greeting):
        self.sock, self.ports, self.tokens, self.greeting = sock, ports, tokens, greeting
        self.lock, self.changed = threading.RLock(), threading.Condition()
        self.streams, self.next, self.session, self.up, self.hello, self.dead = {}, 1, None, threading.Event(), None, False
        self.sent = 0
        threading.Thread(target=self._read, daemon=True).start()
        if ports is None: self.start_over()

    def start_over(self):
        self.up.clear(); self._close_all()
        self.session = str(uuid.uuid4())
        self.say(HELLO, 0, MAGIC + json.dumps({"v": 1, "session": self.session, **self.greeting}).encode())

    def raw(self, b):
        with self.lock:
            self.sent += len(b)
            try: self.sock.sendall(b)
            except OSError: pass

    def say(self, kind, stream=0, payload=b""):
        b = struct.pack(">BIH", kind, stream, len(payload)) + payload
        if len(b) % 512 == 0 and len(b) != LARGEST: b += struct.pack(">BIH", PAD, 0, 0)
        self.raw(b)

    def _read(self):
        f = self.sock.makefile("rb")
        try:
            while True:
                head = f.read(7)
                if len(head) < 7: break
                kind, stream, n = struct.unpack(">BIH", head)
                self._handle(kind, stream, f.read(n))
        except (OSError, ValueError): pass
        self.dead = True; self.up.clear(); self._close_all()

    def _close_all(self):
        with self.changed:
            for s in list(self.streams.values()): s["sock"].close()
            self.streams = {}; self.changed.notify_all()

    def _handle(self, kind, sid, payload):
        if kind == HELLO:
            m = json.loads(payload[len(MAGIC):])
            if self.ports is None:
                if m["session"] == self.session: self.hello = m; self.up.set()
                return
            self._close_all()
            self.hello, self.session = m, m["session"]
            answer = {"v": 1, "session": self.session, **self.greeting}
            for t in self.tokens:
                if token_hash(t) == m.get("paired"): answer["proof"] = proof(t, self.session)
            self.say(HELLO, 0, MAGIC + json.dumps(answer).encode()); self.up.set()
        elif kind == PING: self.say(PONG)
        elif kind == AGAIN: self.start_over()
        elif kind == OPEN:
            try: s = socket.create_connection(("127.0.0.1", self.ports[payload.decode()]), 5)
            except (OSError, KeyError): return self.say(RESET, sid)
            s.settimeout(None); s.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
            self._begin(sid, s)
        else:
            s = self.streams.get(sid)
            if not s: return
            if kind == DATA: s["in"].append(payload); s["ready"].release()
            elif kind == END: s["in"].append(None); s["ready"].release()
            elif kind == CREDIT:
                with self.changed: s["credit"] += struct.unpack(">I", payload)[0]; self.changed.notify_all()
            elif kind == RESET: self._drop(sid, tell=False)

    def _begin(self, sid, sock, name=None):
        s = {"sock": sock, "in": [], "ready": threading.Semaphore(0), "credit": WINDOW, "ends": 0}
        self.streams[sid] = s
        # Only now: a refusal can be back before the next line.
        if name is not None: self.say(OPEN, sid, name.encode())
        threading.Thread(target=self._out, args=(sid, s), daemon=True).start()
        threading.Thread(target=self._in, args=(sid, s), daemon=True).start()

    def open(self, name):
        """A phone's connection to a part of the Mac: the socket to talk to."""
        assert self.up.wait(10), "the Mac didn't answer"
        mine, theirs = socket.socketpair()
        sid, self.next = self.next, self.next + 1
        self._begin(sid, theirs, name)
        return mine

    def forward(self, name):
        """A port on this computer that leads to a part of the Mac."""
        srv = socket.create_server(("127.0.0.1", 0))
        def serve():
            while True:
                visitor, _ = srv.accept()
                sid, self.next = self.next, self.next + 1
                self._begin(sid, visitor, name)
        threading.Thread(target=serve, daemon=True).start()
        return srv.getsockname()[1]

    def _out(self, sid, s):
        try:
            while True:
                data = s["sock"].recv(LARGEST - 7)
                if not data: break
                while data:
                    with self.changed:
                        while s["credit"] <= 0:
                            if self.streams.get(sid) is not s: return
                            self.changed.wait(1)
                        n = min(len(data), s["credit"]); s["credit"] -= n
                    self.say(DATA, sid, data[:n]); data = data[n:]
        except OSError: return self._drop(sid)
        if self.streams.get(sid) is s: self.say(END, sid); self._ended(sid, s)

    def _in(self, sid, s):
        taken = 0
        while True:
            s["ready"].acquire()
            data = s["in"].pop(0)
            try:
                if data is None: s["sock"].shutdown(socket.SHUT_WR); return self._ended(sid, s)
                s["sock"].sendall(data)
            except OSError: return self._drop(sid)
            taken += len(data)
            if taken >= WINDOW // 4: self.say(CREDIT, sid, struct.pack(">I", taken)); taken = 0

    def _ended(self, sid, s):
        with self.changed: s["ends"] += 1; done = s["ends"] == 2
        if done and self.streams.pop(sid, None): s["sock"].close()

    def _drop(self, sid, tell=True):
        s = self.streams.pop(sid, None)
        if s:
            try: s["sock"].shutdown(socket.SHUT_RDWR)
            except OSError: pass
            s["sock"].close()
            if tell: self.say(RESET, sid)

    def pull(self):
        try: self.sock.shutdown(socket.SHUT_RDWR)
        except OSError: pass
        self.sock.close()


def through_adb():
    """Connects to the app like the Mac does: straight through adb's server."""
    s = socket.create_connection(("127.0.0.1", 5037), 5)
    for request in ("host:transport-any", "localabstract:com.photosync.android.cable"):
        s.sendall(b"%04x" % len(request) + request.encode())
        answer = s.recv(4, socket.MSG_WAITALL)
        if answer != b"OKAY": s.close(); raise ConnectionError(request)
    s.settimeout(None)
    return s


if __name__ == "__main__":
    where, rest = sys.argv[2], sys.argv[3:]
    ports, token = {}, None
    while rest:
        a = rest.pop(0)
        if a == "--token": token = rest.pop(0)
        else: ports[a.split("=")[0]] = int(a.split("=")[1])
    server = None if where == "adb" else socket.create_server(("127.0.0.1", int(where)))
    if server: print("PORT", server.getsockname()[1], flush=True)
    wanted, cable = True, None

    def keep():
        global cable
        while True:
            if wanted and (cable is None or cable.dead):
                try: cable = Cable(server.accept()[0] if server else through_adb(), ports, [token] if token else [], name="Test Mac")
                except OSError: pass
            time.sleep(0.5)
    threading.Thread(target=keep, daemon=True).start()
    for line in sys.stdin:
        wanted = line.strip() == "in"
        if not wanted and cable: cable.pull()
