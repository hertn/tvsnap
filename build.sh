#!/bin/zsh
# Build TVSnap.app into ~/Applications, with adb from the Android SDK bundled inside.
set -e
cd "${0:A:h}"
[ -f icon.icns ] || { swift make-icon.swift && iconutil -c icns icon.iconset -o icon.icns && rm -rf icon.iconset; }
t=$(mktemp -d); cp rawtest.swift $t/main.swift
swiftc raw.swift $t/main.swift -o $t/rawtest && $t/rawtest
app=~/Applications/TVSnap.app
tmp=$(mktemp -d)/TVSnap.app
mkdir -p "$tmp/Contents/MacOS" "$tmp/Contents/Resources"
cp Info.plist "$tmp/Contents/"; cp icon.icns "$tmp/Contents/Resources/"
cp ~/Library/Android/sdk/platform-tools/adb "$tmp/Contents/Resources/"
swiftc -O -parse-as-library -target x86_64-apple-macos12.0 main.swift raw.swift -o "$tmp/Contents/MacOS/TVSnap"
codesign -s - --force "$tmp"
rm -rf "$app"; mv "$tmp" "$app"
echo "built $app"
