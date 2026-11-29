# TVSnap notes

TVSnap is a Mac app that takes screenshots of Android TVs over the network and saves them to a folder (Desktop by default). It is built with SwiftUI on macOS 12+.

## Build

```sh
./build.sh   # runs rawtest, compiles, bundles adb, ad-hoc signs, installs ~/Applications/TVSnap.app
```

- `main.swift`: the whole app (adb wrapper, per-TV Session, network scan, Store, views).
- `raw.swift`: converts raw `screencap` output to PNG on the Mac. `rawtest.swift` checks it, and build.sh runs that check.
- `adjust.swift`: edits as data (`Adjust`: crop, quarter turns, flip, sliders, 5-point RGB curve), the Core Image pipeline, and the non-destructive save: the first save copies the untouched original to `~/Library/Application Support/TVSnap/Originals/<file name>` with `<file name>.json` settings beside it. Re-editing starts from that original; Revert copies it back. `adjusttest.swift` checks it, and build.sh runs that check.
- `edit.swift`: the editor (Adjust and Crop tabs, ⌘E or the Edit toolbar button in the big view) and the Info sidebar (ⓘ / ⌘I, a panel on the right that the picture shrinks beside).
- `zoom.swift`: big-view zoom on NSScrollView magnification: pinch, two-finger double-tap (smartMagnify) to actual pixels (min 2x) and back, click-drag pans.
- Copy Edits ⇧⌘C / Paste Edits ⇧⌘V (Image menu + toolbar button): Done also sets the copied edit (`Store.copiedEdit`, UserDefaults "copiedEdit"); paste applies to the selection or the shot on screen, off the main thread.
- Undo: ⌘Z puts the last deleted shots back from the Trash (`Store.undoTrash`, one entry per delete, cleared on quit).
- `make-icon.swift`: one-off that draws `icon.icns` (rounded gradient square with the SF Symbol camera.viewfinder).
- `Info.plist`: bundle id `com.hertn.tvsnap`, min macOS 12.0.
- adb is copied from `~/Library/Android/sdk/platform-tools/adb` (universal x86_64+arm64) into Contents/Resources.

## How capture works

1. Each TV gets a persistent `adb -s <addr> shell`, warmed on launch and when you switch TV.
2. A press writes `(screencap /data/local/tmp/tvsnap-N.raw; echo "tvsnap N $?") &` to it. The command reaches the TV in about 5 ms, and quick repeat presses run in parallel.
3. After "tvsnap N 0" comes back, `adb exec-out "cat file; rm -f file"` pulls the raw frame. The Mac then converts it to PNG, because PNG encoding on the TV took 4.4 s.
4. The file is named `TV <yyyy-MM-dd at HH.mm.ss> - <TV name>.png`, using the time of the press.

Timing on the Philips (Android 12): `screencap` takes about 0.5 s itself and the 8 MB transfer about 1.5-2 s. The frame lands about 0.5 s after the press. A resident capture helper (scrcpy-style) was considered and **rejected by the user**: it isn't feasible across TV makers and Android versions. Advice instead: pause the video first.

## Limits found

- 1080p is the maximum. Android's screen size is 1920x1080 on 4K panels. The Philips firmware ignores `wm size`. For 4K stills, use VLC's snapshot on the source file.
- Never use `screenrecord`. Its encoder can't do 4K, and the test blacked out Stremio's video.
- Some TVs (e.g. the Chromecast) capture video as black, and a sleeping TV gives a black frame.

## Connecting TVs

- **Find TVs**: scans the Mac's /24 subnet for port 5555, runs `adb connect`, and names the TV from `settings get global device_name`. The scan assumes /24 networks.
- **Add by IP**: `ip` or `ip:port`.
- **Pair with a code**: runs `adb pair ip:port code`, then finds the connect port with `adb mdns services`. A TV whose port isn't 5555 gets its port re-resolved over mDNS at each session start. **Not tested on a real TV yet.**
- The first connection shows "Allow USB debugging?" on the TV.

## UI

- The window is always dark.
- The camera bar has the latest-shot thumbnail, an iPhone-style shutter (with Shutter.aif sound and a flash, skipped under Reduce Motion) and a TV menu.
- The unified toolbar has the folder button, Manage TVs and Move to Trash.
- The app starts in the big view on the newest shot. A new capture taken in the big view jumps to it, and the very first shot in an empty folder opens the big view. The grid button or Esc goes back to the grid.
- Selection: click, Cmd-click, Shift-click, Cmd-A. Delete or ⌘⌫ moves shots to the Trash (recoverable).
- Menu bar: the Capture menu (Space, TV picker, ⇧⌘T Manage TVs, Choose Save Folder) and Edit › Move to Trash. These are disabled while the TVs sheet is open.

## Testing tips

- yabai tiles the windows: float with `yabai -m window <id> --toggle float`, then `--move` and `--resize`.
- System Events `click at` does not trigger SwiftUI tap gestures. Use a CGEvent click helper instead.

## Release (public: github.com/hertn/tvsnap, page hertn.github.io/tvsnap from docs/)

- `./build.sh` builds a universal app (x86_64 + arm64, lipo). arm64 compiles but has never run on Apple Silicon here.
- Screenshots: docs/screenshots/*.jpg, shown on the page in the shared gallery from ~/hertn.github.io/tools/gallery.py (rerun it on docs/index.html after changing shots). Take them from `/Users/Shared/TV Screenshots` as the save folder, so no username shows; never from private shots without the user's OK.
- Release package = DMG: make-dmg.sh (shared copy in ~/litetv-mac, keep identical) + dmg-background.tiff (from make-dmg-background.swift). It lays out the window with Finder, so a Finder window flashes during `./build.sh release`.
- New version: bump CFBundleShortVersionString + CFBundleVersion in Info.plist, add a CHANGELOG.md entry, `./build.sh release`, then `gh release create vX.Y dist/TVSnap-X.Y.dmg`. dist/ is gitignored.
- Version lives in Info.plist (CFBundleShortVersionString, CFBundleVersion). The standard About box shows it plus Credits.html.
- adb: Google's prebuilt universal adb is bundled, with platform-tools' NOTICE.txt as `adb-NOTICE.txt` (same approach as scrcpy's macOS release). adb source is Apache 2.0.
- App licence: MIT. Ad-hoc signed, not notarized: the README explains right-click › Open / Open Anyway / xattr.
- [ ] App screenshots for the README: only when the user asks, from a throwaway folder with neutral content. The Desktop TV shots are private.
- [ ] Optional: test pairing on a TV with Wireless debugging.
