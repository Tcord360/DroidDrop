#!/bin/bash
# The Update button for real: a copy of the app that calls itself version 1 installs the newest
# release from GitHub over itself. Settings and paired phones have to be the same afterwards.
# Only for test machines: it replaces DroidDrop's settings.
set -euo pipefail
[ -n "${CI:-}" ] || { echo "This overwrites DroidDrop's settings; it only runs in the cloud build."; exit 1; }
WORK=$(mktemp -d)
if [ "$(basename "$1")" = DroidDrop.app ]; then
  # Only until the first release after the rename.
  DMG=https://github.com/Tcord360/DroidDrop/releases/download/latest/DroidDrop-mac.dmg
  curl -sfIL -o /dev/null "$DMG" || { echo "::warning::NOT TESTED: no release has the new file names yet"; exit 0; }
fi
APP="$WORK/$(basename "$1")"
SUPPORT="$HOME/Library/Application Support/PhotoSync"
ditto "$1" "$APP"
version() { /usr/libexec/PlistBuddy -c "Print CFBundleVersion" "$APP/Contents/Info.plist" 2>/dev/null || echo 0; }
[ "$(version)" = 1 ] || { echo "expected version 1, not $(version)"; exit 1; }

mkdir -p "$SUPPORT"
PHONES='[{"id":"p1","name":"My Phone","key":"AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=","pairedAt":700000000,"deviceID":"d1"}]'
echo "$PHONES" > "$SUPPORT/linked-phones.json"
defaults write com.photosync.mac albumName "My own album"
defaults write com.photosync.mac phoneMenuShown -bool false

# The second name is from before the app was renamed.
DROIDDROP_UPDATE_NOW=1 PHOTOSYNC_UPDATE_NOW=1 "$APP/Contents/MacOS/$(basename "$1" .app)" > "$WORK/log" 2>&1 &
for _ in $(seq 90); do [ "$(version)" -gt 1 ] && break; sleep 1; done
[ "$(version)" -gt 1 ] || { echo "FAILED: still version $(version)"; cat "$WORK/log"; exit 1; }
for _ in $(seq 20); do pgrep -f "$APP/Contents/MacOS/" > /dev/null && break; sleep 1; done
pgrep -f "$APP/Contents/MacOS/" > /dev/null || { echo "FAILED: it didn't start again"; exit 1; }
sleep 3
pkill -f "$APP/Contents/MacOS/"
[ "$(cat "$SUPPORT/linked-phones.json")" = "$PHONES" ] || { echo "FAILED: the phones changed"; exit 1; }
[ "$(defaults read com.photosync.mac albumName)" = "My own album" ] || { echo "FAILED: the settings changed"; exit 1; }
[ "$(defaults read com.photosync.mac phoneMenuShown)" = 0 ] || { echo "FAILED: the settings changed"; exit 1; }
ls "$SUPPORT"/Backups/*/linked-phones.json > /dev/null
echo "ok  updated from version 1 to $(version), restarted, and kept the settings and paired phones"
