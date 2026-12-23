#!/bin/bash
# Builds the test program: the app's own sources, with main.swift instead of its entry point.
set -euo pipefail
cd "$(dirname "$0")/../.."
mkdir -p .build/linktest
# SDKROOT picks another SDK: the command line tools can't build SwiftUI with their newest one.
SDKROOT="${SDKROOT:-$(xcrun --sdk macosx --show-sdk-path)}" xcrun swiftc -swift-version 5 -target "$(uname -m)-apple-macos14.0" -module-name DroidDropLinkTest -D PROGRAM \
  $(ls Sources/DroidDropMac/*.swift | grep -v /DroidDropApp.swift) Tests/DroidDropMacTests/MadeUpCalendars.swift Tests/link/main.swift -o .build/linktest/linktest

MediaRemoteAdapter/build.sh .build/linktest
PhoneDisplay/build.sh .build/linktest "$(uname -m)"
# Something that plays, like a music app.
mkdir -p .build/linktest/Player.app/Contents/MacOS
SDKROOT="${SDKROOT:-$(xcrun --sdk macosx --show-sdk-path)}" xcrun swiftc -swift-version 5 -target "$(uname -m)-apple-macos13.0" Tests/link/player.swift -o .build/linktest/Player.app/Contents/MacOS/Player
cat > .build/linktest/Player.app/Contents/Info.plist <<P
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
    <key>CFBundleIdentifier</key><string>test.droiddrop.player</string><key>CFBundleName</key><string>Player</string>
    <key>CFBundleExecutable</key><string>Player</string><key>CFBundlePackageType</key><string>APPL</string><key>LSUIElement</key><true/>
</dict></plist>
P
codesign --force --sign - .build/linktest/Player.app

# The small apps that show notifications with the phone app's own icon.
SDKROOT="${SDKROOT:-$(xcrun --sdk macosx --show-sdk-path)}" xcrun swiftc -swift-version 5 -target "$(uname -m)-apple-macos13.0" NoteApp/main.swift -o .build/linktest/NoteApp
