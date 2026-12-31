# XDM

Download manager for Intel Macs with macOS Tahoe: Swift, AppKit, no dependencies, and a Chrome extension. Start with
[docs/DESIGN.md](docs/DESIGN.md); measurements and their consequences are in [docs/RESEARCH.md](docs/RESEARCH.md).

- One branch per version (`version-4.0`). Commit and push there; no pull requests unless asked.
- The version number is in `Extension/manifest.json` only. Every version gets an entry in CHANGELOG.md.
- The windows are their own process (`XDM --window`), so they may use more, but nothing in them may run while there is nothing to
  show. `Look.swift` has the cards, buttons and tabs everything is made of; use those and system colours.
- Only yt-dlp (videos) and gallery-dl (photos) read websites, and FFmpeg joins and converts. Do not add others.
  The Grabber only lists links in a page's HTML.
- The program in the background has to stay below about 12 MB. No windows, SF Symbols or `URLSession` in it.
- `XDMCore`, `xdm` and `xdm-host` also build on Linux (`libcurl4-openssl-dev`, `zip`). `XDMApp` and `xdm-js` need a Mac; the
  workflow builds and tests them at every push.
- Tests: `scripts/test.sh`, then `scripts/test-browser.sh`. They need FFmpeg 7 or newer (`XDM_FFMPEG`).
- `python3 scripts/gallery-sites.py` renews `Extension/galleries.js`.
