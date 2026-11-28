<p align="center"><img src="docs/icon.png" alt="TVSnap icon" width="96" height="96"></p>

<h1 align="center">TVSnap</h1>

<p align="center"><b>Screenshots of your Android TV, saved straight to your Mac.</b></p>

<p align="center">
  <a href="https://hertn.github.io/tvsnap/"><img src="https://img.shields.io/badge/website-open-2ea44f?style=flat&amp;labelColor=15181e" alt="Website"></a>
  <a href="https://github.com/hertn/tvsnap/releases/latest"><img src="https://img.shields.io/github/v/release/hertn/tvsnap?style=flat&amp;labelColor=15181e" alt="Latest release"></a>
  <img src="https://img.shields.io/badge/macOS-12%2B%20·%20Intel%20%26%20Apple%20Silicon-blue?style=flat&amp;labelColor=15181e" alt="macOS 12 or later, Intel and Apple Silicon">
  <a href="https://github.com/hertn/tvsnap/blob/main/LICENSE"><img src="https://img.shields.io/github/license/hertn/tvsnap?style=flat&amp;labelColor=15181e&amp;color=blue" alt="License"></a>
  <a href="https://ko-fi.com/hertn"><img src="https://img.shields.io/badge/support-%E2%9D%A4%20Ko--fi-ff5e5b?style=flat&amp;labelColor=15181e&amp;logo=kofi&amp;logoColor=white" alt="Support on Ko-fi"></a>
</p>

Press Space (or the shutter) and whatever is on your TV lands in a folder on your Mac, Desktop by default. TVSnap works over your home network with any Android TV or Google TV, needs no app on the TV, and keeps several TVs one click apart.

<p align="center"><img src="docs/screenshots/viewer.jpg" alt="TVSnap showing a TV screenshot in the big view, with the filmstrip and shutter below" width="820"></p>

<p align="center">
  <img src="docs/screenshots/info.jpg" alt="Info sidebar beside a screenshot" width="405">
  <img src="docs/screenshots/edit.jpg" alt="Crop tool with a 4:3 crop box and aspect ratios" width="405">
</p>

## Features

- **One key, one shot.** Space takes a screenshot in about 2 seconds. Press again right away and both shots are kept.
- **Finds your TVs.** Scans your network, connects, and names each TV for you. Or add one by IP address, or pair with a Wireless debugging code.
- **Built-in viewer.** A big view with a filmstrip and a grid, with arrow keys, Shift and Cmd selection, and Delete to move shots to the Trash. ⌘Z puts them back.
- **Zoom and info.** Pinch to zoom, or double-tap with two fingers to jump to actual pixels. ⌘I shows the TV, date, size and file details in a sidebar.
- **Quick edits.** ⌘E crops (Freeform, Original, Square, 16:9, 9:16, 4:3, 3:4, 3:2, 2:3), rotates and flips, with Exposure, Brightness, Contrast, Highlights, Shadows, Saturation, Warmth and a curve. Paste Edits (⇧⌘V) applies your last edit to a whole selection. The original is kept, so Revert always works.
- **Clear names.** Files are saved as `TV 2026-11-28 at 18.03.59 - Living Room.png`, using the moment you pressed.
- **Nothing to install.** adb comes inside the app.

## Install

1. Download `TVSnap-x.y.zip` from [Releases](https://github.com/hertn/tvsnap/releases/latest) and unzip it.
2. Move `TVSnap.app` to your Applications folder.
3. The app is not notarized by Apple, so the first launch needs one extra step: right-click the app and choose **Open**. On macOS 15 and later, open it once, then go to **System Settings › Privacy & Security** and click **Open Anyway**.

If macOS still refuses, run this once in Terminal:

```sh
xattr -dr com.apple.quarantine /Applications/TVSnap.app
```

## Set up your TV (once)

1. On the TV, open **Settings › Device Preferences › About** (or **System › About**).
2. Select **Build** (or **Android TV OS build**) 7 times until it says you're a developer.
3. Go back, open **Developer options** and turn on **USB debugging** (and **Network debugging** if it is listed).
4. In TVSnap, click **Find TVs** and choose **Allow** on the TV. Tick **Always allow from this computer**.

No luck? Use **Pair with a code** in the TVs window, with the code from the TV's **Wireless debugging** screen.

<p align="center"><img src="docs/screenshots/tvs.jpg" alt="The TVs window with a found TV, Find TVs, add by IP address, and the setup steps" width="640"></p>

## Good to know

- Screenshots are 1920 × 1080 at most, even on a 4K TV, because that is the size Android TV draws its screen at.
- Some TVs and streaming apps capture video as a black frame (copy protection), and a sleeping TV gives a black frame too.
- For a sharp still from a film, pause the video first.

## Build from source

Needs Xcode command line tools and the Android SDK Platform-Tools in `~/Library/Android/sdk/platform-tools`.

```sh
./build.sh           # builds a universal TVSnap.app into ~/Applications
./build.sh release   # also writes dist/TVSnap-<version>.zip
```

## Support

TVSnap is free, with no ads. If you enjoy it, you can [buy me a coffee on Ko-fi](https://ko-fi.com/hertn).

## License

TVSnap is released under the [MIT License](LICENSE). It bundles `adb` from the Android SDK Platform-Tools, which is open source under the Apache License 2.0; its notices ship inside the app as `adb-NOTICE.txt`.
