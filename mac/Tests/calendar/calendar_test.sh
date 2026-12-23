#!/bin/bash
# Builds main.swift as an app of its own and runs it against this Mac's calendars.
# For GitHub's Macs: there, it can give itself access. Anywhere else, macOS asks.
set -euo pipefail
cd "$(dirname "$0")/../.."
OUT=.build/calendartest; APP="$OUT/DroidDropCalendarTest.app"; ID=com.photosync.calendartest
rm -rf "$OUT"; mkdir -p "$APP/Contents/MacOS"
SDKROOT="${SDKROOT:-$(xcrun --sdk macosx --show-sdk-path)}" xcrun swiftc -swift-version 5 -target "$(uname -m)-apple-macos14.0" -module-name DroidDropCalendarTest -D PROGRAM \
  $(ls Sources/DroidDropMac/*.swift | grep -v /DroidDropApp.swift) Tests/DroidDropMacTests/MadeUpCalendars.swift Tests/calendar/main.swift -o "$APP/Contents/MacOS/test"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>$ID</string>
  <key>CFBundleExecutable</key><string>test</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>LSUIElement</key><true/>
  <key>NSCalendarsFullAccessUsageDescription</key><string>Tests merging calendars with made-up ones.</string>
</dict></plist>
PLIST
codesign --force --sign - "$APP"
if [ -n "${GITHUB_ACTIONS:-}" ]; then
  DB="$HOME/Library/Application Support/com.apple.TCC/TCC.db"
  sqlite3 "$DB" "INSERT OR REPLACE INTO access (service, client, client_type, auth_value, auth_reason, auth_version, indirect_object_identifier, flags) VALUES ('kTCCServiceCalendar', '$ID', 0, 2, 3, 1, 'UNUSED', 0);" \
    || echo "Can't give access in advance here, so the question is answered below"
  sudo killall tccd 2>/dev/null || true
fi
: > "$OUT/log"
open -W -n --stdout "$PWD/$OUT/log" --stderr "$PWD/$OUT/log" "$APP" & PID=$!
for i in $(seq 120); do
  kill -0 $PID 2>/dev/null || break
  # macOS asks whether this test may use the calendars.
  if [ -n "${GITHUB_ACTIONS:-}" ] && [ "$(tail -1 "$OUT/log")" = "access: notAsked" ]; then
    osascript - <<'SCRIPT' 2>&1 || true
with timeout of 10 seconds
  tell application "System Events"
    repeat with p in (processes whose name is "UserNotificationCenter" or name is "universalAccessAuthWarn" or name is "CoreServicesUIAgent")
      repeat with w in windows of p
        repeat with b in buttons of w
          if name of b is "Allow Full Access" or name of b is "Allow" or name of b is "OK" then
            click b
            return "Allowed"
          end if
        end repeat
        log (name of p & ": " & (name of buttons of w as text))
      end repeat
    end repeat
  end tell
end timeout
SCRIPT
    [ "$i" != 20 ] || { mkdir -p ../screens; screencapture -x ../screens/calendar-question.png; } || true
  fi
  sleep 1
done
pkill -f "$APP/Contents/MacOS/test" || true
cat "$OUT/log"
grep -qx "ALL PASSED" "$OUT/log"
