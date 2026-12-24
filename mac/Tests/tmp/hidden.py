import os, sys, re, subprocess, time, plistlib
src = open("mac/Tests/link/icon_test.py").read()
i, j = src.index("places = {}"), src.index("def fail(")
import base64, Quartz, Vision
from Foundation import NSURL
shots = os.path.abspath(sys.argv[1]); os.makedirs(shots, exist_ok=True)
exec(src[i:j])
A = os.path.abspath(sys.argv[2]); B = A + "/Contents/MacOS/Hid"
def run(mode): return subprocess.Popen([B, mode])
def sh(c): r = subprocess.run(c, shell=True, capture_output=True, text=True); print("$", c, "->", (r.stdout + r.stderr).strip()[:1500], flush=True)
p = run("ask"); time.sleep(5)
mouse(*MIDDLE, click=False); time.sleep(1); words("ask")
mouse(*next((at for t, at in places.items() if t.startswith("Options")), OPTIONS)); time.sleep(1); words("options")
key(125); time.sleep(0.3); key(36); time.sleep(3); print("asked", p.poll())
mouse(WIDTH / 2, 500, click=False)
def try_all(name):
    for mode in ("without", "with"):
        run(mode); time.sleep(3); words(f"{name}-{mode}"); time.sleep(8)
try_all("normal")
sh("defaults read com.apple.ncprefs | grep -v bookmark | head -60")
for v in (1, 2, 3):
    sh(f"defaults write com.apple.ncprefs content_visibility -int {v}")
    d = plistlib.loads(subprocess.run("defaults export com.apple.ncprefs -", shell=True, capture_output=True).stdout)
    for a in d.get("apps", []):
        if a.get("bundle-id") == "com.example.hid": a["content_visibility"] = v; print("entry", {k: x for k, x in a.items() if k != "req"})
    subprocess.run("defaults import com.apple.ncprefs -", shell=True, input=plistlib.dumps(d))
    sh("killall cfprefsd usernoted NotificationCenter"); time.sleep(6)
    try_all(f"visibility{v}")
