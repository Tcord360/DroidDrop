#!/usr/bin/env python3
"""Phone and Mac on a real Android system: drives the installed app with adb, against the stand-in
Mac (mock_mac.py --link 8768, and link_mac.py). Notifications, files, battery and ringing."""
import hashlib, http.client, json, os, re, subprocess, sys, threading, time, urllib.parse, urllib.request
import xml.etree.ElementTree as ET

PKG = "com.photosync.android"
SHOTS, RECEIVED = sys.argv[1], sys.argv[2]
os.makedirs(SHOTS, exist_ok=True)


def adb(command): return subprocess.run(["adb", "shell", command], capture_output=True, text=True).stdout
def mac(): return json.load(urllib.request.urlopen("http://127.0.0.1:8769/", timeout=5))
def post(path, body=b""): return json.load(urllib.request.urlopen(urllib.request.Request("http://127.0.0.1:8769" + path, data=body), timeout=60))
def tell(**m): assert post("/send", json.dumps(m).encode())["ok"], "the phone isn't connected"
def said(t, **match): return [m for m in mac()["messages"] if m["t"] == t and all(m.get(k) == v for k, v in match.items())]


def shot(name):
    with open(f"{SHOTS}/{name}.png", "wb") as f: subprocess.run(["adb", "exec-out", "screencap", "-p"], stdout=f)


def fail(what):
    shot("FAILED-" + re.sub(r"\W+", "-", what)[:40])
    print("On screen:", [n.get("text") or n.get("content-desc") for n in nodes() if n.get("text") or n.get("content-desc")])
    print(subprocess.run(["adb", "logcat", "-d", "-s", "Link:V", "Cable:V", "Control:V", "Screen:V", "AndroidRuntime:E"], capture_output=True, text=True).stdout[-6000:])
    print(subprocess.run(["adb", "logcat", "-d", "-s", "ActivityManager:W", "ActivityTaskManager:I", "MediaCodec:W", "MediaProjectionManagerService:V"], capture_output=True, text=True).stdout[-4000:])
    print("Screen:", mac().get("screen"))
    print("Mac heard:", json.dumps(mac()["messages"][-15:], indent=1))
    raise SystemExit("FAILED: " + what)


def wait(what, check, seconds=30):
    end = time.time() + seconds
    while time.time() < end:
        r = check()
        if r is not None and r is not False and r != []: return r
        time.sleep(0.5)
    fail("waiting for " + what)


def nodes():
    adb("rm -f /sdcard/ui.xml; uiautomator dump /sdcard/ui.xml")  # it leaves the old one when the screen keeps moving
    try: found = list(ET.fromstring(adb("cat /sdcard/ui.xml")).iter("node"))
    except ET.ParseError: return []
    if any("isn't responding" in (n.get("text") or "") for n in found):  # a slow emulator's launcher
        tap_node(next(n for n in found if n.get("text") == "Wait"))
        return []
    if any("Viewing full screen" in (n.get("text") or "") for n in found):  # Android explains it the first time, on top of the app
        tap_node(next(n for n in found if n.get("text") == "Got it"))
        return []
    return found


def tap_node(n):
    x1, y1, x2, y2 = map(int, re.findall(r"\d+", n.get("bounds")))
    adb(f"input tap {(x1 + x2) // 2} {(y1 + y2) // 2}")


def top(n): return int(re.findall(r"\d+", n.get("bounds"))[1])


def find(text, exact=False):
    """An exact match if there is one, otherwise (unless `exact`) the first that contains the text."""
    all = nodes()
    return next(iter([n for n in all if n.get("text") == text] or [n for n in all if not exact and text in (n.get("text") or "")]), None)


def find_scrolling(text):
    for _ in range(14):
        if find(text) is not None: return
        adb("input swipe 500 1600 500 1000 300")
        time.sleep(0.7)
    fail(f"no '{text}' on screen")


def to_top():
    """Back to the start of the Mac tab, which may still be further down. A slow emulator can miss some of the swipes."""
    for _ in range(6):
        for _ in range(4): adb("input swipe 500 700 500 1600 200")
        time.sleep(1)
        if find("Chip", exact=True) is not None: return  # the first thing about the Mac
    fail("the Mac tab doesn't scroll to its start")


def tap(text, scroll=False, exact=False):
    for _ in range(14):
        n = find(text, exact)
        if n is not None: return tap_node(n)
        if scroll: adb("input swipe 500 1600 500 1000 1000")  # slowly: a quick one glides past almost a whole page
        time.sleep(0.7)
    fail(f"no '{text}' on screen")


def type_in(label, text):
    tap(label)
    time.sleep(1.5)
    for _ in range(3):
        for c in text: adb(f"input text {c}")  # all at once, a slow emulator drops some
        time.sleep(0.5)
        if find(text) is not None: return
        # The first letter can still get lost while the keyboard opens. Start over.
        adb("input keyevent KEYCODE_MOVE_END")
        adb("input keyevent " + " ".join(["KEYCODE_DEL"] * len(text)))
        time.sleep(1)
    fail(f"'{label}' lost a letter")


PLAYER = os.path.join(os.path.dirname(os.path.abspath(__file__)), "../../../fakeplayer/build/outputs/apk/music/debug/fakeplayer-music-debug.apk")
KDE = PLAYER.replace("music", "kde")


def open_app(): adb(f"am start -W -n {PKG}/.MainActivity")


# A slow emulator's launcher can stop responding again and again, and the message about it covers our app.
adb("settings put global hide_error_dialogs 1")

# ---- Pair for photos, then connect ----
for p in ("POST_NOTIFICATIONS", "READ_MEDIA_IMAGES", "READ_MEDIA_VIDEO", "ACCESS_MEDIA_LOCATION"):
    adb(f"pm grant {PKG} android.permission.{p}")
open_app()
# The search ends without a Mac (Bonjour doesn't reach out of the emulator), and its message moves the rest down.
# Right after starting up, Android may not list its own network yet. Then the app takes that for a hotspot and does find the Mac.
wait("the search to end", lambda: find("No Mac found") is not None or find("10.0.2.2", exact=True) is not None)
for _ in range(20):  # the offer to update moves things too
    if find("is ready") is not None: break
    time.sleep(1)
tap("Enter IP address", scroll=True)
type_in("Mac IP", "10.0.2.2")
adb("input keyevent KEYCODE_BACK")
tap("Continue", scroll=True, exact=True)
type_in("Pairing code", "123456")
tap("Pair", exact=True)
wait("photo pairing", lambda: find("Sync now") is not None)
shot("0-photos")
tap("Mac", exact=True)
tap("Connect", scroll=True, exact=True)
wait("the code", lambda: find("Does Test Mac show this code?") is not None)
code = mac()["code"]
if find(f"{code[:3]} {code[3:]}") is None: fail("the phone shows another code than the Mac")
shot("1-code")
tap("Yes, same code")
wait("the connection", lambda: mac()["online"])
time.sleep(1)
adb("input swipe 500 1600 500 1000 300")
shot("2-connected")
adb("input swipe 500 1000 500 1700 300")
for text in ("MacBook Air (13-inch, M3, 2024)", "16 GB", "13.6-inch", "macOS 27.3", "213 GB free of 494 GB"): find_scrolling(text)
print("ok  the Mac's details are in the app")
print("ok  connected, with the same code on both sides")

def battery():
    wait("the battery level", lambda: said("status"))
    adb("dumpsys battery unplug; dumpsys battery set level 42")
    wait("a new battery level", lambda: said("status", battery=42, charging=False))
    adb("dumpsys battery reset")
    print("ok  battery level and charging")
    shown = lambda id: f"|{PKG}|{id}|" in adb("cmd notification list")  # 41: low, 42: charged
    tell(t="mac-battery", battery=18, charging=False)
    wait("a notification that the Mac's battery is low", lambda: shown(41))
    tell(t="mac-battery", battery=100, charging=True)
    wait("a notification that the Mac is full", lambda: shown(42))
    wait("the low battery notification gone after plugging in", lambda: not shown(41))
    tell(t="mac-battery", battery=60, charging=False)
    wait("no notification once it's unplugged", lambda: not shown(42))
    print("ok  notifications about the Mac's battery")


def mac_notes():
    """The Mac's notifications on this phone, and choosing its apps here."""
    shown = lambda text: text in adb("dumpsys notification --noredact")
    def note(key, title, text):
        post("/picture?" + urllib.parse.quote(json.dumps({"t": "mac-note", "key": key, "id": "com.apple.MobileSMS", "app": "Messages",
             "title": title, "sub": "", "text": text, "when": int(time.time() * 1000)})))
    note("n1", "Anna", "Lunch-at-noon")
    wait("the Mac's notification", lambda: shown("Lunch-at-noon"))
    note("n2", "Ben", "Second-one")
    wait("another one", lambda: shown("Second-one"))
    tell(t="mac-note-gone", key="n1")
    wait("the one cleared on the Mac to go", lambda: not shown("Lunch-at-noon"))
    if not shown("Second-one"): fail("the wrong one went")
    print("ok  the Mac's notifications show here, and go when cleared there")

    open_app()
    tap("Mac", exact=True)
    tap("Your Mac's notifications here", scroll=True)
    wait("the Mac to hear that they're wanted", lambda: said("mac-notes-set", on=True))
    find_scrolling("Mac apps that send notifications")
    shot("4-mac-notes")
    tap("Mac apps that send notifications")
    wait("the Mac's apps", lambda: find("Messages", exact=True) is not None and find("Mail", exact=True) is not None)
    shot("4-mac-apps")
    tap("Mail", exact=True)
    wait("one app off", lambda: said("mac-apps-set", id="com.apple.mail", on=False))
    tap("Deselect all", exact=True) if find("Deselect all", exact=True) is not None else tap("Select all", exact=True)
    wait("all apps at once", lambda: [m for m in said("mac-apps-set") if "id" not in m])
    adb("input keyevent KEYCODE_BACK")
    tap("Your Mac's notifications here", scroll=True)
    wait("the Mac to hear that they're not wanted", lambda: said("mac-notes-set", on=False))
    wait("none left here", lambda: not shown("Second-one"))
    print("ok  and are turned on and chosen from here")


def notifications():
    adb("cmd notification post -t Early early 'before it was allowed'")
    time.sleep(5)  # posting takes a moment
    adb(f"cmd notification allow_listener {PKG}/{PKG}.link.PhoneNotifications")
    time.sleep(4)
    if said("note"): fail("a notification was sent before it was allowed")
    adb("input keyevent HOME")
    adb("cmd notification post -t Anna msg1 'See you at eight?'")
    note = wait("the notification on the Mac", lambda: said("note", title="Anna"))[0]
    if note["text"] != "See you at eight?" or note["payload"] == 0: fail(f"wrong contents: {note}")
    if abs(note["when"] - note["time"]) > 60_000 or note["photo"]: fail(f"wrong time or picture: {note}")
    tell(t="icon-ask", pkg="com.android.settings"); tell(t="icon-ask", pkg="not.there")
    if wait("an app's icon", lambda: said("app-icon", pkg="com.android.settings"))[0]["payload"] < 1000: fail("an app's icon is empty")
    if wait("no icon", lambda: said("app-icon", pkg="not.there"))[0]["payload"]: fail("an icon of nothing")
    adb("cmd notification post -t Anna msg1 'See you at eight?'")
    time.sleep(3)
    if len(said("note", title="Anna")) != 1: fail("the same notification was sent twice")
    print("ok  a notification reaches the Mac once, with its icon")

    if note["key"] not in adb("dumpsys notification --noredact"): fail("the test can't see the notification")
    tell(t="note-dismiss", key=note["key"])
    wait("it to be closed on the phone", lambda: said("note-gone", key=note["key"]))
    print("ok  closing it on the Mac closes it on the phone")

    # A real text message, answered from the Mac.
    subprocess.run(["adb", "emu", "sms", "send", "5551234", "Are you coming?"], check=True)
    sms = wait("the text message", lambda: [m for m in said("note") if "Are you coming?" in m["text"]], 60)[-1]
    if not sms.get("msg"): fail("a text message wasn't marked as a message")
    shot("3-sms")
    if not sms["reply"]: fail(f"no reply button on a text message: {sms}")
    tell(t="note-reply", key=sms["key"], text="On my way")
    wait("the answer among the sent messages", lambda: "On my way" in adb("content query --uri content://sms --projection address:body:type"), 40)
    time.sleep(3)
    if any("On my way" in m["text"] for m in said("note")): fail("the answer came back as a new notification")
    print("ok  a text message can be answered from the Mac")


def apps():
    """Which apps send notifications, chosen on the Mac and on the phone."""
    shell = "com.android.shell"  # what `cmd notification post` is
    def listed(): return {a["pkg"]: a["on"] for a in said("apps")[-1]["apps"]}
    def ask(**m):
        n = len(said("apps"))
        tell(**m)
        wait("the list of apps", lambda: len(said("apps")) > n)
        return listed()
    def arrives(title):
        adb(f"cmd notification post -t {title} {title} hello")
        time.sleep(4)
        return bool(said("note", title=title))

    all = ask(t="apps-ask")
    if len(all) < 5 or not {"com.android.settings", shell} <= set(all) or PKG in all or False in all.values(): fail(f"wrong list: {all}")
    if ask(t="apps-set", pkg=shell, on=False) != dict(all, **{shell: False}): fail(f"one app off: {listed()}")
    if arrives("Muted"): fail("an app that's off sent a notification")
    if not ask(t="apps-set", pkg=shell, on=True)[shell] or not arrives("Unmuted"): fail("an app that's on again sent nothing")
    if True in ask(t="apps-set", on=False).values() or arrives("Nothing"): fail("everything should be off")
    print("ok  the Mac chooses which apps send notifications")

    open_app()
    tap("Mac", exact=True)
    tap("Apps that send notifications", scroll=True)
    wait("the list", lambda: find("Select all", exact=True) is not None and find("Calendar") is not None)
    tap("Select all", exact=True)
    wait("the button to turn around", lambda: find("Deselect all", exact=True) is not None)
    shot("2-apps")
    tap("Calendar", exact=True)
    wait("one app to be off", lambda: find("Select all", exact=True) is not None)
    n = len(said("apps"))
    adb("input keyevent KEYCODE_BACK")
    wait("the Mac to hear about it", lambda: len(said("apps")) > n)
    if [k for k, on in listed().items() if not on] != [k for k in all if "calendar" in k][:1]: fail(f"chosen on the phone: {listed()}")
    find_scrolling("All except 1")  # the summary under the row, which can be just below the screen's edge
    ask(t="apps-set", on=True)
    print("ok  so does the phone")


def media():
    """What plays on the Mac is this phone's media, also for widget apps; and what plays here goes to the Mac."""
    subprocess.run(["adb", "install", "-r", "-g", PLAYER], check=True, capture_output=True)
    adb("cmd notification allow_listener test.droiddrop.player/player.Listener")
    adb(f"cmd notification allow_listener {PKG}/{PKG}.link.PhoneNotifications")
    def player(action, extra=""): return adb(f"am start-foreground-service -n test.droiddrop.player/player.PlayerService -a {action} {extra}")
    def logged(tag): return re.findall(rf"{tag}\s*: (.*)", adb(f"logcat -d -s {tag}:I"))
    def widget(press="", extra=""):
        n = len(logged("Widget"))
        player("widget", (f"--es do {press} " if press else "") + extra)
        return wait("the widget app", lambda: logged("Widget")[n:])[-1].strip()

    if not wait("the phone to ask for the Mac's media", lambda: said("media-ask"))[-1]["on"]: fail("the phone doesn't want the Mac's media")
    song = {"t": "media", "on": True, "title": "Mac video", "artist": "Channel", "app": "Safari", "pkg": "com.apple.Safari", "playing": True, "pos": 60_000,
            "dur": 300_000, "rate": 1, "can": ["play", "pause", "next", "previous", "seek"], "art": "m1"}
    import io
    from PIL import Image
    cover = io.BytesIO(); Image.new("RGB", (480, 270), (20, 160, 60)).save(cover, "JPEG")
    post("/picture?" + urllib.parse.quote(json.dumps(song)), cover.getvalue())
    wait("a widget app to see it", lambda: widget() == "sees Mac video/Channel/playing/480")
    widget("pause"); wait("Pause to reach the Mac", lambda: said("media-do", do="pause"))
    if widget() != "sees Mac video/Channel/paused/480": fail("it should show as paused at once")
    tell(**dict(song, playing=False))
    adb("cmd statusbar expand-notifications"); time.sleep(3)
    # Paused, because uiautomator waits for a screen that stands still, and Android's player moves while something plays.
    wait("Android's own player to show it", lambda: find("Mac video"))
    shot("20-mac-media")
    adb("cmd statusbar collapse")
    widget("next"); wait("Next to reach the Mac", lambda: said("media-do", do="next"))
    widget("seek", "--ei pos 90000"); wait("the new place to reach the Mac", lambda: said("media-do", do="seek", pos=90_000))
    if re.search(rf"{PKG}.*(GAIN|requestAudioFocus)", adb("dumpsys audio | grep -i -A15 'audio focus stack'")): fail("it took audio focus")
    print("ok  what plays on the Mac is this phone's media, and a widget app controls it")

    # ---- The other way around ----
    if [m for m in said("media") if m["on"]]: fail(f"the Mac's own media came back: {said('media')}")
    tell(t="media-ask", on=True)
    wait("the phone to say that nothing plays", lambda: said("media", on=False))
    player("start")
    m = wait("the phone's song", lambda: [m for m in said("media", title="Phone song 1") if m["art"]])[-1]
    if (m["artist"], m["app"], m["playing"], m["dur"], m["pkg"]) != ("Phone band", "Test player", True, 200_000, "test.droiddrop.player"): fail(f"wrong song: {m}")
    if not 29_000 < m["pos"] < 60_000 or not 500 < m["payload"] < 200_000: fail(f"wrong place or picture: {m}")
    def last(): return said("media")[-1]
    tell(t="media-do", do="pause"); wait("it to pause", lambda: not last()["playing"])
    if last()["payload"]: fail("the same picture twice")
    tell(t="media-do", do="play"); wait("it to play", lambda: last()["playing"])
    tell(t="media-do", do="next"); wait("the next song", lambda: last()["title"] == "Phone song 2")
    tell(t="media-do", do="seek", pos=120_000); wait("the new place", lambda: 119_000 < last()["pos"] < 135_000)
    if [p.strip() for p in logged("Player")] != ["pressed pause", "pressed play", "pressed next", "pressed seek"]: fail(f"the player heard {logged('Player')}")
    time.sleep(3); n = len(said("media")); time.sleep(5)
    if len(said("media")) != n: fail("the phone keeps talking while nothing changes")
    if [m for m in said("media") if m.get("title") == "Mac video"]: fail("the Mac's own media came back")
    if widget() != "sees Mac video/Channel/paused/480": fail("the Mac's media should still be there")
    print("ok  what plays here goes to the Mac, which controls it, and nothing goes round in circles")

    # ---- What an app here only repeats from the Mac, like Spotify does ----
    def silent(what, seconds=5):
        n = len(said("media", on=True)); time.sleep(seconds)
        if len(said("media", on=True)) != n: fail(f"{what} came back to the Mac: {said('media', on=True)[n:]}")
    player("stop"); wait("the song to end on the Mac", lambda: not last()["on"])
    tell(**song)
    player("start", "--es title 'Mac video'"); silent("the same song")
    player("stop"); time.sleep(1)
    player("start", "--ez remote true"); silent("the next song, before the Mac said it")
    player("stop"); time.sleep(1); tell(t="media", on=False); time.sleep(1)
    player("start", "--es title 'Mac video' --ez remote true"); time.sleep(1); tell(**song); silent("the song that the Mac tells about a moment later")
    player("stop"); time.sleep(1); tell(t="media", on=False); time.sleep(1)
    player("start", "--ez remote true")  # to a speaker, not from the Mac
    wait("music on a speaker", lambda: last()["on"] and last()["title"] == "Phone song 1")
    tell(**dict(song, playing=False))
    print("ok  the Mac's own playback doesn't come back when an app here shows it too")

    # ---- A computer's music, which KDE Connect shows here, isn't this phone's ----
    subprocess.run(["adb", "install", "-r", "-g", KDE], check=True, capture_output=True)
    player("stop"); wait("the song to end on the Mac", lambda: not last()["on"])
    adb("am start-foreground-service -n org.kde.kdeconnect_tp/player.PlayerService -a start --es title 'Linux song' --ez remote true")
    silent("a Linux computer's song")
    player("start"); wait("the phone's own song beside it", lambda: last()["on"] and last()["title"] == "Phone song 1")
    player("stop"); wait("nothing but the computer's song", lambda: not last()["on"])
    if said("media", title="Linux song"): fail("a Linux computer's song went to the Mac")
    adb("pm uninstall org.kde.kdeconnect_tp")
    print("ok  what a Linux computer plays doesn't go to the Mac")

    # ---- Switches, and losing the Mac ----
    open_app(); tap("Mac", exact=True)
    tap("What plays on your Mac", scroll=True)
    wait("the Mac to hear it's off", lambda: not said("media-ask")[-1]["on"])
    shot("21-media-switches")
    if widget() != "sees nothing": fail("it's still there after turning it off")
    tap("What plays on your Mac")
    wait("the Mac to hear it's on", lambda: said("media-ask")[-1]["on"])
    tell(**song); wait("it to come back", lambda: widget().startswith("sees Mac video"))
    asked = len(said("media-ask"))
    post("/drop")
    wait("the phone to be back", lambda: mac()["online"] and len(said("media-ask")) > asked, 60)
    if widget() != "sees nothing": fail("media of a Mac that was gone")
    adb("pm uninstall test.droiddrop.player")  # Android would keep its player above the notifications
    print("ok  it goes with the switch and with the connection")


def message_from(number):
    """A text message's notification has something to open, which the shell's own can't have. Gives its key."""
    text = f"Open me, {number}"
    came = lambda: [m for m in said("note") if text in m["text"]]
    for _ in range(3):  # Google's Messages can lose the first one while it's still setting itself up
        subprocess.run(["adb", "emu", "sms", "send", number, text], check=True)
        end = time.time() + 25
        while time.time() < end and not came(): time.sleep(0.5)
        if came(): break
    return wait("a notification to click on", came)[-1]["key"]


def in_front(): return adb("dumpsys activity activities | grep -i topResumedActivity")


def alarms():
    """Alarms that ring: Android's own clock app, and a stand-in for Samsung's."""
    def rings(title, seconds=30): return wait(f"the alarm {title}", lambda: said("alarm", title=title), seconds)[-1]["id"]
    def stops(id): wait("the alarm to stop", lambda: said("alarm-gone", id=id))
    def pending(): return 'name="at"' in adb(f"run-as {PKG} cat shared_prefs/alarm.xml")  # what this app snoozed itself

    # Samsung's.
    clock = "com.sec.android.app.clockpackage"
    subprocess.run(["adb", "install", "-r", sys.argv[4]], check=True, capture_output=True)
    adb(f"pm grant {clock} android.permission.POST_NOTIFICATIONS")
    def ring(title, extra=""): adb(f"am start-foreground-service -n {clock}/clock.AlarmService --es title {title} {extra}"); return rings(title)
    id = ring("Dismissed")
    if said("note", title="Dismissed"): fail("an alarm also came as a notification")
    tell(t="alarm-dismiss", id=id); stops(id)
    if said("alarm", title="Snoozed"): fail("snoozed, not dismissed")
    if said("alarm", title="Dismissed")[-1]["pkg"] != clock: fail("whose icon is it?")
    def missed(title): adb(f"am start-foreground-service -n {clock}/clock.AlarmService -a missed --es title {title}")
    missed("Dismissed"); missed("Overslept")
    wait("the missed alarm", lambda: [m for m in said("note", title="Missed") if "Overslept" in m["text"]])
    if [m for m in said("note", title="Missed") if "Dismissed" in m["text"]]: fail("it wasn't missed, but dismissed on the Mac")
    for i in range(8):  # it once went wrong in one of two runs
        id = ring(f"Later{i}")
        tell(t="alarm-snooze", id=id, minutes=0); stops(id)
        wait("the clock to snooze", lambda: "notification_channel_snoozed_alarm" in adb("dumpsys notification --noredact | grep pkg=" + clock + " -A8"))
        time.sleep(5)
        if pending(): fail("the clock snoozed, so this app shouldn't")
    id = ring("Onphone"); adb(f"am startservice -n {clock}/clock.AlarmService -a stop"); stops(id)
    print("ok  Samsung's clock: dismiss, snooze, and stopping it on the phone")

    id = ring("Slow", "--ei late 9000")
    tell(t="alarm-snooze", id=id, minutes=0); stops(id)
    wait("this app to snooze for now", pending)
    wait("this app to leave it to the clock", lambda: not pending())
    print(adb("logcat -d -v time -s Link:V | grep -i -E 'alarm|snooze'"))
    print("ok  doesn't ring twice when the clock snoozes late")

    id = ring("Deaf", "--ez deaf true")
    tell(t="alarm-dismiss", id=id)
    wait("word that it still rings", lambda: said("alarm-stuck", id=id))
    n = len(said("alarm", id=id)); post("/drop")
    wait("the alarm again after reconnecting", lambda: mac()["online"] and len(said("alarm", id=id)) > n, 60)
    adb(f"am startservice -n {clock}/clock.AlarmService -a stop"); stops(id)
    id = ring("Nosnooze", "--ez nosnooze true")
    tell(t="alarm-snooze", id=id, minutes=0); stops(id)
    wait("this app to snooze instead", pending)
    print("ok  says when the clock doesn't react, and snoozes itself when the clock only stopped")
    adb("cmd statusbar expand-notifications"); time.sleep(2)
    for _ in range(6):  # a silent notification starts out folded, on Android 16 in a group that's folded too
        if find("Dismiss", exact=True) is not None: break
        note = find("Snoozed until")
        if note is None:  # silent ones are at the bottom
            print("In the shade:", [n.get("text") for n in nodes() if n.get("text")])
            adb("cmd statusbar expand-notifications; sleep 1; input swipe 500 1500 500 1000 1000"); time.sleep(1.5)
            continue
        bottom = int(re.findall(r"\d+", note.get("bounds"))[3])
        arrows = [n for n in nodes() if n.get("content-desc") == "Expand" and top(n) < bottom]  # next to its text or above it
        tap_node(max(arrows, key=top)); time.sleep(1.5)
    shot("20-snoozed")
    tap("Dismiss", exact=True)
    wait("that to be off again", lambda: not pending())
    adb("cmd statusbar collapse")

    # An alarm that only listens to its own buttons, like Samsung's newer clock. uiautomator would stop the service that presses them.
    def screen(title, extra=""): adb(f"am start -n {clock}/clock.AlarmActivity --es title {title} {extra}"); return rings(title)
    id = screen("Alone")
    tell(t="alarm-dismiss", id=id)
    stuck = wait("word that it needs access", lambda: said("alarm-stuck", id=id))[-1]
    if not stuck["access"] or "Alone" in stuck["details"]: fail(f"wrong: {stuck}")
    adb(f"am startservice -n {clock}/clock.AlarmService -a stop"); stops(id)
    adb(f"settings put secure enabled_accessibility_services {PKG}/{PKG}.link.AlarmPresser; settings put secure accessibility_enabled 1"); time.sleep(3)
    for extra in ("", "--ez swipe true"):
        id = screen("Stop" + str(len(extra)), extra); time.sleep(1.5)  # named like a button
        tell(t="alarm-snooze", id=id, minutes=0); stops(id)
        wait("the clock to snooze", lambda: "notification_channel_snoozed_alarm" in adb("dumpsys notification --noredact | grep pkg=" + clock + " -A8"))
        id = screen("Off" + str(len(extra)), extra); adb("input keyevent SLEEP"); time.sleep(1.5)
        tell(t="alarm-dismiss", id=id); stops(id)
        time.sleep(10)
        if pending(): fail("the clock snoozed, so this app shouldn't")
        if "notification_channel_snoozed_alarm" in adb("dumpsys notification --noredact | grep pkg=" + clock + " -A8"): fail("snoozed, not dismissed")
        adb("input keyevent WAKEUP"); adb("wm dismiss-keyguard")
    id = ring("Hidden", "--ez deaf true")
    tell(t="alarm-dismiss", id=id)
    stuck = wait("word that there's no button", lambda: said("alarm-stuck", id=id))[-1]
    if stuck["access"]: fail("it has access")
    print(stuck["details"])
    adb(f"am startservice -n {clock}/clock.AlarmService -a stop"); stops(id)
    adb("settings delete secure enabled_accessibility_services")
    print("ok  presses the clock's own buttons on the screen, also by swiping and with the screen off")

    # A time of its own: this app rings, also when it isn't running and the phone is locked.
    id = ring("Chosen")
    tell(t="alarm-snooze", id=id, minutes=1); stops(id)
    wait("its own alarm", pending)
    adb("input keyevent SLEEP"); adb(f"am kill {PKG}")
    own = wait("it to ring here", lambda: [m for m in said("alarm", title="Chosen") if m["id"] != id], 100)[-1]["id"]
    time.sleep(3); shot("21-own-alarm")
    tell(t="alarm-dismiss", id=own); stops(own)
    if pending() or "SnoozeAlarmService" in adb(f"dumpsys activity services {PKG}/.link.SnoozeAlarmService | grep ServiceRecord"): fail("it should be over")
    adb("input keyevent WAKEUP"); adb("wm dismiss-keyguard")
    print("ok  snoozes for a chosen time, and rings by itself")
    adb(f"pm uninstall {clock}")

    # The clock app that's on the emulator, for real.
    if "deskclock" not in adb("pm list packages"): return print("--  no clock app on this emulator")
    def set_alarm(title):
        """Two minutes from now, so it can't be in the past already."""
        hour, minute = map(int, adb("date -d @$(($(date +%s) + 90)) +%H:%M").strip().split(":"))
        adb(f"am start -a android.intent.action.SET_ALARM --ei android.intent.extra.alarm.HOUR {hour} --ei android.intent.extra.alarm.MINUTES {minute} "
            f"--es android.intent.extra.alarm.MESSAGE {title} --ez android.intent.extra.alarm.SKIP_UI true")
        time.sleep(3); adb("input keyevent HOME")
    set_alarm("Realsnooze")
    id = rings("Realsnooze", 150)
    shot("22-real-alarm")
    tell(t="alarm-snooze", id=id, minutes=0); stops(id)
    time.sleep(6)
    if pending(): fail("the clock's own snooze wasn't recognised")
    set_alarm("Realstop")
    id = rings("Realstop", 150)
    tell(t="alarm-dismiss", id=id); stops(id)
    adb("pm clear com.google.android.deskclock")  # or the snoozed one rings again ten minutes on, over a later part
    print("ok  the phone's real clock app")


def ringing():
    def alarm_volume(): return adb("cmd media_session volume --stream 4 --get")
    adb("cmd media_session volume --stream 4 --set 2")
    before = alarm_volume()
    tell(t="ring", on=True)
    wait("the phone to ring", lambda: said("ringing", on=True))
    time.sleep(2)
    if alarm_volume() == before: fail("the alarm volume didn't go up")
    if not re.search(r"USAGE_ALARM.*state:started|state:started.*USAGE_ALARM", adb("dumpsys audio")): fail("no alarm sound is playing")
    shot("4-ringing")
    tell(t="ring", on=False)
    wait("the ringing to stop", lambda: said("ringing", on=False))
    time.sleep(1)
    if alarm_volume() != before: fail(f"the alarm volume wasn't put back: {before} {alarm_volume()}")
    tell(t="ring", on=True)
    wait("the phone to ring again", lambda: len(said("ringing", on=True)) == 2)
    adb("cmd statusbar expand-notifications")
    time.sleep(2)
    shot("5-stop")
    tap("Here I am!")
    wait("a tap on the phone to stop it", lambda: len(said("ringing", on=False)) == 2)
    adb("cmd statusbar collapse")
    print("ok  rings, stops from both sides, and puts the volume back")


def lock():
    """One tap locks the Mac."""
    open_app()
    tap("Mac", exact=True)
    to_top()
    tap("Lock your Mac", exact=True)  # without scrolling
    wait("the Mac to be asked", lambda: said("mac-lock"))
    wait("the phone to show it", lambda: find("Your Mac is locked", exact=True) is not None)
    shot("5-locked")
    tap("Lock your Mac", exact=True); time.sleep(1)
    if len(said("mac-lock")) != 1: fail("it locked a locked Mac")
    print("ok  locks the Mac with one tap")


def files():
    data = os.urandom(6_000_000)
    post("/file?" + "Report%20caf%C3%A9.pdf", data)
    wait("the phone to confirm the file", lambda: said("file-ok"))
    got = adb("sha256sum '/sdcard/Download/DroidDrop/Report café.pdf'").split(" ")[0]
    if got != hashlib.sha256(data).hexdigest(): fail(f"the file differs: {got!r}, {adb('ls -la /sdcard/Download/DroidDrop')}")
    adb("cmd statusbar expand-notifications")
    time.sleep(2)
    shot("6-file")
    adb("cmd statusbar collapse")
    print("ok  a file from the Mac is in Download/DroidDrop, unchanged")


    # With one entry Android sends at once; with more it asks which one.
    for action, type in (("SEND", "image/jpeg"), ("SEND", "video/mp4"), ("SEND", "application/pdf"), ("SEND", "text/plain"),
                         ("SEND_MULTIPLE", "image/*"), ("SEND_MULTIPLE", "*/*")):
        entries = re.findall(rf"{re.escape(PKG)}/[\w.]+", adb(f"cmd package query-activities --components -a android.intent.action.{action} -t '{type}'"))
        if len(entries) != 1 or "LinkShareActivity" not in entries[0]: fail(f"DroidDrop in the share menu for {action} {type}: {entries}")
    print("ok  DroidDrop is in the share menu once, for everything")

    def share(extra, type="text/plain"):
        adb(f"am start -W -a android.intent.action.SEND -t {type} {extra} -n {PKG}/.link.LinkShareActivity")


    def picture(name):
        adb(f"screencap -p /sdcard/Pictures/{name}")
        adb(f"content call --uri content://media/ --method scan_file --arg /sdcard/Pictures/{name}")
        row = wait("the picture in the media library", lambda: re.findall(r"_id=(\d+)", adb(
            f"content query --uri content://media/external/images/media --projection _id:_display_name --where \"_display_name='{name}'\"")))
        return f"content://media/external/images/media/{row[0]}"

    # As a person does it: another app's Share button, and then one tap in Android's own menu.
    subprocess.run(["adb", "install", "-r", PLAYER], check=True, capture_output=True)
    adb(f"am start -W --grant-read-uri-permission -d {picture('menu.png')} -t image/png -n test.droiddrop.player/player.ShareActivity")
    time.sleep(3)
    shot("6-share-menu")
    tap("DroidDrop", scroll=True, exact=True)  # pulls the menu up when it's further down
    wait("the picture from the share menu, without another question", lambda: "menu.png" in mac()["files"])
    want = adb("sha256sum /sdcard/Pictures/menu.png").split(" ")[0]
    if hashlib.sha256(open(f"{RECEIVED}/menu.png", "rb").read()).hexdigest() != want: fail("the picture from the share menu differs")
    print("ok  one tap in Android's share menu sends a picture to the Mac")

    share(f"--grant-read-uri-permission --eu android.intent.extra.STREAM {picture('shared.png')}", "image/png")
    wait("the shared file", lambda: "shared.png" in mac()["files"])
    want = adb("sha256sum /sdcard/Pictures/shared.png").split(" ")[0]
    if hashlib.sha256(open(f"{RECEIVED}/shared.png", "rb").read()).hexdigest() != want: fail("the shared file differs")
    print("ok  a shared file reaches the Mac, unchanged")

    post("/drop")
    share("--es android.intent.extra.TEXT written-while-away")
    wait("the file after reconnecting", lambda: "Shared text.txt" in mac()["files"], 60)
    if open(f"{RECEIVED}/Shared text.txt").read() != "written-while-away": fail("wrong text")
    time.sleep(2)
    if adb(f"run-as {PKG} ls files/outbox").strip(): fail("sent files are still in the outbox")
    print("ok  reconnects by itself and sends what was waiting")


def sending():
    """How far a file is, and what happens with one for a Mac that's away."""
    def notice(text): return text in adb("dumpsys notification --noredact")
    def outbox(): return adb(f"run-as {PKG} ls files/outbox").split()
    def texts(): return mac()["files"].count("Shared text.txt")
    def share_text(text): adb(f"am start -W -a android.intent.action.SEND -t text/plain --es android.intent.extra.TEXT {text} -n {PKG}/.link.LinkShareActivity")
    def away():
        post("/away", b"on")
        time.sleep(3)  # the phone has to notice too

    before = mac()
    # A video: the app may read those itself. From adb, the right to read along with the share doesn't reach other files.
    adb("dd if=/dev/urandom of=/sdcard/Movies/big.mp4 bs=1000000 count=40 2>/dev/null; content call --uri content://media/ --method scan_file --arg /sdcard/Movies/big.mp4")
    row = wait("the file in the library", lambda: re.findall(r"_id=(\d+)", adb(
        "content query --uri content://media/external/video/media --projection _id:_display_name --where \"_display_name='big.mp4'\"")))
    post("/slow", b"1.5")
    adb(f"am start -W -a android.intent.action.SEND -t video/mp4 --grant-read-uri-permission --eu android.intent.extra.STREAM content://media/external/video/media/{row[0]} -n {PKG}/.link.LinkShareActivity")
    wait("the notification with the time left", lambda: re.search(r"MB of 40 MB · .* left", adb("dumpsys notification --noredact")))
    if not notice("Sending big.mp4"): fail("the notification doesn't name the file")
    adb("cmd statusbar expand-notifications")
    time.sleep(2)
    shot("6-sending-notification")
    adb("cmd statusbar collapse")
    open_app()
    for _ in range(4): adb("input swipe 500 700 500 1600 200")
    wait("the progress in the app", lambda: find("MB of 40 MB · ") is not None and find("Sending big.mp4") is not None, 60)
    shot("6-sending-app")
    print("ok  the notification and the app say how far a file is and how long it takes")

    tap("Cancel", exact=True)
    wait("nothing left to send", lambda: not outbox())
    post("/slow", b"0")
    wait("the notification to go", lambda: not notice("Sending big.mp4"))
    time.sleep(3)
    now = mac()
    if "big.mp4" in now["files"] or now["connects"] != before["connects"]: fail("cancelling didn't just stop the file")
    adb("rm /sdcard/Movies/big.mp4")
    print("ok  Cancel stops a file halfway")

    n = texts()
    away()
    share_text("held")
    wait("the question about a Mac that's away", lambda: find("Test Mac isn't connected") is not None)
    shot("6-away")
    tap("Send automatically")
    tap("OK", exact=True)
    time.sleep(2)
    if notice("Waiting for Test Mac"): fail("the phone says a file goes that shouldn't")
    post("/away", b"off")
    wait("the phone to be back", lambda: mac()["online"], 120)
    time.sleep(4)
    if texts() != n: fail("it went without being asked")
    open_app()
    for _ in range(4): adb("input swipe 500 700 500 1600 200")
    wait("the waiting file in the app", lambda: find("Waits until you send it") is not None)
    shot("6-held")
    tap("Send now", exact=True)
    wait("the file that was held", lambda: texts() == n + 1)
    if open(f"{RECEIVED}/Shared text.txt").read() != "held": fail("wrong text")
    print("ok  with the switch off, a file waits until it's sent by hand")

    away()
    share_text("later")
    wait("the question again", lambda: find("Test Mac isn't connected") is not None)
    tap("Send automatically")  # it remembered that it was off
    tap("OK", exact=True)
    wait("the notification about the waiting file", lambda: notice("Waiting for Test Mac"))
    post("/away", b"off")
    wait("the file by itself", lambda: texts() == n + 2, 120)
    if open(f"{RECEIVED}/Shared text.txt").read() != "later": fail("wrong text")
    wait("an empty outbox", lambda: not outbox())
    print("ok  with the switch on, it goes by itself when the Mac is back")

    away()
    share_text("never")
    wait("the question once more", lambda: find("Test Mac isn't connected") is not None)
    tap("Don't send", exact=True)
    wait("the file to be gone", lambda: not outbox())
    post("/away", b"off")
    wait("the phone to be back again", lambda: mac()["online"], 120)
    print("ok  Don't send drops it")


def storage():
    """The phone's files as WebDAV, the way the Mac sees them."""
    def dav(method, path, body=None, **headers):
        c = http.client.HTTPConnection("127.0.0.1", 8770, timeout=30)
        c.request(method, "/dropdroid-0123456789abcdef/Test%20Phone" + path, body, {k.replace("_", "-"): v for k, v in headers.items()})
        r = c.getresponse()
        return r.status, r.read()

    if not said("storage", on=True, allowed=False): fail("the phone should say the storage isn't allowed yet")
    tell(t="storage-ask")
    time.sleep(2)
    adb("cmd statusbar expand-notifications")
    wait("the question about the storage", lambda: find("Show this phone's files on Test Mac?") is not None)
    shot("7-storage-question")
    adb("cmd statusbar collapse")
    open_app()
    tap("Allow file access", scroll=True)
    time.sleep(3)
    shot("8-storage-permission")
    wait("Android's own switch", lambda: find("Allow access to manage all files") is not None)
    adb(f"appops set --uid {PKG} MANAGE_EXTERNAL_STORAGE allow")  # and never back to the app
    wait("the phone to say it's allowed", lambda: said("storage", on=True, allowed=True))
    print("ok  the Mac can ask for the storage, and hears when it's allowed")

    status, listing = dav("PROPFIND", "/", Depth="1")
    if status != 207 or b"/Download/" not in listing: fail(f"wrong list: {status} {listing[:600]}")
    if dav("GET", "/../../data/system/packages.xml")[0] != 400: fail("a path outside the storage")
    data = os.urandom(30_000_000)
    start = time.time()
    if dav("PUT", "/Pictures/From%20Mac.jpg", data)[0] != 201: fail("couldn't copy to the phone")
    up = time.time() - start
    if adb("sha256sum '/sdcard/Pictures/From Mac.jpg'").split(" ")[0] != hashlib.sha256(data).hexdigest(): fail("the copy on the phone differs")
    start = time.time()
    if dav("GET", "/Pictures/From%20Mac.jpg") != (200, data): fail("the copy from the phone differs")
    if dav("GET", "/Pictures/From%20Mac.jpg", Range="bytes=29999990-") != (206, data[-10:]): fail("a part of a file")
    print(f"ok  30 MB to the phone in {up:.1f} s and back in {time.time() - start:.1f} s, unchanged")
    row = lambda: "From Mac.jpg" in adb("content query --uri content://media/external/images/media --projection _display_name")
    wait("the picture in the gallery", row)
    if dav("DELETE", "/Pictures/From%20Mac.jpg")[0] != 204: fail("couldn't delete")
    wait("it to leave the gallery", lambda: not row())
    if dav("PUT", "/DCIM/.DS_Store", b"x")[0] != 201 or ".DS_Store" in adb("ls -a /sdcard/DCIM"): fail("Finder's notes ended up on the phone")
    print("ok  the gallery follows, and Finder's own files stay off the phone")

    adb("input keyevent KEYCODE_BACK")  # Android's settings are still in front
    time.sleep(2)
    find_scrolling("Storage on your Mac")
    shot("9-storage")
    # To the middle, wherever it was: at the edge the switch can be cut off or under the bar.
    title = wait("the storage's switch", lambda: find("Storage on your Mac"))
    adb(f"input swipe 500 1000 500 {1000 + max(-500, min(500, 1000 - top(title)))} 1000")
    time.sleep(1)

    def toggle():
        all = nodes()
        title = next((n for n in all if n.get("text") == "Storage on your Mac"), None)
        return title is not None and next((n for n in all if n.get("checkable") == "true" and abs(top(n) - top(title)) < 150), None)
    tap_node(wait("the storage's switch", toggle))
    wait("the phone to stop sharing", lambda: said("storage", on=False))
    try: refused = dav("PROPFIND", "/", Depth="0")[0] != 207
    except Exception: refused = True
    if not refused: fail("the storage stayed open after turning it off")
    print("ok  turning it off on the phone closes it")


def mac_files():
    try: look_around_the_mac()
    finally:  # the other parts start at the app's tabs
        open_app()
        for _ in range(6):
            time.sleep(1)
            if find("Photos", exact=True) is not None: break
            adb("input keyevent KEYCODE_BACK")


def look_around_the_mac():
    """The Mac's files on the phone: the app's own list, and what Android's Files app and other apps get."""
    home = RECEIVED.rstrip("/") + "-home"
    docs = home + "/Documents/"
    big = os.urandom(7_000_003)
    for name, data in (("Hello.txt", b"hello from the mac"), ("Big file.bin", big), ("Picture.png", b"not really"), ("Photo 10.txt", b"10"), ("Photo 2.txt", b"2")):
        with open(docs + name, "wb") as f: f.write(data)
    os.makedirs(docs + "Some.app", exist_ok=True)
    disk = lambda name: open(docs + name, "rb").read()

    open_app()
    tap("Mac", exact=True)
    tap("Your Mac's files", scroll=True, exact=True)
    wait("what to do on the Mac", lambda: find("Allow it on your Mac") is not None)
    wait("the Mac to be asked", lambda: said("files-ask"))
    shot("20-files-ask")
    post("/files", b"on")
    wait("the folders", lambda: find("anna", exact=True) is not None and find("Backup", exact=True) is not None)
    tap("anna", exact=True); tap("Documents", exact=True)
    wait("the files", lambda: find("Hello.txt", exact=True) is not None)
    time.sleep(2)
    shot("21-files")
    names = [n.get("text") for n in nodes() if n.get("text")]
    if names.index("Photo 2.txt") > names.index("Photo 10.txt"): fail(f"wrong order: {names}")
    print("ok  the Mac's files show once the Mac allows it")

    tap_desc("More about Big file.bin")
    tap("Download", exact=True)
    got = wait("the download", lambda: adb("sha256sum '/sdcard/Download/DroidDrop/Big file.bin'").split(" ")[0] or None, 60)
    if got != hashlib.sha256(big).hexdigest(): fail(f"the download differs: {got}")
    tap_desc("More about Photo 10.txt")
    time.sleep(1); shot("22-file-menu")
    tap("Move to Trash", exact=True); time.sleep(1); tap("Move to Trash", exact=True)
    wait("it to be gone", lambda: not os.path.exists(docs + "Photo 10.txt") and find("Photo 10.txt", exact=True) is None)
    tap_desc("More"); tap("New folder", exact=True)
    type_in("Name", "Made"); tap("Create", exact=True)
    wait("the new folder", lambda: os.path.isdir(docs + "Made") and find("Made", exact=True) is not None)
    tap("Hello.txt", exact=True)
    wait("another app to open it", lambda: PKG not in in_front())
    if find("HTML Viewer", exact=True) is not None:  # more than one app can
        tap("HTML Viewer", exact=True); time.sleep(2)
        if find("Just once", exact=True) is not None: tap("Just once", exact=True)
    wait("that app to read it", lambda: said("read", path="home/Documents/Hello.txt"))
    time.sleep(2); shot("23-opened")
    adb("input keyevent KEYCODE_BACK"); time.sleep(1)
    print("ok  download, Trash, new folder, and opening in another app")

    # Other apps, by way of Android. Only the system may ask without the person choosing, so this is done as root.
    uri = lambda path: f"content://{PKG}.mac/document/" + urllib.parse.quote(path, safe="")
    def write(path, text): return adb(f"printf '{text}' | su 0 content write --uri '{uri(path)}' 2>&1")
    if "Test Mac" not in adb(f"su 0 content query --uri content://{PKG}.mac/root"): fail("the Mac isn't among Android's places")
    if "Error" not in adb(f"content read --uri '{uri('home/Documents/Hello.txt')}' 2>&1"): fail("any app can read the Mac's files")
    children = adb(f"su 0 content query --uri content://{PKG}.mac/document/home%2FDocuments/children")
    if "Hello.txt" not in children or "Some.app" in children: fail(f"wrong list for other apps: {children}")
    sums = adb(f"su 0 content read --uri '{uri('home/Documents/Big file.bin')}' | sha256sum").split(" ")[0]
    if sums != hashlib.sha256(big).hexdigest(): fail("another app reads something else")
    print("ok  other apps can read them, but only through Android's own question")

    write("home/Documents/Hello.txt", "changed on the phone")
    wait("the change on the Mac", lambda: disk("Hello.txt") == b"changed on the phone")
    adb(f"su 0 sh -c \"(printf half; sleep 9) | content write --uri '{uri('home/Documents/Hello.txt')}' & sleep 4; pkill -9 -f commands.content\"")
    time.sleep(3)
    if disk("Hello.txt") != b"changed on the phone": fail(f"an app that crashed halfway changed the file: {disk('Hello.txt')}")
    post("/cut")
    write("home/Documents/Hello.txt", "after a lost connection")
    wait("the change after reconnecting", lambda: disk("Hello.txt") == b"after a lost connection", 60)
    if any("(from phone)" in n for n in os.listdir(docs)): fail(f"a second copy: {os.listdir(docs)}")
    if adb(f"su 0 ls /data/data/{PKG}/files/mac-edits").strip(): fail("something was left on the phone")
    print("ok  changes go to the Mac when they're complete, also after a lost connection")

    adb("am force-stop com.google.android.documentsui; am force-stop com.android.documentsui")
    adb("am start -W -a android.intent.action.OPEN_DOCUMENT -c android.intent.category.OPENABLE -t '*/*'")
    time.sleep(3)
    tap_desc("Show roots")
    # The page behind the list has "Test Mac" too; only the list has this line under it. Places come in one by one.
    where = lambda: (n := find("Your Mac's files", exact=True)) is not None and n.get("bounds")
    for _ in range(8):
        before = where()
        time.sleep(1.5)
        if before and before == where(): break
        if not before: adb("input swipe 300 1600 300 1000 600")
    shot("24-places")
    tap("Your Mac's files", exact=True)
    tap("anna", exact=True)
    time.sleep(3)
    # Android has a button with this name above the files.
    tap_node(max((n for n in nodes() if n.get("text") == "Documents"), key=top))
    wait("the files in Android's own list", lambda: find("Hello.txt") is not None)
    shot("25-android-files")
    for _ in range(4): adb("input keyevent KEYCODE_BACK"); time.sleep(0.5)
    post("/files", b"off")
    wait("the Mac to disappear", lambda: "Test Mac" not in adb(f"su 0 content query --uri content://{PKG}.mac/root"))
    print("ok  the Mac is a place in Android's Files app, until it's turned off there")


def bounds(n): return list(map(int, re.findall(r"\d+", n.get("bounds"))))
def inputs(k, **match): return said("input", k=k, **match)


def trackpad():
    """The phone as the Mac's trackpad and keyboard."""
    open_app()
    tap("Mac", exact=True)
    to_top()
    tap("Trackpad and keyboard", scroll=True, exact=True)
    wait("the phone to ask for control", lambda: said("control-start"))
    tell(t="control", on=True, allowed=False)
    wait("the hint about permission", lambda: find("Follow the steps in the window on your Mac") is not None)
    tell(t="control", on=True, allowed=True)
    wait("the hints", lambda: find("Tap to click") is not None)
    shot("11-trackpad")
    adb("input swipe 300 900 700 900 400")
    wait("the pointer to move", lambda: inputs("move"))
    time.sleep(1)
    x, y = (sum(m[k] for m in inputs("move")) for k in "xy")
    if x < 100 or abs(y) > 20 or inputs("button"): fail(f"a slide moved the pointer by {x}, {y}, {inputs('button')}")
    adb("input tap 500 900")
    wait("a click", lambda: [m["on"] for m in inputs("button", b="left")] == [True, False])
    tap_desc("Keyboard")
    time.sleep(3)
    adb("input text hey")
    wait("the text", lambda: "".join(m["s"] for m in inputs("text")) == "hey")
    adb("input keyevent KEYCODE_DEL")
    wait("Delete", lambda: inputs("key", key="delete"))
    shot("12-keyboard")
    tap_desc("Command"); time.sleep(0.5)
    adb("input text c")
    wait("a shortcut", lambda: inputs("key", key="c", mods=["cmd"]))
    tap_desc("Escape")
    wait("Escape without the used modifier", lambda: inputs("key", key="escape", mods=[]))
    adb("input keyevent KEYCODE_BACK"); time.sleep(1.5)
    adb("input keyevent KEYCODE_BACK")
    wait("control to end", lambda: said("control-stop"))
    print("ok  the phone moves, clicks and types on the Mac")


def tap_desc(what):
    tap_node(wait(f"'{what}'", lambda: next((n for n in nodes() if n.get("content-desc") == what), None)))


def controlled():
    """The Mac's trackpad and keyboard on the phone. uiautomator stops accessibility services while it looks,
    so everything is looked up before the Mac starts and checked after it's done."""
    density = int(re.findall(r"\d+", adb("wm density"))[-1]) / 160
    states = lambda **m: said("touch-state", **m)

    def begin():
        n = len(states(on=True))
        tell(t="touch-start")
        wait("the phone to be under control", lambda: len(states(on=True)) > n)
        tell(t="touch", k="move", x=-5000, y=-5000)

    def point(n, dy=0):
        x1, y1, x2, y2 = bounds(n)
        tell(t="touch", k="move", x=-5000, y=-5000)
        tell(t="touch", k="move", x=(x1 + x2) / 2 / density, y=((y1 + y2) / 2 + dy) / density)

    def click(): tell(t="touch", k="button", b="left", on=True); tell(t="touch", k="button", b="left", on=False)

    open_app()
    tap("Mac", exact=True)
    photos = find("Photos", exact=True)
    tell(t="touch-start")
    wait("the phone to say it isn't allowed", lambda: states(on=False, allowed=False))
    adb("cmd statusbar expand-notifications")
    wait("the question", lambda: find("control this phone?") is not None)
    shot("13-control-question")
    adb("cmd statusbar collapse")
    adb(f"settings put secure enabled_accessibility_services {PKG}/{PKG}.control.PhoneControlService; settings put secure accessibility_enabled 1")
    wait("control to start once it's allowed", lambda: states(on=True))
    begin(); point(photos)
    time.sleep(0.5); shot("14-pointer"); click(); time.sleep(2)
    if find("Sync now", exact=True) is None: fail("a click didn't open the Photos tab")
    print("ok  the Mac's pointer taps where it points")

    adb("am start -W -a android.settings.SETTINGS")
    time.sleep(3)
    before = [n.get("text") for n in nodes() if n.get("text")]
    begin()
    tell(t="touch", k="move", x=200, y=500)
    tell(t="touch", k="scroll", p="begin", x=0, y=0)
    for _ in range(25): tell(t="touch", k="scroll", p="move", x=0, y=-14); time.sleep(0.016)
    tell(t="touch", k="scroll", p="end", x=0, y=0)
    time.sleep(2)
    after = [n.get("text") for n in nodes() if n.get("text")]
    if before == after: fail(f"scrolling did nothing: {before}")
    begin(); tell(t="touch", k="do", do="home"); time.sleep(2)
    if "com.android.settings" in adb("dumpsys activity activities | grep -i topResumedActivity"): fail("Home did nothing")
    print("ok  scrolling and Home")

    key = message_from("5550001")
    # With another app's name, so only the notification itself can open Messages.
    begin(); tell(t="note-open", key=key, pkg="com.android.settings")
    wait("the notification to open", lambda: "messaging" in in_front())
    begin(); tell(t="note-open", key="gone", pkg="com.android.settings"); time.sleep(3)
    if "com.android.settings" not in in_front(): fail(f"the app of a closed notification should open: {in_front()}")
    print("ok  the Mac opens a notification here while it has control")

    open_app()
    tap("Mac", exact=True)
    tap("Set up clipboard sync", scroll=True)
    time.sleep(12)  # it looks for Macs first, and what it finds moves the field
    find_scrolling("Or type the Mac")
    adb("input swipe 500 1500 500 1100 300"); time.sleep(1)
    field = find("Or type the Mac")
    begin(); point(field); click(); time.sleep(2.5)
    shot("15-typing")
    for c in ("héllo", "xy"): tell(t="touch", k="text", s=c)
    tell(t="touch", k="key", key="delete")
    tell(t="touch", k="key", key="left"); tell(t="touch", k="text", s="-")
    time.sleep(2)
    typed = [n.get("text") for n in nodes() if n.get("class") == "android.widget.EditText"]
    if typed != ["héllo-x"]:
        begin()
        for m in (dict(k="key", key="left"), dict(k="key", key="left"), dict(k="text", s="+")): tell(t="touch", **m); time.sleep(1)
        slowly = [n.get("text") for n in nodes() if n.get("class") == "android.widget.EditText"]
        fail(f"typing gave {typed}, and two slow arrows and a + after that {slowly}")
    begin(); tell(t="touch-stop"); time.sleep(1)
    if "mInputShown=true" in adb("dumpsys input_method"): adb("input keyevent KEYCODE_BACK")  # the phone's keyboard is back, over the tabs
    adb("settings delete secure enabled_accessibility_services")
    print("ok  typing from the Mac, with accents, Delete and arrows")


def color(x, y):
    """Of one point on the screen, x and y as fractions."""
    from PIL import Image
    import io
    i = Image.open(io.BytesIO(subprocess.run(["adb", "exec-out", "screencap", "-p"], stdout=subprocess.PIPE).stdout)).convert("RGB")
    return i.getpixel((int(i.width * x), int(i.height * y)))


def mac_screen():
    """The Mac's screen on the phone: a picture that's red on the left and blue on the right."""
    open_app()
    tap("Mac", exact=True)
    to_top()
    tap("Your Mac's screen", scroll=True, exact=True)
    wait("the phone to ask for the picture", lambda: said("mac-screen-start"))
    tell(t="control", on=True, allowed=True)
    tell(t="mac-screen", on=True, allowed=False)
    wait("the hint about permission", lambda: find("Follow the steps in the window on your Mac") is not None)
    if len(said("mac-screen-start")) != 1: fail("the phone asked for the picture more than once")
    tap("Try again", exact=True)
    wait("the phone to ask again", lambda: len(said("mac-screen-start")) == 2)
    tell(t="mac-screen", on=True, allowed=True, id="mac-screen", displays=2, x=0.5, y=0.5)
    x1, y1, x2, y2 = bounds(wait("the picture's place", lambda: next((n for n in nodes() if n.get("content-desc") == "Your Mac's screen"), None)))
    w, h = map(int, re.findall(r"\d+", adb("wm size"))[-2:])
    middle = (y1 + y2) / 2 / h
    def red_and_blue():
        a, b = color(0.25, middle), color(0.75, middle)
        return a[0] > 180 and a[2] < 110 and b[2] > 180 and b[0] < 110
    wait("the picture", red_and_blue)
    shot("16-mac-screen")
    wait("the phone to confirm pictures", lambda: mac()["seen"] > 30)
    # The glass is a trackpad: a tap clicks where the pointer is, a slide moves it from there.
    before = len(said("input"))
    def new(k, **match): return [m for m in said("input")[before:] if m["k"] == k and all(m.get(a) == b for a, b in match.items())]
    x, y = w // 4, (y1 + y2) // 2
    adb(f"input tap {x} {y}")
    wait("a click", lambda: new("button", b="left", on=False))
    to = new("to")[-1]
    if (to["x"], to["y"]) != (0.5, 0.5): fail(f"the tap moved the pointer to {to}")
    time.sleep(1)
    adb(f"input swipe {x} {y} {x + w // 6} {y} 300")
    wait("the pointer to move", lambda: new("to")[-1]["x"] > 0.55)
    time.sleep(1)
    to, buttons = new("to")[-1], len(new("button"))
    if abs(to["y"] - 0.5) > 0.03 or buttons != 2: fail(f"a slide moved the pointer to {to}, with {buttons} button messages")
    # Holding still first drags.
    adb(f"input motionevent DOWN {x} {y}"); time.sleep(0.8)
    for i in range(1, 5): adb(f"input motionevent MOVE {x + i * w // 40} {y}")
    adb(f"input motionevent UP {x + w // 10} {y}")
    wait("the drag to end", lambda: new("button", drag=True, on=False))
    kinds = [m["k"] + str(m.get("on", "")) for m in said("input")[before:]]
    drag = kinds[len(kinds) - 1 - kinds[::-1].index("buttonTrue"):]
    if drag[-1] != "buttonFalse" or "to" not in drag: fail(f"the drag went {drag}")
    if new("to")[-1]["x"] <= to["x"]: fail("the drag didn't move the pointer")
    stops = len(said("mac-screen-stop"))
    tap_desc("Full screen")
    def size(): return map(int, re.findall(r"\d+", adb("wm size"))[-2:])
    def filled():
        n = next((n for n in nodes() if n.get("content-desc") == "Your Mac's screen"), None)
        if n is None or find("Next display") is not None: return False
        a = bounds(n)
        return a[2] - a[0] == max(size()) and a[3] - a[1] == min(size())
    wait("only the picture, on its side", filled)
    shot("16-full-screen")
    adb("input keyevent KEYCODE_BACK")
    wait("the controls to come back", lambda: find("Next display") is not None)
    if len(said("mac-screen-stop")) != stops: fail("leaving full screen stopped the picture")
    # Nobody sees it while the phone is locked.
    starts = len(said("mac-screen-start"))
    adb("input keyevent KEYCODE_SLEEP")
    wait("the picture to stop while the phone sleeps", lambda: len(said("mac-screen-stop")) > stops)
    adb("input keyevent KEYCODE_WAKEUP"); time.sleep(1); adb("wm dismiss-keyguard")
    wait("the phone to ask again", lambda: len(said("mac-screen-start")) > starts)
    tell(t="mac-screen", on=True, allowed=True, id="mac-screen", displays=2, x=0.5, y=0.5)
    wait("the picture to come back", red_and_blue)
    stops = len(said("mac-screen-stop"))
    tap("Next display", exact=True)
    wait("the other display", lambda: said("mac-screen-next"))
    adb("input keyevent KEYCODE_BACK")
    wait("the picture to stop", lambda: len(said("mac-screen-stop")) > stops)
    print("ok  the Mac's screen shows on the phone, also full screen, with the glass as its trackpad")


def second_display():
    """This phone as a display of its own for the Mac. The stand-in shows the same picture for it."""
    open_app()
    tap("Mac", exact=True)
    to_top()
    begun, stops = len(said("mac-screen-start")), len(said("mac-screen-stop"))
    starts = lambda: said("mac-screen-start")[begun:]
    ended = lambda **m: [x for x in said("mac-screen-stop")[stops:] if x.get("keep", False) == m["keep"]]
    tap("Second display for your Mac", scroll=True, exact=True)
    wait("the phone to ask for a display", starts)
    w, h = sorted(map(int, re.findall(r"\d+", adb("wm size"))[-2:]))[::-1]
    ask = starts()[0]
    if (ask.get("extra"), ask["w"], ask["h"], ask["tall"], ask["pointer"]) != (True, w, h, 720, False): fail(f"the phone asked for {ask}")
    tell(t="control", on=True, allowed=True)
    tell(t="mac-screen", on=True, allowed=True, extra=True, waiting=True)
    wait("the hint about the Mac's question", lambda: find("choose Extend there") is not None)
    points = 1600
    def answer(): tell(t="mac-screen", on=True, allowed=True, extra=True, id="mac-screen", displays=1, wide=points)
    answer()
    # Full screen from the start. The picture is 640x400, so it has room on both sides.
    side = h * 640 / 400
    left = (w - side) / 2
    def shows(): return color(0.5 - side / w / 4, 0.5)[0] > 180 and color(0.5 + side / w / 4, 0.5)[2] > 180
    wait("the picture, filling the height", shows)
    shot("19-second-display")
    before = len(said("input"))
    def new(k, **match): return [m for m in said("input")[before:] if m["k"] == k and all(m.get(a) == b for a, b in match.items())]
    x, y = int(left + side / 4), int(h * 0.6)
    adb(f"input tap {x} {y}")
    wait("a click", lambda: new("button", b="left", on=False))
    to = new("to")[-1]
    if abs(to["x"] - 0.25) > 0.01 or abs(to["y"] - 0.6) > 0.01: fail(f"the tap was at 0.25, 0.6 but went to {to}")
    time.sleep(1)
    adb(f"input swipe {x} {y} {x} {y - h // 4} 400")
    wait("the slide to scroll", lambda: new("scroll", p="end"))
    far = sum(m["y"] for m in new("scroll", p="move")) * 1.8  # what the Mac makes of it, in its points
    if not -1.1 < far / (h / 4 * points / side) < -0.7: fail(f"a slide over a quarter of the screen scrolled {far} points")
    if len(new("button")) != 2: fail("a slide pressed the button")
    x2 = int(left + side * 0.75)
    adb(f"input motionevent DOWN {x} {y}"); time.sleep(0.8)
    for i in range(1, 5): adb(f"input motionevent MOVE {x + (x2 - x) * i // 4} {y}")
    adb(f"input motionevent UP {x2} {y}")
    wait("the drag to end", lambda: new("button", drag=True, on=False))
    to = new("to")[-1]
    if abs(to["x"] - 0.75) > 0.01: fail(f"the drag ended at 0.75 but went to {to}")
    # Locked, the Mac keeps the display for a while.
    n = len(starts())
    adb("input keyevent KEYCODE_SLEEP")
    wait("the picture to stop while the phone sleeps", lambda: ended(keep=True))
    adb("input keyevent KEYCODE_WAKEUP"); time.sleep(1); adb("wm dismiss-keyguard")
    wait("the phone to ask again", lambda: len(starts()) > n)
    if ended(keep=False): fail("a locked phone gave up its display")
    answer()
    wait("the picture to come back", shows)
    adb("input keyevent KEYCODE_BACK")
    wait("the controls", lambda: find("Size", exact=True) is not None)
    n = len(starts())
    tap("Size", exact=True); time.sleep(1)
    shot("19-second-display-size")
    tap("More space", exact=True)
    wait("the phone to ask for another size", lambda: len(starts()) > n)
    if starts()[-1]["tall"] != 900: fail(f"more space gave {starts()[-1]}")
    tell(t="mac-screen", on=True, allowed=True, id="mac-screen", displays=2)  # as an older Mac answers
    wait("the hint to update the Mac", lambda: find("needs the newest DroidDrop") is not None)
    adb("input keyevent KEYCODE_BACK")
    wait("the display to go", lambda: ended(keep=False))
    print("ok  the phone is a second display with a touchscreen, and gives it back when it's closed")


def phone_screen():
    """This screen on the Mac. Android's own question is answered like a person would."""
    adb("input keyevent KEYCODE_HOME")
    key = message_from("5550002")
    tell(t="screen-ask", id="phone-screen", note=key, pkg="com.android.settings")
    time.sleep(2)
    adb("cmd statusbar expand-notifications")
    wait("the question", lambda: find("Show this screen on Test Mac?") is not None)
    tap("Show this screen on Test Mac?")
    time.sleep(3)
    shot("17-screen-question")
    def yes():
        all = nodes()
        return next(iter([n for n in all if n.get("text") in ("Share screen", "Start", "Start now")] or
                         [n for n in all if (n.get("resource-id") or "").endswith("id/button1")]), None)
    tap_node(wait("the button in Android's question", yes))
    wait("video", lambda: (mac()["screen"] or {}).get("pictures", 0) > 3)
    wait("the clicked notification to open", lambda: "messaging" in in_front())
    shot("18-note-opened")
    adb("am start -W -a android.settings.SETTINGS"); time.sleep(2)  # the home screen doesn't turn
    adb("settings put system accelerometer_rotation 0; settings put system user_rotation 1")
    wait("video of the turned screen", lambda: len(mac()["screen"]["formats"]) > 1)
    formats = mac()["screen"]["formats"]
    if not (formats[0][0] < formats[0][1] and formats[-1][0] > formats[-1][1]): fail(f"wrong shapes: {formats}")
    adb("settings put system user_rotation 0")
    wait("it turning back", lambda: mac()["screen"]["formats"][-1][0] < mac()["screen"]["formats"][-1][1])
    tell(t="screen-stop")
    wait("the video to stop", lambda: not mac()["screen"]["open"])
    wait("the phone to say so", lambda: said("screen-off"))
    print(f"ok  the phone's screen goes to the Mac, {mac()['screen']['pictures']} pictures, and turns along")


def phone_screen_allowed():
    """Once the person has allowed it with adb, Android doesn't ask about the screen anymore."""
    adb(f"appops set {PKG} PROJECT_MEDIA allow")
    def shows(name):
        wait("video", lambda: (mac()["screen"] or {}).get("open") and mac()["screen"]["pictures"] > 3)
        wait("the clicked notification to open", lambda: "messaging" in in_front())
        shot(f"19-{name}")
        tell(t="screen-stop")
        wait("the video to stop", lambda: not mac()["screen"]["open"])
        time.sleep(2)
        adb("input keyevent KEYCODE_HOME")
    adb(f"settings put secure enabled_accessibility_services {PKG}/{PKG}.control.PhoneControlService; settings put secure accessibility_enabled 1")
    for n in (1, 2):
        key = message_from(f"555000{n + 2}")
        time.sleep(3)  # looking at the screen stopped the accessibility service for a moment
        tell(t="screen-ask", id="phone-screen", note=key, pkg="com.android.settings")
        shows(f"control-{n}")
    print("ok  with the permission from adb, a notification opens on the Mac without a tap on the phone, every time")
    adb("settings delete secure enabled_accessibility_services")
    key = message_from("5550005")
    tell(t="screen-ask", id="phone-screen", note=key, pkg="com.android.settings")
    time.sleep(2)
    adb("cmd statusbar expand-notifications")
    wait("the question", lambda: find("Show this screen on Test Mac?") is not None)
    tap("Show this screen on Test Mac?")
    shows("tap")
    adb(f"appops set {PKG} PROJECT_MEDIA default")
    print("ok  without Control from your Mac, only DroidDrop's own question is left")


def calendars():
    """Turned on by the person, then read and written by the Mac. In a calendar of its own, that only exists on this phone."""
    def ask(t, **m):
        tell(t=t, id=f"c{time.time()}", **m)
        ask.n = getattr(ask, "n", 0) + 1
        return wait(f"the answer to {t}", lambda: said("cal-answer")[ask.n - 1:])[0]
    if any(m["on"] for m in said("cal-state")) or not said("cal-state"): fail("calendars should be off until the person turns them on")
    if "turned off" not in ask("cal-list").get("error", ""): fail("the calendars could be read without permission")
    open_app(); time.sleep(1)
    tap("Mac", exact=True); to_top()
    tap("Calendars on your Mac", scroll=True)
    wait("Android's question", lambda: find("Allow", exact=True) is not None)
    shot("19-calendar-ask")
    tap("Allow", exact=True)
    wait("the Mac to hear that it's on", lambda: said("cal-state", on=True))
    shot("20-calendar-on")
    made = json.loads(ask("cal-new", name="From Mac")["payload"])
    start = int(time.time()) // 86400 * 86400_000 + 9 * 3600_000
    window = {"from": start - 30 * 86400_000, "to": start + 90 * 86400_000}
    event = {"id": "x", "cal": "x", "title": "Dentist é", "place": "Main St 1", "start": start, "end": start + 3600_000, "zone": "Europe/Amsterdam", "alerts": [15]}
    before = len(said("cal-changed"))
    added = json.loads(ask("cal-add", event=event, cal=made["id"], **window)["payload"])
    def read(): return [e for e in map(json.loads, ask("cal-read", ids=[], **window)["payload"].splitlines()) if e["cal"] == made["id"]]
    if read() != [added] or added["title"] != "Dentist é" or added["start"] != start: fail(f"the event isn't as it was sent: {added}")
    wait("the phone to say that something changed", lambda: len(said("cal-changed")) > before)
    changed = ask("cal-change", event=dict(added, title="Dentist, 2nd"), fields=["title"], without=[], **window)
    if json.loads(changed["payload"])["title"] != "Dentist, 2nd": fail(f"the change: {changed}")
    if "nothing was deleted" not in ask("cal-remove", event=added).get("error", ""): fail("deleted something else than the person saw")
    if "error" in ask("cal-remove", event=read()[0]) or read(): fail("deleting a duplicate")
    tap("Calendars on your Mac", scroll=True)
    wait("the Mac to hear that it's off", lambda: not said("cal-state")[-1]["on"])
    print("ok  the Mac can read and add to the calendars, once the person turned it on")


def cable():
    """adb is the cable here, as it is for a phone that allows USB debugging. The other way needs a real USB port."""
    import cable_peer
    token = re.search(r'name="token">([^<]+)', adb(f"run-as {PKG} cat shared_prefs/photosync.xml")).group(1)
    ports = {"photos": 8765, "link": 8768}
    def plug_in(tokens):
        c = cable_peer.Cable(cable_peer.through_adb(), ports, tokens, name="Test Mac")
        if not c.up.wait(10): fail("the phone didn't answer over the cable")
        return c
    def offline(on): adb(f"cmd connectivity airplane-mode {'enable' if on else 'disable'}")
    def works(what):
        n = len(said("status"))
        level = 30 + n % 50
        adb(f"dumpsys battery unplug; dumpsys battery set level {level}")
        wait(what, lambda: mac()["online"] and said("status", battery=level), 60)

    def show_connection():
        """The row that says how it's connected is below the Mac's details."""
        to_top()
        find_scrolling("Connection")
        adb("input swipe 500 1400 500 1100 1000")  # what's under its name too
        time.sleep(1)

    open_app(); tap("Mac", exact=True)
    wait("the connection over Wi-Fi", lambda: mac()["online"])
    show_connection()
    wait("the app to say it's connected", lambda: find("Connected", exact=True) is not None)
    c = plug_in([token])
    wait("the app to say it uses the cable", lambda: find("Connected with a cable") is not None)
    shot("24-cable")
    works("the battery level over the cable")
    print("ok  moves to the cable when it's plugged in")

    offline(True)
    time.sleep(5)
    works("the phone without Wi-Fi")
    data = os.urandom(20_000_000)
    n, before, start = len(said("file-ok")), c.sent, time.time()
    post("/file?cable.bin", data)
    wait("the phone to confirm the file", lambda: len(said("file-ok")) > n, 60)
    print(f"    20 MB in {time.time() - start:.1f} s")
    if c.sent - before < len(data): fail("the file didn't go over the cable")
    if adb("sha256sum /sdcard/Download/DroidDrop/cable.bin").split(" ")[0] != hashlib.sha256(data).hexdigest(): fail("the file differs")
    def sync_photo(name):
        # On Android 14, a picture that adb's screencap is still writing can end up in the library without its size, and stay
        # that way. DroidDrop rightly leaves such a file alone, so then this takes another one, like a person would.
        for i in range(4):
            photo = f"{i}-{name}"
            adb(f"mkdir -p /sdcard/DCIM/Camera; screencap -p /sdcard/DCIM/Camera/{photo}")
            adb(f"content call --uri content://media/ --method scan_file --arg /sdcard/DCIM/Camera/{photo}")
            row = wait("Android to know the photo", lambda: [l for l in adb(
                "content query --uri content://media/external/images/media --projection _display_name:_size:is_pending").splitlines() if photo in l])
            tap("Photos", exact=True)
            for _ in range(2):  # a sync that was already going may have looked before the photo was there
                tap("Sync now", scroll=True, exact=True)
                for _ in range(15):
                    time.sleep(1)
                    if photo in json.load(urllib.request.urlopen("http://127.0.0.1:8765/_test/stats", timeout=5))["files"]: return
            print("    Android says:", row)
        fail(f"{name} didn't reach the Mac")
    sync_photo("overcable.png")
    print("ok  files and photos go over the cable, without any network")

    offline(False)
    time.sleep(8)
    c.pull()
    tap("Mac", exact=True); show_connection()
    wait("the app to say it's connected without the cable", lambda: find("Connected", exact=True) is not None, 60)
    works("the phone over Wi-Fi again")
    print("ok  goes on over Wi-Fi when it's pulled")

    # In and out while files are on their way, both ways. What was going on doesn't start over.
    wait("a quiet moment", lambda: mac()["online"])
    before, copies = mac(), []
    adb("dd if=/dev/urandom of=/sdcard/Download/tomac.bin bs=1000000 count=60 2>/dev/null; content call --uri content://media/ --method scan_file --arg /sdcard/Download/tomac.bin")
    row = wait("the file in the library", lambda: re.findall(r"_id=(\d+)", adb(
        "content query --uri content://media/external/file --projection _id:_display_name --where \"_display_name='tomac.bin'\"")))
    n, data = len(said("file-ok")), os.urandom(120_000_000)
    sending = threading.Thread(target=lambda: copies.append(post("/file?switching.bin", data))); sending.start()
    adb(f"am start -W -a android.intent.action.SEND -t application/octet-stream --grant-read-uri-permission --eu android.intent.extra.STREAM content://media/external/file/{row[0]} -n {PKG}/.link.LinkShareActivity")
    switches = 0
    while switches < 8 or (len(said("file-ok")) == n or "tomac.bin" not in mac()["files"]):
        if switches > 40: fail(f"the files didn't arrive: {mac()['files']}, {len(said('file-ok')) - n}")
        c = plug_in([token]); time.sleep(1); c.pull(); time.sleep(1)
        switches += 1
    sending.join()
    if adb("sha256sum /sdcard/Download/DroidDrop/switching.bin").split(" ")[0] != hashlib.sha256(data).hexdigest(): fail("the file from the Mac differs")
    if adb("sha256sum /sdcard/Download/tomac.bin").split(" ")[0] != hashlib.sha256(open(f"{RECEIVED}/tomac.bin", "rb").read()).hexdigest(): fail("the file from the phone differs")
    now = mac()
    if now["connects"] != before["connects"]: fail(f"it connected again {now['connects'] - before['connects']} times")
    if now["ways"] - before["ways"] < 2 * switches: fail(f"{switches} times in and out, but only {now['ways'] - before['ways']} other ways")
    adb("rm /sdcard/Download/tomac.bin /sdcard/Download/DroidDrop/switching.bin")
    print(f"ok  files go on while the cable goes in and out {switches} times")

    # Someone else's Mac: it gets no photos and can't pretend.
    other = plug_in(["another token"])
    time.sleep(4)
    opened = []
    begin = other._begin
    other._begin = lambda sid, s: (opened.append(s.getpeername()[1]), begin(sid, s))
    sync_photo("second.png")
    if 8765 in opened: fail("photos went to a Mac that isn't this phone's")
    other.pull()
    print("ok  photos only go to the paired Mac")
    adb("dumpsys battery reset")


def bluetooth():
    """An emulator has no Mac nearby. In the debug build, a socket stands in for Bluetooth (TestRadio.kt), and adb leads it here."""
    import cable_peer, socket
    door = socket.create_server(("127.0.0.1", 9100))
    def serve():
        while True: cable_peer.Cable(door.accept()[0], {"link": 8768})
    threading.Thread(target=serve, daemon=True).start()
    subprocess.run(["adb", "reverse", "tcp:9100", "tcp:9100"], check=True, capture_output=True)
    def radio(port): adb(f"am broadcast -n {PKG}/.cable.TestRadio --ei port {port}")
    for p in ("BLUETOOTH_SCAN", "BLUETOOTH_CONNECT"): adb(f"pm grant {PKG} android.permission.{p}")
    open_app(); tap("Mac", exact=True)
    wait("the phone to be connected", lambda: mac()["online"])
    radio(9100)
    to_top()
    tap("Bluetooth as a backup", scroll=True, exact=True)
    wait("the Mac to hear that Bluetooth is on", lambda: said("bluetooth", on=True))
    wait("the app to say it's ready", lambda: find("Ready for when there's no Wi-Fi") is not None)
    shot("25-bluetooth")
    if mac()["way"]: fail("it uses Bluetooth while there's a network")

    adb("cmd connectivity airplane-mode enable")
    start = time.time()
    wait("the connection by Bluetooth", lambda: mac()["online"] and mac()["way"] == "bluetooth", 90)
    print(f"    {time.time() - start:.0f} s after the network was gone")
    adb("dumpsys battery unplug; dumpsys battery set level 77")
    wait("the battery level by Bluetooth", lambda: said("status", battery=77))
    adb("cmd notification post -t Bea near1 'No Wi-Fi here'")
    wait("a notification by Bluetooth", lambda: said("note", title="Bea"))
    wait("the app to say how it's connected", lambda: find("Connected by Bluetooth") is not None)
    shot("26-by-bluetooth")
    data = os.urandom(200_000)
    n = len(said("file-ok"))
    post("/file?near.bin", data)
    wait("the phone to confirm the file", lambda: len(said("file-ok")) > n)
    if adb("sha256sum /sdcard/Download/DroidDrop/near.bin").split(" ")[0] != hashlib.sha256(data).hexdigest(): fail("the file differs")
    find_scrolling("Too much for Bluetooth")
    shot("27-too-slow")
    print("ok  goes on by Bluetooth without any network")

    def share_video(name, size):
        adb(f"dd if=/dev/urandom of=/sdcard/Movies/{name} bs={size} count=1 2>/dev/null; content call --uri content://media/ --method scan_file --arg /sdcard/Movies/{name}")
        row = wait("the file in the library", lambda: re.findall(r"_id=(\d+)", adb(
            f"content query --uri content://media/external/video/media --projection _id:_display_name --where \"_display_name='{name}'\"")))
        adb(f"am start -W -a android.intent.action.SEND -t video/mp4 --grant-read-uri-permission --eu android.intent.extra.STREAM content://media/external/video/media/{row[0]} -n {PKG}/.link.LinkShareActivity")
        wait("the question about Bluetooth", lambda: find("Send by Bluetooth?") is not None)
    share_video("waits.mp4", 3_000_000)
    shot("28-ask")
    tap("Wait for Wi-Fi", exact=True)
    time.sleep(5)
    if "waits.mp4" in mac()["files"]: fail("it went by Bluetooth though it should wait")
    share_video("anyway.mp4", 1_200_000)
    tap("Send anyway", exact=True)
    wait("the file that goes anyway", lambda: "anyway.mp4" in mac()["files"], 90)
    if "waits.mp4" in mac()["files"]: fail("the waiting file went along")
    print("ok  a large file asks first over Bluetooth")

    adb("cmd connectivity airplane-mode disable")
    wait("the phone to go back to the network", lambda: mac()["online"] and not mac()["way"], 90)
    wait("the file that waited", lambda: "waits.mp4" in mac()["files"], 90)
    adb("rm /sdcard/Movies/waits.mp4 /sdcard/Movies/anyway.mp4")
    to_top(); find_scrolling("Connection")
    wait("the app to say so", lambda: find("Connected by Bluetooth") is None)
    adb("dumpsys battery set level 78")
    wait("the battery level over the network", lambda: said("status", battery=78))
    adb("dumpsys battery reset")
    radio(0)
    print("ok  and back over the network by itself")


def hotspot():
    """This phone is only on mobile data, and the Mac joins its hotspot a while after that started."""
    def root(command):
        out = subprocess.run(["adb", "shell", f"su 0 sh -c '{command}'"], capture_output=True, text=True)
        if out.returncode: fail(f"{command}: {out.stdout}{out.stderr}")
    wait("the phone to be connected", lambda: mac()["online"], 60)
    adb("svc data enable; svc wifi disable")
    wait("mobile data", lambda: "CELLULAR" in adb("dumpsys connectivity | grep -A3 'Active default network'; dumpsys connectivity | grep 'NetworkAgentInfo'"), 40)
    root("ip link add ap7 type dummy; ip addr add 192.168.77.1/24 dev ap7; ip link set ap7 up")
    post("/drop")
    time.sleep(50)
    if mac()["online"]: fail("it still uses the address from another network")
    # The Mac's place on the hotspot leads to this computer.
    root("iptables -t nat -A OUTPUT -d 192.168.77.5 -p tcp -j DNAT --to-destination 10.0.2.2; iptables -t nat -A POSTROUTING -d 10.0.2.2 -j MASQUERADE")
    start = time.time()
    try: wait("the phone to find the Mac on its hotspot", lambda: mac()["online"], 45)
    except SystemExit:
        print(adb("logcat -d -s Link:V | tail -15"), adb("ip -4 addr; dumpsys connectivity | grep NetworkAgentInfo | cut -c1-300"))
        raise
    # The Mac sees the connection a moment before the phone has saved the address.
    wait("the phone to remember the hotspot's address", lambda: "192.168.77.5" in adb(f"run-as {PKG} cat shared_prefs/photosync.xml"), 15)
    print(f"ok  finds the Mac on its hotspot without Wi-Fi, {time.time() - start:.0f} s after it joined")
    adb("svc wifi enable"); time.sleep(8)


def update():
    """Installing over the app, as the Update button does, keeps the pairing."""
    before = len(said("status"))
    subprocess.run(["adb", "install", "-r", sys.argv[3]], check=True, capture_output=True)
    open_app()
    wait("the phone to be back after the update", lambda: mac()["online"] and len(said("status")) > before, 60)
    time.sleep(3)
    tap("Photos", exact=True)  # Android may bring back the tab that was open
    time.sleep(1)
    if find("Sync now", exact=True) is None: fail("the app lost its pairing")
    wait("the newer version on GitHub to be offered", lambda: find("is ready") is not None and find("Update", exact=True) is not None)
    print("ok  an update keeps the settings and the paired Mac")


# Every part runs, so one failure doesn't hide the next.
failed = []
for part in (battery, mac_notes, notifications, apps, media, alarms, ringing, lock, files, sending, storage, mac_files, trackpad, controlled, mac_screen, second_display, phone_screen, phone_screen_allowed, calendars, cable, bluetooth, hotspot, update):
    try: part()
    except (SystemExit, Exception) as e:
        failed.append(part.__name__)
        print(f"{part.__name__}: {e!r}", flush=True)
        adb("cmd connectivity airplane-mode disable")  # the cable's part may have stopped without a network
        adb("settings delete secure enabled_accessibility_services")  # or the Mac still controls the phone in the next part
        post("/away", b"off"); post("/slow", b"0")
        adb("svc wifi enable; cmd statusbar collapse; input keyevent KEYCODE_BACK")  # out of the Mac's screen, which has no tabs
        try: open_app(); tap("Mac", exact=True)  # where the next part starts
        except SystemExit as e: print(f"after {part.__name__}: {e!r}", flush=True)
open_app()
time.sleep(2)
shot("10-app")
if failed: raise SystemExit("FAILED parts: " + ", ".join(failed))
print("ALL PASSED")
