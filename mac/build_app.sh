#!/bin/bash
# Builds DroidDrop.app from source. Needs Xcode or the Xcode Command Line Tools
# (install with: xcode-select --install). Run from this folder: ./build_app.sh
set -euo pipefail
cd "$(dirname "$0")"
BUILD_NUMBER="${BUILD_NUMBER:-1}"          # set by the cloud build; the update button compares it
SIGN_IDENTITY="${SIGN_IDENTITY:--}"        # "-" = ad-hoc; the cloud build passes a stable certificate

BUILD_ARCH="${BUILD_ARCH:-$(uname -m)}"    # the cloud build makes the Apple silicon app on an Intel Mac

echo "Building…"
swift build -c release --arch "$BUILD_ARCH"
BIN="$(swift build -c release --arch "$BUILD_ARCH" --show-bin-path)/DroidDropMac"

APP="DroidDrop.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/DroidDrop"
cp helper/droiddrop-sleephelper.sh "$APP/Contents/Resources/"
# The program of the small apps that show notifications with the phone app's own icon (NoteAppMaker.swift).
xcrun -sdk macosx swiftc -O -swift-version 5 -target "$BUILD_ARCH-apple-macos13.0" NoteApp/main.swift -o "$APP/Contents/Resources/NoteApp"
# What adds a display for the phone (ExtraDisplay.swift).
PhoneDisplay/build.sh "$APP/Contents/Resources" "$BUILD_ARCH"
# What reads what's playing on this Mac (MacMedia.swift), and shows a Live Activity (MediaActivity.swift).
MediaRemoteAdapter/build.sh "$APP/Contents/Resources" "$BUILD_ARCH"
LIVE="LiveActivity/build/DroidDrop Now Playing.app"
if [ -d "$LIVE" ]; then cp -R "$LIVE" "$APP/Contents/Resources/"; else echo "Without the Live Activity: LiveActivity/build.sh makes it, with Xcode 27.3 or newer"; fi

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>DroidDrop</string>
    <key>CFBundleDisplayName</key><string>DroidDrop</string>
    <key>CFBundleIdentifier</key><string>com.photosync.mac</string>
    <key>CFBundleExecutable</key><string>DroidDrop</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>1.0.${BUILD_NUMBER}</string>
    <key>CFBundleVersion</key><string>${BUILD_NUMBER}</string>
    <key>LSMinimumSystemVersion</key><string>13.0</string>
    <key>LSUIElement</key><true/>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSPhotoLibraryAddUsageDescription</key>
    <string>DroidDrop adds the photos it receives from your Android phone to your Photos library, so iCloud Photos can upload them.</string>
    <key>NSPhotoLibraryUsageDescription</key>
    <string>DroidDrop puts photos from your Android phone into an album in Photos.</string>
    <key>NSLocalNetworkUsageDescription</key>
    <string>DroidDrop connects to your Android phone over your local network, for photos, notifications, files and your clipboard.</string>
    <key>NSDownloadsFolderUsageDescription</key>
    <string>DroidDrop saves the files you send from your phone in Downloads.</string>
    <key>NSDocumentsFolderUsageDescription</key>
    <string>DroidDrop shows your documents on your own phone when you open your Mac's files there.</string>
    <key>NSDesktopFolderUsageDescription</key>
    <string>DroidDrop shows your desktop on your own phone when you open your Mac's files there.</string>
    <key>NSRemovableVolumesUsageDescription</key>
    <string>DroidDrop shows your other disks on your own phone when you open your Mac's files there.</string>
    <key>NSCalendarsFullAccessUsageDescription</key>
    <string>DroidDrop merges your calendars with the ones on your Android phone, if you turn that on.</string>
    <key>NSCalendarsUsageDescription</key>
    <string>DroidDrop merges your calendars with the ones on your Android phone, if you turn that on.</string>
    <key>NSBonjourServices</key>
    <array><string>_photosync._tcp</string><string>_macclip._tcp</string></array>
</dict>
</plist>
PLIST

# A stable signature lets macOS remember the Photos permission across updates.
codesign --force --sign - "$APP/Contents/Resources/NoteApp"
codesign --force --deep --sign "$SIGN_IDENTITY" ${SIGN_KEYCHAIN:+--keychain "$SIGN_KEYCHAIN"} "$APP"
echo
echo "Done: $(pwd)/$APP"
echo "Drag it into /Applications and open it. It lives in the menu bar (droplet icon)."
