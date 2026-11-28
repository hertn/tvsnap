#!/bin/zsh
# Build TVSnap.app (universal: Intel + Apple Silicon) into ~/Applications, with adb from the Android SDK bundled inside.
# ./build.sh release  also writes dist/TVSnap-<version>.zip for GitHub Releases.
set -e
cd "${0:A:h}"
[ -f icon.icns ] || { swift make-icon.swift && iconutil -c icns icon.iconset -o icon.icns && rm -rf icon.iconset; }
t=$(mktemp -d); cp rawtest.swift $t/main.swift
swiftc raw.swift $t/main.swift -o $t/rawtest && $t/rawtest
cp adjusttest.swift $t/main.swift
swiftc adjust.swift $t/main.swift -o $t/adjusttest && $t/adjusttest
sdk=~/Library/Android/sdk/platform-tools
lipo "$sdk/adb" -verify_arch x86_64 arm64 || { echo "adb in $sdk is not universal"; exit 1; }
app=~/Applications/TVSnap.app
tmp=$(mktemp -d)/TVSnap.app
mkdir -p "$tmp/Contents/MacOS" "$tmp/Contents/Resources"
cp Info.plist "$tmp/Contents/"; cp icon.icns Credits.html "$tmp/Contents/Resources/"
cp "$sdk/adb" "$tmp/Contents/Resources/"
cp "$sdk/NOTICE.txt" "$tmp/Contents/Resources/adb-NOTICE.txt"  # adb's open-source licences travel with the binary
for arch in x86_64 arm64; do
  swiftc -O -parse-as-library -target $arch-apple-macos12.0 main.swift raw.swift adjust.swift edit.swift zoom.swift -o $t/TVSnap-$arch
done
lipo -create $t/TVSnap-x86_64 $t/TVSnap-arm64 -output "$tmp/Contents/MacOS/TVSnap"
codesign -s - --force "$tmp"
rm -rf "$app"; mv "$tmp" "$app"
echo "built $app ($(lipo -archs "$app/Contents/MacOS/TVSnap"))"
if [ "$1" = release ]; then
  v=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" Info.plist)
  mkdir -p dist; rm -f dist/TVSnap-$v.zip
  ditto -c -k --keepParent "$app" dist/TVSnap-$v.zip
  echo "wrote dist/TVSnap-$v.zip"
fi
