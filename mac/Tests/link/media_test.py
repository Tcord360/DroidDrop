#!/usr/bin/env python3
"""Media both ways: a stand-in phone, the real Mac code, a stand-in music app, and macOS's own Now Playing in between.

    media_test.py <folder with the test programs> <empty folder>
"""
import json, os, re, subprocess, sys, time

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "../../..")
sys.path.insert(0, os.path.join(ROOT, "android/app/src/test"))
from clip_peer import Phone

programs, folder = os.path.abspath(sys.argv[1]), os.path.abspath(sys.argv[2])
os.makedirs(folder, exist_ok=True)
log = open(os.path.join(folder, "mac.log"), "w+")
mac = subprocess.Popen([programs + "/linktest", folder], stdin=subprocess.PIPE, stdout=log, stderr=subprocess.STDOUT, text=True)
heard_by_player = os.path.join(folder, "player.log")
open(heard_by_player, "w").close()
adapter = ["/usr/bin/perl", programs + "/mediaremote-adapter.pl", programs + "/MediaRemoteAdapter.framework"]
player = None


def output(): return open(log.name).read()
def tell(line): mac.stdin.write(line + "\n"); mac.stdin.flush()
def player_log(): return open(heard_by_player).read().split()
def system():
    r = subprocess.run(adapter + ["get", "--no-artwork"], capture_output=True, text=True, timeout=20)
    if r.stderr: print("    adapter:", r.stderr.strip())
    return json.loads(r.stdout or "null") or {}
def media():
    tell("media"); time.sleep(0.3)
    lines = [l for l in output().splitlines() if l.startswith("MEDIA")]
    return lines[-1] if lines else ""
def fail(what): raise SystemExit(f"FAILED: {what}\n--- this Mac ---\n{media()}\n{system()}\nplayer: {player_log()}\n--- Mac log ---\n{output()[-5000:]}")
def wait(what, check, seconds=20):
    end = time.time() + seconds
    while time.time() < end:
        r = check()
        if r: return r
        time.sleep(0.3)
    fail("waiting for " + what)
def expect(w, kind, check=lambda h: True, seconds=20):
    w.sock.settimeout(seconds)
    seen = []
    try:
        while True:
            h, p = w.recv()
            if h["t"] == kind:
                if check(h): return h, p
                seen.append(h)
    except OSError: fail(f"no {kind}; only {seen}")
def quiet(w, seconds=3):
    """Everything about media that comes in for a while."""
    seen, end = [], time.time() + seconds
    while time.time() < end:
        w.sock.settimeout(max(0.05, end - time.time()))
        try: h, _ = w.recv()
        except OSError: break
        if h["t"].startswith("media"): seen.append(h)
    return seen


try:
    port = int(wait("the port", lambda: (tell("state"), time.sleep(0.3), re.search(r"port=([1-9]\d*)", output()))[2]).group(1))
    phone = Phone(port=port, name="Test Phone")
    tell(f"invite {phone.id}"); time.sleep(0.5)
    phone.pair()
    w = phone.connect()
    if not expect(w, "media-ask")[0]["on"]: fail("the Mac should ask for the phone's media")

    # ---- The Mac's media on the phone ----
    w.send({"t": "media-ask", "on": True})
    if expect(w, "media")[0]["on"]: fail("nothing plays yet")
    player = subprocess.Popen([programs + "/Player.app/Contents/MacOS/Player", heard_by_player])
    h, p = expect(w, "media", lambda h: h["on"])
    if not p: h, p = expect(w, "media", lambda h: h.get("art"))
    # macOS may first report the player as paused, just before it says that it plays.
    if not h["playing"]: h = expect(w, "media", lambda h: h["on"] and h["playing"])[0]
    print("    ", h, len(p))
    print("     macOS:", json.dumps(system())[:3000])
    if (h["title"], h["artist"], h["playing"], h["dur"], h["pkg"]) != ("Song 1", "Test Band", True, 200_000, "test.droiddrop.player"): fail(f"wrong song: {h}")
    if not 29_000 <= h["pos"] <= 50_000: fail(f"wrong position: {h['pos']}")
    if p[:3] != b"\xff\xd8\xff" or len(p) > 100_000: fail(f"no small picture: {len(p)}")
    if set(h["can"]) != {"play", "pause", "next", "previous", "seek"}: fail(f"can {h['can']}")
    print("ok  what plays on the Mac goes to the phone, with its picture")

    def do(command, **m): w.send(dict(m, t="media-do", do=command))
    do("pause")
    h, p = expect(w, "media", lambda h: not h["playing"])
    if p: fail("the same picture twice")
    do("play"); expect(w, "media", lambda h: h["playing"])
    do("next"); expect(w, "media", lambda h: h["title"] == "Song 2")
    do("previous"); expect(w, "media", lambda h: h["title"] == "Song 1")
    do("seek", pos=120_000); expect(w, "media", lambda h: 119_000 <= h["pos"] <= 130_000)
    if player_log()[1:] != ["pause", "play", "next", "previous", "seek"]: fail("the player did something else")
    print("ok  the phone controls it")
    quiet(w)
    if len(quiet(w, 5)): fail("the Mac keeps talking while nothing changes")

    # ---- The phone's media on the Mac ----
    picture = open(os.path.join(ROOT, "mac/Tests/link/cover.jpg"), "rb").read()
    song = {"t": "media", "on": True, "title": "Phone song", "artist": "Phone band", "app": "Music", "pkg": "org.example", "playing": True, "pos": 10_000,
            "dur": 180_000, "rate": 1, "can": ["play", "pause", "next", "previous", "seek"], "art": "a1"}
    w.send(song, picture)
    wait("the phone's song", lambda: re.search(r"phone=Phone song/playing/1\d/[1-9]", media()))
    if system().get("title") != "Song 1": fail("the Mac's own player should keep Now Playing while it plays")
    seen = quiet(w)
    if any(m.get("title") == "Phone song" for m in seen): fail(f"the phone's own song came back: {seen}")
    do("pause"); expect(w, "media", lambda h: not h["playing"])
    wait("the phone's song in macOS's Now Playing", lambda: system().get("title") == "Phone song")
    print("     macOS:", json.dumps(system())[:600])
    seen = quiet(w)
    if any(m.get("title") == "Phone song" for m in seen): fail(f"the phone's own song came back: {seen}")
    if not re.search(r"mac=Song 1/paused", media()): fail("the Mac's own song should stay on the phone, paused")
    print("ok  the phone's media is macOS's Now Playing once the Mac's own is paused, and never goes back to the phone")

    subprocess.run(adapter + ["send", "1"], check=True)  # like the media key, or Control Center
    if expect(w, "media-do")[0]["do"] != "pause": fail("a media key should pause the phone")
    w.send(dict(song, playing=False))
    # A person sees the pause before clicking again. On macOS 27 a click within those milliseconds once got lost.
    wait("macOS to show the pause", lambda: system().get("playing") is False)
    subprocess.run(adapter + ["send", "4"], check=True)
    if expect(w, "media-do")[0]["do"] != "next": fail("next")
    tell("media-tell play")
    if expect(w, "media-do")[0]["do"] != "play": fail("the button in the menu")
    print("ok  the Mac's media keys and buttons control the phone")

    # The Mac's player, although the phone's media is in front.
    w.send(song); time.sleep(1); before = len(player_log())
    do("play")
    expect(w, "media", lambda h: h.get("title") == "Song 1" and h["playing"])
    if player_log()[before:] != ["play"]: fail("the Mac's own player should start")
    if any(m["t"] == "media-do" for m in quiet(w)): fail("a button for the Mac's player came back to the phone")
    if system().get("title") != "Song 1": fail("the Mac's own player should have Now Playing again")
    print("ok  a button for the Mac's player never ends up at the phone's")

    def title(): return system().get("title")
    def stays(what, seconds=5):
        time.sleep(seconds)
        if title() != "Song 1": fail(what)
    do("pause"); wait("the phone's song in macOS's own player", lambda: title() == "Phone song")
    tell("media-system off"); wait("it to go with the switch", lambda: title() != "Phone song")
    tell("media-system on"); wait("it to come back", lambda: title() == "Phone song")
    w.send(dict(song, playing=False)); time.sleep(1)
    do("play"); wait("the Mac's own song", lambda: title() == "Song 1" and "mac=Song 1/playing" in media())
    do("pause"); wait("its pause", lambda: "mac=Song 1/paused" in media())
    stays("the phone's older song shouldn't take the place of the Mac's when that pauses")
    print("ok  macOS's own player shows whichever played last, and goes with the switch")

    do("play"); wait("the Mac's own song", lambda: "mac=Song 1/playing" in media())
    w.send(dict(song, title="Song 1", app="Spotify"))
    wait("the phone's copy to be left out", lambda: "phone=-" in media())
    do("pause"); wait("its pause", lambda: "mac=Song 1/paused" in media())
    w.send(dict(song, title="Song 1", app="Spotify", playing=False))
    stays("the phone's copy took the place of the Mac's own")
    if "phone=-" not in media(): fail("the Mac's own song shows as the phone's")
    w.send({"t": "media", "on": False})
    print("ok  the Mac's own song isn't shown as the phone's when the phone repeats it")

    player.terminate(); player.wait()
    if expect(w, "media", lambda h: not h.get("playing"))[0]["on"]: expect(w, "media", lambda h: not h["on"])
    print("ok  closing the player clears the phone")
    tell("media-phone off")
    if expect(w, "media-ask")[0]["on"]: fail("the phone should hear that it's off")
    if "adapter" not in subprocess.run(["ps", "ax", "-o", "command"], capture_output=True, text=True).stdout: fail("nobody listens to macOS")
    w.sock.close()
    wait("the listening to stop without a phone", lambda: "mediaremote-adapter" not in subprocess.run(["ps", "ax", "-o", "command"], capture_output=True, text=True).stdout)
    print("ok  it stops listening when no phone is there")
    print("ALL PASSED")
finally:
    mac.kill()
    if player: player.kill()
