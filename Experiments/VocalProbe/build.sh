#!/bin/sh
# Builds VocalProbe.app next to this script. An experiment, not part of Auralis.
set -e
cd "$(dirname "$0")"
rm -rf build/VocalProbe.app && mkdir -p build/VocalProbe.app/Contents/MacOS
cp Info.plist build/VocalProbe.app/Contents/
swiftc -O main.swift -o build/VocalProbe.app/Contents/MacOS/VocalProbe
codesign --force -s - build/VocalProbe.app
