#!/bin/bash
# Builds the program that adds a display for the phone:  build.sh <folder> <arch>...
set -euo pipefail
OUT="$(cd "$1" && pwd)"; shift  # before going to another folder
cd "$(dirname "$0")"
ARCHS=(); for a in "$@"; do ARCHS+=(-arch "$a"); done
xcrun -sdk macosx clang -O2 -fobjc-arc -Wall "${ARCHS[@]}" -mmacosx-version-min=13.0 \
  -framework Foundation -framework CoreGraphics main.m -o "$OUT/PhoneDisplay"
codesign --force --sign - "$OUT/PhoneDisplay"
