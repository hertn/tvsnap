#!/bin/zsh
# make-dmg.sh <App.app> <out.dmg> <background.tiff>
# Makes the usual drag-to-install disk image: the app on the left, an Applications shortcut on the right, an arrow between.
# Lays out the window with Finder (AppleScript), so it opens a Finder window for a few seconds and needs a logged-in Mac.
# The same script lives in ~/tvsnap and ~/litetv-mac; keep them identical.
set -e
app=${1:A}; out=${2:A}; bg=${3:A}; name=${app:t:r}
[ -d "$app" ] && [ -f "$bg" ] || { echo "usage: make-dmg.sh <App.app> <out.dmg> <background.tiff>"; exit 1; }
[ -e "/Volumes/$name" ] && { echo "/Volumes/$name is already mounted; eject it first"; exit 1; }
t=$(mktemp -d)
mkdir -p $t/src/.background
ditto "$app" "$t/src/${app:t}"
ln -s /Applications $t/src/Applications
cp "$bg" $t/src/.background/background.tiff
cp "$app/Contents/Resources/"*.icns(N[1]) $t/src/.VolumeIcon.icns 2>/dev/null || true
hdiutil create -quiet -srcfolder $t/src -volname "$name" -fs HFS+ -format UDRW -ov $t/rw.dmg
dev=$(hdiutil attach -readwrite -noverify -noautoopen $t/rw.dmg | awk '/Apple_HFS/ {print $1}')
vol="/Volumes/$name"
[ -f "$vol/.VolumeIcon.icns" ] && SetFile -a C "$vol"  # use the app icon for the mounted disk
# bounds = window frame; 600x400 content + ~28 pt title bar
osascript <<EOF
tell application "Finder"
  tell disk "$name"
    open
    set current view of container window to icon view
    set toolbar visible of container window to false
    set statusbar visible of container window to false
    set bounds of container window to {200, 120, 800, 548}
    set o to the icon view options of container window
    set arrangement of o to not arranged
    set icon size of o to 128
    set text size of o to 13
    set background picture of o to file ".background:background.tiff"
    set position of item "${app:t}" of container window to {160, 180}
    set position of item "Applications" of container window to {440, 180}
    close
    open
    update without registering applications
    delay 2
    close
  end tell
end tell
EOF
chmod -Rf go-w "$vol" 2>/dev/null || true
sync
hdiutil detach -quiet "$dev" || { sleep 2; hdiutil detach -force -quiet "$dev"; }
mkdir -p "${out:h}"; rm -f "$out"
hdiutil convert -quiet $t/rw.dmg -format UDZO -imagekey zlib-level=9 -o "$out"
rm -rf $t
echo "wrote $out"
