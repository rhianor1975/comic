# Comic and Comics Server

Two small apps for reading the comics you already have. For Mac, Windows and Linux.

- **Comic** opens a comic and gets out of the way. No library, no account, nothing to set up.
- **Comics Server** shows your comics folder in the browser of any device at home, laid out exactly as it is on disk.

Both can read **panel by panel**. Your comics are only ever read, never changed.

**[Download the apps](https://github.com/rhianor1975/comic/releases/latest)** · [Reading keys](docs/reading.md) · [Comics Server in detail](docs/server.md) · [How it is built](docs/building.md)

![Comics Server in the browser: folders on the left, covers on the right](docs/pictures/library.jpg)

<table>
  <tr>
    <td align="center" width="42%"><img src="docs/pictures/page.jpg" alt="A whole page, with the background following the colour of its paper"><br><b>A whole page</b></td>
    <td align="center" width="42%"><img src="docs/pictures/panel.jpg" alt="One panel filling the window, the rest of the page darkened"><br><b>Panel by panel</b></td>
    <td align="center" width="16%"><img src="docs/pictures/phone.jpg" alt="One panel on a phone-sized screen"><br><b>On a phone</b></td>
  </tr>
</table>

## What is inside

- **Formats:** CBZ, CBR, CB7, ZIP, RAR, 7z, PDF and plain folders of pictures.
- **Panels** are found by the app itself, on your computer. It works well on ordinary pages; overlapping panels and very dark pages can still be cut wrongly.
- **Looks for old scans:** clean white paper, stronger colour, or smoothed printing dots, with one key.
- **Manga:** right to left, for the page, the panels and two-page view.
- **Your place** in each comic is remembered, even if the file is moved or renamed.
- **Next comic:** past the last page, one more step opens the next one in the folder.

## Comic

Open a comic with it, then: `→` next, `←` back, `1` whole page, `2` full width, `3` panel by panel, `C` change the look,
`M` manga, `D` two pages, `F` full screen, `?` all the keys.

## Comics Server

1. Start it and choose the folder that holds your comics. On Linux, unpack it and run `./comics-server --folder ~/Comics`.
2. Your library opens at `http://127.0.0.1:7788`.
3. To read on a phone or tablet, tick **Allow Other Devices on My Network** in its menu (on Linux: `--lan`).

It is for your home network. A password is optional, under Settings. The connection is not encrypted, so don't put it
straight on the internet.

## Licence

The code is under the MIT licence ([LICENSE](LICENSE)). It comes with other people's unpackers under their own licences:
[libarchive, unar and the libraries they need](Vendor/unpacker) in the Mac apps, and [UnRAR](rust/vendor/unrar_sys/vendor/unrar/license.txt)
in the Linux and Windows ones, which may not be used to make a RAR-compatible archiver.

The comics in the pictures were drawn for this page.
