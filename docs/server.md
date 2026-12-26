# Comics Server in detail

On the Mac:

Lives in the menu bar and opens the library at `http://127.0.0.1:7788/`. Add one or more comics
folders from its menu; with several, each is a folder at the top. It only reads the collection; covers, progress and the file list are kept in
`~/Library/Application Support/ComicServer`.

- Answers only on this Mac until "Allow Other Devices on My Network" is ticked.
- No password unless you set one, under Settings on the page. It is asked once per device; changing
  it signs the others out. Forgotten: "Remove Password" in the menu. Traffic is plain HTTP, so use it
  at home, not straight on the internet.
- By touch: tap the right or left side to turn, the middle for the buttons, swipe, or pinch to zoom.
- Progress is tied to a comic's contents, so it follows moved and renamed files.
- If the share disconnects, the library stays and catches up on reconnection.
- Reader keys: arrows / space, `1` page, `2` width, `3` panels, `C` look, `D` two pages, `M` manga, `F` full
  screen, `Esc` back to the library.

Without the menu bar: `comicserver --headless --folder PATH [--folder PATH …] [--port N] [--lan] [--data DIR]`.
`--quiet` starts the app without opening the browser.

## Linux

`comics-server` is one plain program. The first time, tell it where the comics are; it remembers:

    chmod +x comics-server_1.0.0_linux_x64
    ./comics-server_1.0.0_linux_x64 --folder ~/Comics --lan

Leave out `--lan` to answer only on this computer. `--help` lists the rest. To start it with the computer, make it a
systemd user service.

## Windows

An icon by the clock with the same menu as on the Mac. It starts with Windows until you untick that. Covers, your
place in each comic and the settings are in `%LOCALAPPDATA%\ComicServer`.
