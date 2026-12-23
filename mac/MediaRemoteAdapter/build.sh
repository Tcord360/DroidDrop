#!/bin/bash
# Builds MediaRemoteAdapter.framework and puts it, with the script that loads it, in a folder: build.sh <folder> [arch…]
set -euo pipefail
OUT="$(cd "$1" && pwd)"; shift
cd "$(dirname "$0")"
ARCHS=(); for a in "${@:-$(uname -m)}"; do ARCHS+=(-arch "$a"); done
F="$OUT/MediaRemoteAdapter.framework"
rm -rf "$F"
mkdir -p "$F/Versions/A/Resources"
ln -s A "$F/Versions/Current"
ln -s Versions/Current/MediaRemoteAdapter "$F/MediaRemoteAdapter"
ln -s Versions/Current/Resources "$F/Resources"
xcrun -sdk macosx clang "${ARCHS[@]}" -mmacosx-version-min=13.0 -O2 -fobjc-arc -fvisibility=default -w -dynamiclib \
  -Iinclude -Isrc src/adapter/*.m src/private/*.m src/utility/*.m \
  -framework Foundation -framework AppKit -framework UniformTypeIdentifiers \
  -install_name @rpath/MediaRemoteAdapter.framework/Versions/A/MediaRemoteAdapter -o "$F/Versions/A/MediaRemoteAdapter"
cp LICENSE "$F/Versions/A/Resources/"
cat > "$F/Versions/A/Resources/Info.plist" <<P
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
    <key>CFBundleIdentifier</key><string>com.vandenbe.MediaRemoteAdapter</string>
    <key>CFBundleName</key><string>MediaRemoteAdapter</string>
    <key>CFBundleExecutable</key><string>MediaRemoteAdapter</string>
    <key>CFBundlePackageType</key><string>FMWK</string>
    <key>CFBundleShortVersionString</key><string>0.1</string>
    <key>CFBundleVersion</key><string>0.1.0</string>
</dict></plist>
P
codesign --force --sign - "$F"
cp bin/mediaremote-adapter.pl "$OUT/"
