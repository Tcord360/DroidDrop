#!/bin/bash
# Builds the stand-in phone that shares a folder (StoragePhone.kt). Needs kotlinc and Java.
set -euo pipefail
cd "$(dirname "$0")/../../.."
OUT="${1:-mac/.build/linktest}"
APP=android/app/src/main/java/com/photosync/android
mkdir -p "$OUT"
[ -f "$OUT/json.jar" ] || curl -fsSL -o "$OUT/json.jar" https://repo1.maven.org/maven2/org/json/json/20240303/json-20240303.jar
kotlinc -nowarn -cp "$OUT/json.jar" $APP/clip/ClipLink.kt $APP/clip/ClipCrypto.kt $APP/link/DavServer.kt $APP/link/StorageTunnel.kt \
  mac/Tests/link/StoragePhone.kt -include-runtime -d "$OUT/storagephone.jar"
