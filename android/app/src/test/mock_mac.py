# Mirrors mac/Sources/PhotoSyncMac/SyncService.swift + HTTPServer.swift wire behaviour.
import socket, json, threading, urllib.parse, os, sys
CODE="123456"; devices={}; ids={}; settings={}; entries={}; out=sys.argv[1]; os.makedirs(out,exist_ok=True)
def resp(c,status,obj):
    b=json.dumps(obj).encode()
    c.sendall(f"HTTP/1.1 {status} X\r\nContent-Type: application/json\r\nContent-Length: {len(b)}\r\nConnection: close\r\n\r\n".encode()+b); c.close()
def handle(c):
    buf=b""
    while b"\r\n\r\n" not in buf:
        d=c.recv(65536)
        if not d: c.close(); return
        buf+=d
    head,rest=buf.split(b"\r\n\r\n",1); lines=head.decode().split("\r\n")
    m,p=lines[0].split(" ")[:2]; p=p.split("?")[0]
    h={l.split(":",1)[0].strip().lower():l.split(":",1)[1].strip() for l in lines[1:] if ":" in l}
    if "chunked" in h.get("transfer-encoding",""): return resp(c,411,{"error":"chunked"})
    n=int(h.get("content-length","0")); body=rest
    tok=h.get("x-photosync-token")
    if p not in ("/ping","/pair") and tok not in devices: return resp(c,401,{"error":"not paired"})
    while len(body)<n:
        d=c.recv(1<<20)
        if not d: c.close(); return
        body+=d
    body=body[:n]
    if p=="/ping": return resp(c,200,{"app":"PhotoSync","name":"Test Mac","version":1})
    if p=="/pair":
        j=json.loads(body)
        if j["code"]!=CODE: return resp(c,403,{"error":"Wrong pairing code"})
        t="tok"+str(len(ids)); dev="dev"+str(len(ids)); prev=[{"id":ids[k],"name":devices[k],"pairedAt":1,"hasSettings":ids[k] in settings} for k in devices]
        devices[t]=j["deviceName"]; ids[t]=dev; return resp(c,200,{"token":t,"name":"Test Mac","previous":prev})
    if p=="/settings":
        settings[ids[tok]]=json.loads(body); return resp(c,200,{"ok":True})
    if p=="/restore":
        old=json.loads(body)["fromDeviceId"]; ot=[k for k in devices if ids[k]==old]
        if not ot: return resp(c,404,{"error":"nope"})
        ot=ot[0]; del devices[ot]; ids[tok]=old   # new token now owns old record + history
        for (tk,k),v in list(entries.items()):
            if tk==ot: entries[(tok,k)]=v
        return resp(c,200,{"name":"Test Mac","settings":settings.get(old,{})})
    if p=="/check":
        ks=json.loads(body)["keys"]; return resp(c,200,{"missing":[k for k in ks if (tok,k) not in entries]})
    if p=="/upload":
        k=urllib.parse.unquote(h["x-key"]); fn=urllib.parse.unquote(h["x-filename"])
        open(os.path.join(out,fn),"wb").write(body); entries[(tok,k)]=(fn,h.get("x-mime"),h.get("x-date-taken"))
        print("UPLOAD",k,fn,len(body),h.get("x-mime"),h.get("x-date-taken"),flush=True)
        return resp(c,200,{"ok":True})
    resp(c,404,{"error":"nf"})
s=socket.socket(); s.setsockopt(socket.SOL_SOCKET,socket.SO_REUSEADDR,1); s.bind(("127.0.0.1",8765)); s.listen()
while True:
    c,_=s.accept(); threading.Thread(target=handle,args=(c,),daemon=True).start()
