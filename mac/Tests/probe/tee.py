import socket, threading, time
T=time.time()
def pump(a, b, log):
    try:
        while d := a.recv(65536):
            print(f"{time.time()-T:.1f}", ">" if log else "<", d[:1500].decode("utf8", "replace").replace("\r\n", " | "), flush=True)
            b.sendall(d)
    except OSError: pass
    for s in (a, b):
        try: s.shutdown(2)
        except OSError: pass
srv = socket.create_server(("127.0.0.1", 8998))
while True:
    c, _ = srv.accept(); u = socket.create_connection(("127.0.0.1", 8999))
    threading.Thread(target=pump, args=(c, u, True), daemon=True).start()
    threading.Thread(target=pump, args=(u, c, False), daemon=True).start()
