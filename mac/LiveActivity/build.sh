#!/bin/bash
# Builds "DroidDrop Now Playing.app", which shows a Live Activity, into ./build. Needs Xcode 27.3 or newer.
# build_app.sh and build_module.sh put it in the app when it's there; without it the app has an ordinary menu bar item.
set -euo pipefail
cd "$(dirname "$0")"
NAME="DroidDrop Now Playing.app"
rm -rf build
xcodebuild -project NowPlaying.xcodeproj -target "DroidDrop Now Playing" -configuration Release ARCHS=arm64 \
  SYMROOT="$PWD/build/products" OBJROOT="$PWD/build/objects" -quiet build
cp -R "build/products/Release/$NAME" "build/$NAME"
rm -rf build/products build/objects
codesign --verify --deep --strict --verbose=2 "build/$NAME"
# Without these the buttons do nothing.
ls -d "build/$NAME/Contents/Resources/Metadata.appintents" "build/$NAME/Contents/PlugIns/NowPlayingActivity.appex/Contents/Resources/Metadata.appintents"
echo "Done: $PWD/build/$NAME"
