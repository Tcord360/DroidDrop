#!/usr/bin/env python3
"""Connections that go on when the way there changes (SteadyServer.swift, Steady.kt) in Python, for tests: either end.

    steady_peer.py mac <port on this computer, 0 for any> echo=8765 [--phone <id>:<key in base64>]
        a stand-in Mac. Prints "PORT <port>". Commands on standard input: "drop" breaks off every way there,
        "off" also refuses new ones until "on".
"""
import base64, hmac, json, socket, struct, sys, threading, time, uuid

DATA, ACK, END, RESET, PING, PONG = range(6)
LIMIT = 1024 * 1024


def proof(key, words): return base64.b64encode(hmac.new(key, b"droiddrop-steady " + words.encode(), "sha256").digest()).decode()


def exactly(s, n):
    out = bytearray()
    while len(out) < n:
        part = s.recv(n - len(out))
        if not part: raise ConnectionError("closed")
        out += part
    return bytes(out)


def frame(o): b = json.dumps(o).encode(); return struct.pack(">I", len(b)) + b
def read_json(s): return json.loads(exactly(s, struct.unpack(">I", exactly(s, 4))[0]))


def shut(s):
    try: s.shutdown(socket.SHUT_RDWR)
    except OSError: pass
    s.close()


class Stream:
    """One connection. `local` is the app's end; `pipe` the way to the other side, for now."""
    def __init__(self, local):
        self.local, self.pipe, self.tries, self.began = local, None, 0, False
        self.lock, self.writing, self.changed = threading.RLock(), threading.RLock(), threading.Condition()
        self.kept, self.kept_from, self.written, self.said_end = [], 0, 0, False
        self.received, self.delivered, self.heard_end, self.closed = 0, 0, False, False
        self.incoming, self.ready = [], threading.Semaphore(0)

    def begin(self):
        if self.began: return
        self.began = True
        for f in (self._from_app, self._to_app): threading.Thread(target=f, daemon=True).start()

    def confirmed(self, count):
        with self.changed:
            while self.kept and self.kept_from + max(1, len(self.kept[0])) <= count: self.kept_from += max(1, len(self.kept.pop(0)))
            self.changed.notify_all()

    def use(self, pipe, got):
        """Goes on over this one, from where the other side is."""
        with self.writing:
            old, self.pipe = self.pipe, pipe
            if old: shut(old)
            self.confirmed(got)
            skip = got - self.kept_from
            for piece in list(self.kept):
                self.send(DATA if piece else END, piece[skip:]); skip = 0

    def send(self, kind, payload=b""):
        with self.writing:
            pipe = self.pipe
            if not pipe: return
            try: pipe.sendall(struct.pack(">BI", kind, len(payload)) + payload)
            except OSError: shut(pipe)

    def listen(self, pipe):
        """Until this way breaks off."""
        try:
            while True:
                kind, n = struct.unpack(">BI", exactly(pipe, 5))
                payload = exactly(pipe, n)
                if self.pipe is not pipe: return
                if kind in (DATA, END): self.received += max(1, n); self.incoming.append(payload); self.ready.release()
                elif kind == ACK: self.confirmed(struct.unpack(">Q", payload)[0]); self._done()
                elif kind == RESET: return self.close(False)
                elif kind == PING: self.send(PONG)
        except (OSError, ValueError): pass
        finally: shut(pipe)

    def _from_app(self):
        try:
            while True:
                with self.changed:
                    while self.written - self.kept_from >= LIMIT and not self.closed: self.changed.wait(1)
                piece = self.local.recv(65536)
                with self.writing:
                    with self.changed: self.kept.append(piece); self.written += max(1, len(piece)); self.said_end = not piece
                    self.send(DATA if piece else END, piece)
                if not piece: return
        except OSError: self.close()

    def _to_app(self):
        told = 0
        while True:
            self.ready.acquire()
            if self.closed: return
            piece = self.incoming.pop(0)
            try: self.local.sendall(piece) if piece else self.local.shutdown(socket.SHUT_WR)
            except OSError: return self.close()
            self.delivered += max(1, len(piece))
            if not self.incoming or self.delivered - told > 32768: told = self.delivered; self.send(ACK, struct.pack(">Q", self.delivered))
            if not piece: self.heard_end = True; return self._done()

    def _done(self):
        if self.said_end and self.heard_end and not self.kept: self.close(False)

    def close(self, tell=True):
        with self.changed:
            if self.closed: return
            self.closed = True; self.changed.notify_all()
        if tell: self.send(RESET)
        self.ready.release()
        shut(self.local)
        if self.pipe: shut(self.pipe)


class SteadyMac:
    """`ports`: names and where they lead. `key(phone's id)` gives the paired key or None."""
    def __init__(self, ports, key, port=8768):
        self.ports, self.key, self.port, self.streams, self.ways = ports, key, port, {}, 0

    def attach(self, sock, m):
        """The first message on `sock` was `m`, with t = steady. Returns when this way breaks off."""
        key, sid, n, got = self.key(m["id"]), m["s"], m["n"], m["got"]
        if not key: sock.sendall(frame({"t": "error", "code": "unknown-phone"})); return shut(sock)
        if m["proof"] != proof(key, f"phone {m['id']} {sid} {m['name']} {n} {got}"): return shut(sock)
        s = self.streams.get(sid)
        if s and s.closed: s = None
        if s and n <= s.tries: return shut(sock)
        if not s and n == 1:
            try: s = Stream(socket.create_connection(("127.0.0.1", self.ports[m["name"]]), 5))
            except (OSError, KeyError): pass
            else: s.local.settimeout(None); s.local.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1); self.streams[sid] = s
        if s:
            s.tries = n
            if s.pipe: shut(s.pipe)
            time.sleep(0.02)  # what the old way still brought is counted by then
        theirs, gone = (s.received if s else 0), s is None
        sock.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
        sock.settimeout(None)
        sock.sendall(frame({"t": "steady", "got": theirs, "gone": gone, "port": self.port, "hosts": [],
                            "proof": proof(key, f"mac {sid} {n} {theirs} {'true' if gone else 'false'}")}))
        if gone: return shut(sock)
        self.ways += 1
        s.use(sock, got); s.begin(); s.listen(sock)

    def drop(self):
        for s in list(self.streams.values()):
            if s.pipe: shut(s.pipe)


class SteadyPhone:
    """`way()` gives a connected socket to the Mac. Change it and call `switch` to go on over another."""
    def __init__(self, phone, key, way):
        self.phone, self.key, self.way, self.streams = phone, key, way, []

    def attach(self, sid, name, n, got, key=None):
        sock = self.way()
        sock.settimeout(10)
        sock.sendall(frame({"t": "steady", "v": 1, "id": self.phone, "s": sid, "name": name, "n": n, "got": got,
                            "proof": proof(key or self.key, f"phone {self.phone} {sid} {name} {n} {got}")}))
        m = read_json(sock)
        assert m["proof"] == proof(self.key, f"mac {sid} {n} {m['got']} {'true' if m['gone'] else 'false'}"), "not the paired Mac"
        sock.settimeout(None)
        return sock, m

    def open(self, name):
        """The socket to talk to that part of the Mac."""
        mine, theirs = socket.socketpair()
        s, sid = Stream(theirs), str(uuid.uuid4())
        self.streams.append(s)
        def carry():
            lost = time.time()
            while not s.closed and time.time() - lost < 15:
                s.tries += 1
                try: sock, m = self.attach(sid, name, s.tries, s.received)
                except (OSError, AssertionError, ValueError): time.sleep(0.2); continue
                if m["gone"]: break
                s.use(sock, m["got"]); s.begin(); s.listen(sock)
                lost = time.time()
            s.close()
        threading.Thread(target=carry, daemon=True).start()
        return mine

    def forward(self, name):
        srv = socket.create_server(("127.0.0.1", 0))
        def copy(a, b):
            try:
                while data := a.recv(65536): b.sendall(data)
                b.shutdown(socket.SHUT_WR)
            except OSError: shut(a); shut(b)
        def serve():
            while True:
                visitor, _ = srv.accept()
                mac = self.open(name)
                for pair in ((visitor, mac), (mac, visitor)): threading.Thread(target=copy, args=pair, daemon=True).start()
        threading.Thread(target=serve, daemon=True).start()
        return srv.getsockname()[1]

    def switch(self):
        for s in self.streams:
            if s.pipe and not s.closed: shut(s.pipe)


if __name__ == "__main__":
    port, rest, ports, phones = int(sys.argv[2]), sys.argv[3:], {}, {}
    while rest:
        a = rest.pop(0)
        if a == "--phone": phone, key = rest.pop(0).split(":"); phones[phone] = base64.b64decode(key)
        else: ports[a.split("=")[0]] = int(a.split("=")[1])
    srv, on = socket.create_server(("127.0.0.1", port)), True
    mac = SteadyMac(ports, phones.get)
    print("PORT", srv.getsockname()[1], flush=True)
    def visit(c):
        try: mac.attach(c, read_json(c))
        except (OSError, ValueError, KeyError): shut(c)
    def serve():
        while True:
            c, _ = srv.accept()
            if on: threading.Thread(target=visit, args=(c,), daemon=True).start()
            else: shut(c)
    threading.Thread(target=serve, daemon=True).start()
    for line in sys.stdin:
        on = line.strip() != "off"
        if line.strip() in ("off", "drop"): mac.drop()
