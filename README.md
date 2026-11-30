<p align="center">
  <img src="docs/icon.png" width="128" alt="SimpleSmotrelka icon">
</p>

<h1 align="center">SimpleSmotrelka</h1>

<p align="center">
  <b>A fast native image viewer for macOS.</b><br>
  Double-click an image in Finder and it opens full screen. Press Esc and you're back where you were.
</p>

<p align="center">
  <a href="#requirements"><img src="https://img.shields.io/badge/macOS-14%2B-black?logo=apple" alt="macOS 14+"></a>
  <a href="#requirements"><img src="https://img.shields.io/badge/Apple%20Silicon-arm64-blue" alt="Apple Silicon"></a>
  <a href="Sources"><img src="https://img.shields.io/badge/Swift-5-orange?logo=swift" alt="Swift 5"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-green" alt="License: MIT"></a>
</p>

<p align="center">
  <img src="docs/browser.png" width="900" alt="SimpleSmotrelka window: folder tree on the left, thumbnails on the right">
</p>

*Smotrelka* is Russian slang for "viewer". Swift + AppKit, no dependencies, no Xcode:
it builds with a single script using the Command Line Tools.

[Русская версия](README.ru.md)

## Two modes

- **Open a file** (double-click in Finder, or Open With): the image fills the screen right away, with no windows
  or toolbars. The arrow keys flip through the other images in the same folder. Esc quits and returns focus to
  the app you came from.
- **Launch without a file** (Dock, Spotlight, Launchpad): a window with a folder tree on the left and thumbnails
  on the right. It opens the last folder you viewed. Click a thumbnail, or press Enter or Space, to view it;
  Esc goes back to the thumbnails, and Esc again quits.

> The app's interface is in Russian.

## Keyboard

### Viewer

| Key | Action |
|---|---|
| ← / → | previous / next file in the folder (stops at the ends) |
| ↑ / ↓ | zoom ×1.25; snaps at "fit to screen" and 100 % |
| 0 | fit to screen |
| 1 | 100 % (pixel for pixel) |
| scroll wheel / pinch | zoom; drag with the mouse or trackpad to pan |
| ⌫ | move to Trash |
| T | show this folder in the tree |
| Esc | close |

### Folder tree and thumbnails

| Key | Action |
|---|---|
| Enter / Space / click | open the image |
| ⌫ | move the selected thumbnail to Trash (when the thumbnails have focus) |
| ⌘= / ⌘- or the slider | thumbnail size |
| Esc | close |

## Formats

JPEG, PNG, GIF (animated), HEIC/HEIF, AVIF, JPEG XL, WebP, TIFF, BMP, ICO, ICNS, PSD/PSB (flattened image),
SVG, JPEG 2000, TGA, EXR, HDR and RAW from most cameras (DNG, CR2, CR3, NEF, ARW, RAF, ORF, RW2 and more).
Raster formats are decoded by macOS itself (ImageIO).

To make flipping instant, neighbouring files are loaded in advance, and large images first appear as a downscaled
preview that is replaced by the full image right away.

## Installation

### Prebuilt app

1. Download `SimpleSmotrelka.zip` from [Releases](../../releases/latest) and unzip it.
2. Move `SimpleSmotrelka.app` to Applications.
3. The build isn't signed with an Apple Developer certificate, so macOS will block it. Remove the quarantine flag
   in Terminal:
   ```bash
   xattr -dr com.apple.quarantine /Applications/SimpleSmotrelka.app
   ```
4. To open images in SimpleSmotrelka on double-click:
   ```bash
   /Applications/SimpleSmotrelka.app/Contents/MacOS/SimpleSmotrelka --register
   ```
   To restore the previous apps (Preview and so on):
   ```bash
   /Applications/SimpleSmotrelka.app/Contents/MacOS/SimpleSmotrelka --unregister
   ```

### Build from source

Only the Command Line Tools are needed (`xcode-select --install`).

```bash
git clone https://github.com/zavgorodniyvv/SimpleSmotrelka.git
cd SimpleSmotrelka
./build.sh             # build into build/SimpleSmotrelka.app
./build.sh --install   # copy to /Applications and make it the default image viewer
```

## Requirements

- macOS 14 Sonoma or later
- Apple Silicon Mac (for Intel change `-target` in `build.sh` to `x86_64-apple-macos14.0`)

## Details

**Default app.** `--register` writes "file type → app" entries into the LaunchServices settings
(`com.apple.launchservices.secure`) and restarts `lsd`. On recent macOS versions the regular system call asks
for confirmation in a separate dialog for every file type. `--register public.jpeg public.png` registers only
the listed types. `--unregister` removes only SimpleSmotrelka's own entries.

**Code signing.** If the keychain `~/Library/Keychains/smotrelka-signing.keychain-db` holds a self-signed certificate
named "Smotrelka Local Signing", `build.sh` signs with it. The signature then stays the same between builds, so macOS
doesn't ask for folder access again after every rebuild. Without that keychain the build is ad-hoc signed.

**Debugging.**
- `SimpleSmotrelka --selftest <folder|file>` loads every image and prints its size and load time.
- `SimpleSmotrelka --snapshot <file|folder> out.png` renders the window to a PNG without showing it.
- `defaults write local.slava.smotrelka debugLog -bool true` writes a log to `~/Library/Logs/SimpleSmotrelka.log`.
- `defaults write local.slava.smotrelka debugScript "right,up,esc"` makes the app "press" those keys by itself.

## Project layout

| File | Contents |
|---|---|
| [`Sources/main.swift`](Sources/main.swift) | startup, menu, modes, default-app registration |
| [`Sources/Viewer.swift`](Sources/Viewer.swift) | full-screen viewer, zoom, flipping, prefetching |
| [`Sources/Browser.swift`](Sources/Browser.swift) | window with the folder tree and thumbnails |
| [`Sources/ImageLoader.swift`](Sources/ImageLoader.swift) | loading and previews via ImageIO, animated GIF, SVG |
| [`Sources/Debug.swift`](Sources/Debug.swift) | log and scripted key presses for debugging |

The sample images in the screenshot were generated locally with an AI model.

## License

[MIT](LICENSE)
