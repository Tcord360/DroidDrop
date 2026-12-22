#!/bin/bash
# Builds the test program: the app's own sources, with main.swift instead of its entry point.
set -euo pipefail
cd "$(dirname "$0")/../.."
mkdir -p .build/linktest
xcrun -sdk macosx swiftc -swift-version 5 -target "$(uname -m)-apple-macos14.0" -module-name DroidDropLinkTest \
  $(ls Sources/PhotoSyncMac/*.swift | grep -v /PhotoSyncApp.swift) Tests/link/main.swift -o .build/linktest/linktest
