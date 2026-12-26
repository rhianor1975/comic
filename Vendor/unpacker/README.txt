bsdtar 3.8.9 (libarchive) and the libraries it needs, x86_64, for macOS 12 and later.
The bsdtar in macOS 12 (3.5.1) cannot unpack many .cbr files ("Parsing filters is unsupported").
Taken from Homebrew's bottles; library paths made relative with install_name_tool.
unar 1.10.8 (The Unarchiver, LGPL), x86_64: used only for what bsdtar cannot unpack, such as RAR 2.0.
Source: https://github.com/MacPaw/XADMaster. Tested on macOS 12.7.6.
