#!/bin/bash
# Builds the test program: the app's own sources, with main.swift instead of its entry point.
set -euo pipefail
cd "$(dirname "$0")/../.."
mkdir -p .build/linktest
# SDKROOT picks another SDK: the command line tools can't build SwiftUI with their newest one.
SDKROOT="${SDKROOT:-$(xcrun --sdk macosx --show-sdk-path)}" xcrun swiftc -swift-version 5 -target "$(uname -m)-apple-macos14.0" -module-name DroidDropLinkTest -D PROGRAM \
  $(ls Sources/DroidDropMac/*.swift | grep -v /DroidDropApp.swift) Tests/DroidDropMacTests/MadeUpCalendars.swift Tests/link/main.swift -o .build/linktest/linktest

# The small apps that show notifications with the phone app's own icon.
SDKROOT="${SDKROOT:-$(xcrun --sdk macosx --show-sdk-path)}" xcrun swiftc -swift-version 5 -target "$(uname -m)-apple-macos13.0" NoteApp/main.swift -o .build/linktest/NoteApp
