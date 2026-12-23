#!/bin/bash
# Builds the test program: the app's own sources, with main.swift instead of its entry point.
set -euo pipefail
cd "$(dirname "$0")/../.."
mkdir -p .build/cliptest
SDKROOT="${SDKROOT:-$(xcrun --sdk macosx --show-sdk-path)}" xcrun swiftc -swift-version 5 -target "$(uname -m)-apple-macos14.0" -module-name DroidDropClipTest \
  $(ls Sources/DroidDropMac/*.swift | grep -v /DroidDropApp.swift) Tests/clip/main.swift -o .build/cliptest/cliptest
