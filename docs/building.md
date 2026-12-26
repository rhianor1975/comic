# How it is built

Two programs from the same page and panel code. On the Mac they are native (Swift, AppKit); on Linux and Windows
they are in Rust, with [Tauri](https://tauri.app/) for the windows.

## Build & run

```bash
./build.sh -c release                    # compile (caches kept inside the project)
./scripts/make-app.sh                    # build and assemble both apps in dist/
open dist/Comic.app                # or: open -a dist/Comic.app "book.cbz"
```

Run the test suites (no GUI needed):

```bash
./.build/release/comicserver --selftest   # library rules on a throwaway folder
./.build/release/paneldump --selftest     # panel detector vs synthetic ground-truth layouts
./.build/release/paneldump --cameratest   # zoom/pan invariants
./.build/release/paneldump <comic> 5 --ascii   # inspect a real page + detected panels
```

Headless end-to-end run of the app (logs reader state, no keyboard needed):

```bash
COMICREADER_AUTOPLAY="guided,next,next,fitPage,next,spread,next" \
  ./dist/Comic.app/Contents/MacOS/Comic "book.cbz"
```

### Linux and Windows

`rust/` holds the same two programs for Linux and Windows: `engine` (comics, panels, library), `server`
(Comics Server without a window), `tray` (Comics Server for Windows, an icon by the clock with the Mac app's
menu) and `comic` (Comic, a Tauri window; its screen is in `rust/comic/ui`). They are built on a
PC with Linux, Docker, Rust and Node:

```bash
cd rust
linux/build.sh               # Comic as one AppImage, and comics-server
windows/build.sh             # comics-server.exe, and the installers of both apps
```

To try Comic's screen in a browser: `cd rust && cargo run --release -p engine --example try-comic -- "book.cbz"`.
It has the Mac app's keys except `4` (scroll), `E` (panel editor) and double-click. Its places and settings are
in `comic.json` in the app's data folder.

## How panel detection works

`PanelDetector` looks for gutters on a 600px-wide copy of the page:

1. The **paper colour** is read from the page edge, and only paper that joins up with that edge
   counts as gutter, so white balloons and captions inside a panel do not. Black pages work the
   same way with black.
2. The page is split along its **clearest gutter line**, then each half again. Lines may lean, and
   art or lettering may cross them, as long as artwork lies close along both sides.
3. On **dark pages** the art is often as black as the gutter, so straight edges count too: art that
   starts abruptly along both sides of a black line, or a long line where the picture changes.
4. Running heads and page numbers are dropped, and panels are ordered top-to-bottom, then
   left-to-right (reversed for R→L manga).

It was chosen by scoring several methods on hand-marked pages from real scans: 57 of 69 ordinary
pages completely right, and 11 of 16 dark pages kept aside from tuning. Overlapping panels, and
black areas inside a panel, still sometimes give a wrong cut.

Edits you make in the panel editor are stored per book in
`~/Library/Application Support/ComicReader/books/<hash>.json` alongside the last page read,
so hand-fixed pages are never overwritten by auto-detection.

## Layout

```
Sources/ComicReaderCore/   archive readers, page model, camera math, panel detector, store
Sources/ComicReaderApp/    AppKit viewer: ReaderView (canvas + editor), window controller, menus
Sources/ComicServerApp/    library, covers, web server, browser pages, menu-bar app
Sources/paneldump/         CLI harness + self-tests (detector, camera, orientation)
scripts/make-app.sh        .app bundle assembly
```

Formats: CBZ/ZIP (built-in reader), CBR/RAR + CB7/7z (via the bsdtar in `Vendor/unpacker`, packed into both apps, with unar for RAR 2.0). An archive holding
other comics instead of pages is read as one comic, its parts in order, PDF (PDFKit),
image folders.
