# Pixlok

**A fast, simple image viewer for macOS.**

Open a picture and press ← / → to flip through every picture in that folder, newest first. There's no library to
import and no catalog to build: Pixlok just shows the files in the folder you opened. It zooms, rotates, runs
slideshows and does quick edits, and it opens STL 3D models, videos and PDFs too.

If you've used Windows Photo Viewer, you'll feel right at home.

<p align="center">
  <img src="screenshots/Image.png" alt="Pixlok showing a picture, with previous/next arrows and the toolbar" width="32%">
  <img src="screenshots/3D%20render.png" alt="Pixlok showing an STL 3D model with its info panel" width="32%">
  <img src="screenshots/video.png" alt="Pixlok playing a video inline" width="32%">
</p>

Pixlok is written in Swift with AppKit and SwiftUI and uses only Apple's system frameworks (ImageIO, Core Image,
WebKit, ModelIO/SceneKit, AVKit and PDFKit). It has no third-party dependencies.

## Features

**Browsing**

- Open any supported file, then use ← / → to go through **every** supported file in that folder.
- Sorted by date modified (newest first) by default. Sort by date modified, date created, name, size or type,
  ascending or descending.
- Optional wrap-around at the end of the folder.
- Choose which kinds of files Pixlok opens (Settings → Files Pixlok opens); all are on by default.
- Open another file or folder from the **Open** button in the top bar, in the same window, a new tab or a new
  window. A file from a different folder opens in a new window by default (or a tab, or the current window:
  Settings → Browsing).

**Viewing**

- Zoom in and out, actual size and zoom to fit. Scroll-wheel and trackpad zoom (or switch scrolling to pan and
  zoom with ⌘/⌥ + scroll).
- Rotate left and right.
- Slideshow with a configurable interval.
- Full screen.
- Info panel: kind, dimensions, file size, camera, date taken, modified and created dates, location in Finder.
- Move to Trash straight from the viewer.

**More than photos**

- **SVG** vector graphics.
- **STL** 3D models shown as an orbitable model: drag to orbit, scroll to zoom, Shift-drag to pan.
- **Video** playback (MP4, MOV, M4V) inline, with Space for play/pause.
- **PDF** documents: scroll (or use ↑ / ↓) through all pages, zoom and rotate, with a page counter;
  password-protected PDFs can be unlocked. The Info panel shows the page count and page size. A page
  thumbnails / table-of-contents sidebar, single or two-page layouts and search (⌘F).
- **Printing** (⌘P) of anything on screen: pictures (with unsaved edits and the view rotation applied),
  SVGs, the 3D view of an STL, the current video frame and PDFs. The standard macOS print panel gives
  you printer, presets, copies, page range, paper size, orientation, preview and the printer's own
  panes (layout, paper handling, colour, two-sided); the Pixlok pane adds photo layouts like the
  Windows photo printer (full page, 2 / 4 / 6 / 9 / 12 per page, contact sheet, and standard sizes
  such as 8 × 10, 5 × 7, 4 × 6, 3.5 × 5 and wallet, or their cm equivalents, placed as many times as
  fit on the paper), fit / fill / actual size / custom scale, rotate to fit, file-name captions,
  margins, copies of each picture, and printing every picture in the folder or any pictures you
  choose in one job. PDFs get fit / actual size / shrink-only scaling, rotate to fit and an
  annotations switch. Page Setup is ⌘⇧P.
- **Live Text, Copy Subject and Look Up** on pictures, like Preview: select and copy text in a photo,
  right-click for Copy Image, Copy Subject (the subject without its background) and Save Subject as
  PNG, and use the Look Up badge. Can be switched off in Settings.
- **PDF editing** (press E): highlight, underline and strike out text; add text boxes, notes, freehand
  drawings, rectangles, ovals, lines and arrows; fill in forms; **sign** with a signature you draw, type or
  photograph (saved on your Mac for next time); rotate, reorder, duplicate, insert (from other PDFs or
  pictures), extract and delete pages; edit the title and author; add, change or remove a password.
  Everything can be undone (⌘Z). **Save** keeps the untouched PDF in `original/`, like picture edits;
  **Save a Copy** can also flatten annotations, make scanned text searchable, or reduce the file size.
  Annotations are standard PDF annotations, so Preview, Acrobat and browsers show them too. Signatures
  are pictures of your signature, not certificate-based digital signatures.

**Editing (non-destructive)**

- Light: exposure, brightness, contrast, highlights, shadows.
- Color: saturation, vibrance, warmth, tint.
- Detail: sharpness.
- Crop & rotate: crop with free, original, 1:1, 4:3, 3:2 and 16:9 aspect presets (landscape or portrait),
  rotate, flip horizontal/vertical, straighten.
- Hold `\` (or press Compare) to see the unedited picture.
- On the first save, the untouched file is kept in an `original/` subfolder next to the picture. Pixlok never
  overwrites a file of your own that is already in `original/`.
- **Revert to Original** restores the backed-up file at any time.
- Formats that macOS cannot write back (RAW, PSD) are saved as a JPEG (or PNG, if the picture has
  transparency) in the same folder, and the source file is moved to `original/`.

**Integration**

- **Edit in** your favourite external editor (GIMP, Photoshop, Pixelmator, Affinity, ...), picked from the apps
  installed on your Mac. ⌘E opens the current file in your primary editor.
- **Open With** any other app that can open the file.
- **Make default viewer**: one click in Settings makes Pixlok the default app for the types ticked under **Files Pixlok opens**. macOS
  may ask you to confirm each type.

## Supported formats

| Kind   | Formats |
| ------ | ------- |
| Images | JPEG, PNG, HEIC/HEIF, GIF, WebP, TIFF, BMP, AVIF, JPEG XL, PSD, ICO |
| RAW    | DNG, CR2, CR3, NEF, NRW, ARW, ORF, RW2, RAF, SRW, PEF, RWL, 3FR, ERF, KDC, MRW, X3F |
| Vector | SVG |
| 3D     | STL |
| Video  | MP4, MOV, M4V |
| Documents | PDF |

Image decoding is done by macOS, so format support (for example AVIF, JPEG XL and individual RAW cameras)
depends on your macOS version.

## Requirements

- macOS 14 Sonoma or later
- Apple silicon or Intel Mac

## Install

### Homebrew (recommended)

```sh
brew install --cask SriharshaShesham/tap/pixlok
```

The cask removes the macOS quarantine flag after installing, so Pixlok opens straight away.

Pixlok was previously called Picsl. If you installed Picsl with Homebrew, switch over once with
`brew update && brew upgrade --cask SriharshaShesham/tap/pixlok`; after that, normal `brew upgrade` keeps it current.
Your settings carry over. If you had made Picsl your default viewer, click **Make default viewer** in Settings
again, because macOS records the default app per app.

### Manual download

1. Download `Pixlok-<version>.zip` from the [Releases](https://github.com/SriharshaShesham/Pixlok/releases) page.
2. Unzip it and drag **Pixlok.app** to your Applications folder.

Pixlok is free and is not notarized by Apple, so on first launch macOS says it "could not verify" the app. To
open it, either:

- go to **System Settings → Privacy & Security**, scroll down and click **Open Anyway**, or
- run this in Terminal:

  ```sh
  xattr -dr com.apple.quarantine /Applications/Pixlok.app
  ```

You only need to do this once.

### Updates

Once a day Pixlok asks GitHub whether a newer release exists, and if so shows what's new with a link to
download it (and the `brew upgrade` command, if you installed with Homebrew). It never downloads or installs
anything on its own, and it sends nothing but that one request. Turn it off, or check by hand, in
**Settings → Updates** or **Pixlok → Check for Updates…**.

## Keyboard shortcuts

| Action | Shortcut |
| ------ | -------- |
| Previous / next file | ← / →, Page Up / Page Down |
| First / last file | Home / End |
| Next image | Space (play/pause for videos) |
| Zoom in / out | ⌘+ (or ⌘=) / ⌘− |
| Actual size | ⌘0 |
| Zoom to fit | ⌘9 |
| Rotate left / right | ⌘L / ⌘R |
| Slideshow | F5 or ⌘⇧S (Esc to stop) |
| Show info | ⌘I |
| Full screen | ⌃⌘F (Esc to leave) |
| Move to Trash | Delete or ⌘⌫ |
| Show in Finder | ⌘⇧R |
| Edit in external editor | ⌘E |
| Open file / folder | ⌘O / ⌘⇧O |
| New window / tab | ⌘N / ⌘T |
| Search a PDF | ⌘F, then ⌘G / ⌘⇧G |
| Print | ⌘P |
| Page Setup | ⌘⇧P |
| Settings | ⌘, |

**While editing**

| Action | Shortcut |
| ------ | -------- |
| Start editing | E or ⌘⇧E |
| Save edits | ⌘S |
| Cancel editing (or cancel the crop) | Esc |
| Apply crop | Return |
| Compare with the original | hold `\` |
| Rotate left / right | ⌘L / ⌘R |

**While editing a PDF**

| Action | Shortcut |
| ------ | -------- |
| Undo / redo | ⌘Z / ⌘⇧Z |
| Delete the selected annotation | Delete |
| Nudge it (10 pt with Shift) | arrow keys |
| Back to the Select tool, deselect, leave | Esc |
| Save | ⌘S |

## Build from source

Pixlok builds with the Xcode **Command Line Tools** alone; no Xcode project or Swift package is needed.

```sh
xcode-select --install   # if the Command Line Tools are not installed yet

./build.sh               # debug build -> build/Pixlok.app
./build.sh run [file]    # build, then open the app (optionally with a file)
./build.sh release       # optimized universal build (Apple silicon + Intel)
./build.sh dist          # release build packaged as a zip for distribution
./build.sh typecheck     # fast type-check only
```

The first build compiles the system module cache and can take a couple of minutes; later builds are much faster.

## License

[MIT](LICENSE) © 2026 Sriharsha Shesham

Pixlok is an independent project and is not affiliated with or endorsed by Microsoft. Windows is a trademark of
Microsoft Corporation.
