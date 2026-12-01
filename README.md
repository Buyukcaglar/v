# V

A small, fast image viewer for macOS, in the style of the Picasa Photo Viewer. The desktop dims, the
photo grows out of the middle of the screen, and a filmstrip of the folder's other photos sits
along the bottom. Close it and it's gone.

V is a single native AppKit app written in Swift, with no dependencies. It opens anything ImageIO can
decode: JPEG, HEIC, PNG, TIFF, GIF (animated), WebP, AVIF, camera RAW and more.

## Features

- Opens instantly from Finder and shows a sharp photo in tens of milliseconds, even in folders of
  10,000 photos.
- Keeps memory low while browsing: only the current photo and its neighbours stay decoded, at the
  size your screen needs. Full resolution is loaded only when you zoom in past that.
- Zoom around the pointer with the mouse wheel or a trackpad pinch, and pan by dragging. 1:1 shows
  the photo at its actual size, and Return fits it again. Each photo keeps its zoom and pan until
  V quits.
- Mark up photos with ellipses, rounded rectangles, arrows, line arrows and lines, in 16 colours
  and three line widths. Move and resize them afterwards, and save a copy with the marks drawn in
  next to the photo.
- Slideshow, rotate, copy, show in Finder and move to Trash.
- Can make itself the default viewer for every image type in one step.

## Requirements

macOS 13 Ventura or later, on Apple silicon or Intel.

## Install

Download `V.zip` from the [latest release](https://github.com/Buyukcaglar/v/releases/latest), unzip
it and move `V.app` to Applications.

V isn't notarized, so macOS blocks the first launch. Either open it once and choose **Open Anyway**
in System Settings › Privacy & Security, or clear the download flag in Terminal:

```bash
xattr -dr com.apple.quarantine /Applications/V.app
```

To make V your default image viewer, choose **V › Make Default Image Viewer**.

## Build from source

The Xcode command-line tools are enough; there is no Xcode project.

```bash
./build.sh
```

This builds a universal `build.noindex/V.app`. `./install.sh` copies it to `/Applications` and makes
it the default viewer for all image types. That rewrites the Launch Services handler table and
restarts `lsd`.

## Keys

| Key | Action |
|---|---|
| → ↓ Space Page Down | Next photo |
| ← ↑ ⇧Space Page Up | Previous photo |
| Home / End | First / last photo |
| + / − | Zoom in / out |
| 0 or 1, ⌘0 | Actual size |
| Return, 9, ⌘9 | Zoom to fit |
| ⌘L / ⌘R | Rotate left / right |
| P | Pen on / off |
| Hold Space (pen on) | Pan instead of drawing |
| ⌘S, ⌃S | Save a copy with the marks |
| ⌘Z / ⇧⌘Z | Undo / redo a change to the marks |
| Delete (pen on) | Delete the selected mark |
| ⇧⌘F | Start slideshow |
| ⌘F, ⌃F | Hide / show the filmstrip |
| ⌘C | Copy |
| ⇧⌘R | Show in Finder |
| ⌘⌫ | Move to Trash |
| Esc, ⌘W | Deselect the mark, put the pen away, stop slideshow / close |

Clicking the dimmed background also closes the viewer. Right-clicking the photo offers Copy Image and
Show in Finder.

## Marking up photos

With the pen on, the shapes, colours and line widths take the filmstrip's place. Pick a shape and
drag across the photo to draw it:

- **Ellipse** and **rounded rectangle** span the drag; hold ⇧ for a circle or square, or ⌥ to draw
  from the centre.
- **Arrow** (a block arrow), **line arrow** and **line** run from where the drag starts to where it
  ends, so an arrow points whichever way you drag; hold ⇧ to keep them to 45° steps.

Click a mark to select it. Drag it to move it, or drag one of its handles to resize it: the corners
and sides of a box, or either end of an arrow or line, which also turns it to point elsewhere (⇧
again keeps 45° steps). Delete removes the selected mark, and Esc lets go of it. To mark another part of a
zoomed-in photo, hold Space and drag to pan; Space doesn't turn to the next photo while the pen is
on. Lines are 1, 3 or 5 pixels on screen at the zoom you draw at, so at 1:1 they are that many
pixels of the photo. The marks stay on the photo, turned and zoomed with it, until the viewer
closes; V asks before closing with marks that aren't saved.

⌘S saves a copy with the marks drawn in next to the photo, as `IMG_1234_marked.JPG`, upright and
turned as on screen. Formats macOS can't write, such as camera RAW and WebP, are saved as JPEG (PNG
when they have transparency), and an animated GIF is saved as a still.

## Performance tools

`tools/perf/run.sh` builds a harness from the current sources and measures decode cost, memory
and responsiveness on synthetic photos (about 230 MB, made once in `$TMPDIR`). The window it
drives is invisible. `docs/performance-audit.md` explains the measurements.

## License

[MIT](LICENSE). V is not affiliated with Google; Picasa is a trademark of Google LLC.
