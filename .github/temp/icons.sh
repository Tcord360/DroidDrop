#!/bin/bash
# Prototype: one helper app "Gmail" with its own icon.
set -x
sw_vers; which codesign iconutil
F="$HOME/Library/Application Support/Proto/gmail"; mkdir -p "$F/in" "$F/Gmail.app/Contents/MacOS" "$F/Gmail.app/Contents/Resources"
swiftc -O mac/NoteApp/main.swift -o "$F/Gmail.app/Contents/MacOS/NoteApp" || exit 1
python3 -m venv v && v/bin/pip -q install pillow
v/bin/python - "$F/Gmail.app/Contents/Resources" <<'P'
import sys,struct,io
from PIL import Image,ImageDraw
def png(n):
    i=Image.new("RGBA",(n,n)); d=ImageDraw.Draw(i); m=n*0.1
    d.rounded_rectangle((m,m,n-m,n-m),radius=n*0.18,fill=(255,255,255,255)); d.polygon([(n*.25,n*.35),(n*.5,n*.55),(n*.75,n*.35),(n*.75,n*.7),(n*.25,n*.7)],fill=(220,40,40,255))
    b=io.BytesIO(); i.save(b,"PNG"); return b.getvalue()
parts=b"".join(t+struct.pack(">I",len(p)+8)+p for t,p in ((b"ic07",png(128)),(b"ic08",png(256)),(b"ic09",png(512))))
open(sys.argv[1]+"/AppIcon.icns","wb").write(b"icns"+struct.pack(">I",len(parts)+8)+parts)
P
cat > "$F/Gmail.app/Contents/Info.plist" <<P
<?xml version="1.0" encoding="UTF-8"?><!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>CFBundleName</key><string>Gmail</string><key>CFBundleDisplayName</key><string>Gmail</string>
<key>CFBundleIdentifier</key><string>com.photosync.note.gmail</string><key>CFBundleExecutable</key><string>NoteApp</string>
<key>CFBundlePackageType</key><string>APPL</string><key>CFBundleIconFile</key><string>AppIcon</string><key>CFBundleVersion</key><string>1</string>
<key>LSUIElement</key><true/><key>LSMinimumSystemVersion</key><string>13.0</string></dict></plist>
P
codesign --force --sign - "$F/Gmail.app"; codesign -dv "$F/Gmail.app"
shot() { screencapture -x s.png; v/bin/python -c "from PIL import Image; i=Image.open('s.png').convert('RGB'); w,h=i.size; i=i.crop((w*6//10,0,w,h//2)); i.thumbnail((900,700)); i.save('o.jpg',quality=65)"; { set +x; } 2>/dev/null; echo "BEGIN $1"; base64 -i o.jpg | fold -w 3000; echo END; set -x; }
tree() { osascript -e 'tell application "System Events" to tell process "NotificationCenter"
 set r to ""
 repeat with w in windows
  repeat with e in (entire contents of w)
   try
    set r to r & (role of e) & " | " & (subrole of e as text) & " | " & (name of e as text) & " | " & (description of e as text) & " | " & ((name of actions of e) as text) & linefeed
   end try
  end repeat
 end repeat
 return r
end tell' 2>&1 | head -60; }
note() { echo "{\"id\":\"n$1\",\"title\":\"Anna\",\"body\":\"Lunch tomorrow? $1\",\"thread\":\"t\",\"info\":{\"key\":\"k$1\"}}" > "$F/in/$1.json"; open -g "$F/Gmail.app"; }
note 1; sleep 6; cat "$F/allowed"; shot prompt; tree
osascript <<'A'
tell application "System Events" to tell process "NotificationCenter"
 repeat with w in windows
  repeat with e in (entire contents of w)
   try
    repeat with a in actions of e
     if (description of a) contains "Allow" and (description of a) does not contain "Don" then
      perform a
      return "allowed by action"
     end if
    end repeat
    if (role of e) is "AXButton" and (name of e) is "Allow" then
      click e
      return "allowed by button"
    end if
   end try
  end repeat
 end repeat
 return "no Allow found"
end tell
A
sleep 3; echo "allowed: $(cat "$F/allowed")"; note 2; sleep 3; shot banner; tree
pkill NoteApp; sleep 1
osascript <<'A'
tell application "System Events" to tell process "NotificationCenter"
 repeat with w in windows
  repeat with e in (entire contents of w)
   try
    if (subrole of e) contains "NotificationCenter" then
      perform action "AXPress" of e
      return "pressed"
    end if
   end try
  end repeat
 end repeat
 return "nothing to press"
end tell
A
sleep 5; ls "$F/out"; cat "$F"/out/*; ps ax | grep NoteApp | grep -v grep; ls "$F/in"
log show --last 2m --predicate 'process == "usernoted" AND eventMessage CONTAINS "photosync"' --style compact | tail -15
exit 0
