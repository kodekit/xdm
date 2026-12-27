# XDM

A small, native download manager for Intel Macs with macOS 26 Tahoe (runs from macOS 13 on).

- **A button on every video** in Chrome, Edge, Brave and their relatives, with a choice of qualities: 4K to 360p, M4A, MP3.
- **YouTube, Instagram, Facebook** and everything else yt-dlp can read. Where a site asks for a sign-in, XDM uses the one in your browser.
- **Streams without a link**: HLS (`.m3u8`, `.ts`), also when the page hides the address, uses it only once or encrypts the pieces.
- **Parallel downloads**: up to 32 connections per file, several files at a time, speed limit, pause and resume, even after a restart.
- **Ordinary downloads** move from the browser to XDM by themselves.

![The button on a video, with its qualities](docs/images/button.jpg)

![The list of downloads](docs/images/list.png)

<sub>Film in the pictures: <a href="https://video.blender.org/w/8B5QmoLSS3mWJ4fmZZu3Ye">Spring</a> by Blender Studio, CC BY.</sub>

## Install

1. Get `XDM.dmg` from the results of the workflow *macOS Tahoe (Intel)* under *Actions*, or [build it](#build-it-yourself).
   Open it and drag XDM into *Applications*.
2. Open XDM. It is not signed with a paid Apple certificate, so macOS refuses the first time. Go to
   *System Settings → Privacy & Security*, scroll down and click **Open Anyway**. The button is there for about an hour
   after the attempt.

   Or do the same in Terminal:

   ```bash
   xattr -dr com.apple.quarantine /Applications/XDM.app
   ```

3. XDM fetches yt-dlp by itself (about 56 MB) and keeps it up to date.

### Set up the browser

In XDM choose *Help → Set Up Browser…* and follow the three steps:

1. Open `chrome://extensions` and turn on **Developer mode**, top right. In Edge the switch is in the bar on the left, which
   a small window hides behind ☰.
2. Drag the folder *Chrome Extension* onto that page. Or click *Copy Path* in XDM and **Load unpacked** on the page, press
   ⇧⌘G, paste, and press Return twice. If Chrome shows a list of files instead, Developer mode is still off.
3. Reload pages that were already open.

After an update of XDM, click the round arrow on XDM's card in `chrome://extensions` once.

## Use

Move the pointer over a video, click **Download**, pick a quality. The toolbar icon lists all videos and streams of a page,
and the context menu has *Download link with XDM*. In the app, ⌘V adds the links you have copied.

XDM offers H.264 first, because it plays everywhere. Above 1080p YouTube has only VP9 and AV1, and so do some videos on
Facebook. QuickTime Player on an Intel Mac cannot show these; VLC, IINA and Chrome can.

| Key | |
| --- | --- |
| ⌘N, ⌘V | Add a download, add the copied links |
| Space | Pause or resume |
| Return | Open the file |
| ⌫ | Remove from the list |
| ⌘R | Show in Finder |

Every option of yt-dlp can be used: for one download under *Options for yt-dlp* in the Add window, or for all of them in
*Settings → Videos*. yt-dlp then does the whole download itself.

### Command line

```bash
/Applications/XDM.app/Contents/Helpers/xdm look "https://www.instagram.com/reel/…"
```

```bash
/Applications/XDM.app/Contents/Helpers/xdm get "https://www.youtube.com/watch?v=…" --quality 1080
```

Control-C stops a download and clears it away. A live recording ends there and is kept.

## What it does not do

- Copy-protected streams (Netflix, Spotify, Disney+ and so on). They are recognised and refused.
- Sites that insist on a robot check. YouTube does so in some networks. Signing in to YouTube in the browser usually helps.

## Privacy

XDM talks to the sites you download from and to GitHub for yt-dlp, and to nobody else. It uses the browser's cookies only
when a site asks for a sign-in; *Settings → Videos* turns that off. They are removed as soon as the download is done.

## Build it yourself

Needs Xcode 26 or its command line tools.

```bash
scripts/build-app.sh
```

This makes `build/XDM.app` and `build/XDM.dmg`. The first time it also builds FFmpeg from source, which takes about three
minutes. `ARCH=arm64 scripts/build-app.sh` builds for Apple silicon.

How it works and why is described in [docs/DESIGN.md](docs/DESIGN.md) and [docs/RESEARCH.md](docs/RESEARCH.md).

### Tests

```bash
scripts/test.sh
```

```bash
scripts/test-browser.sh
```

The workflow *macOS Tahoe (Intel)* builds and tests everything on GitHub's Intel Macs at every push, and its results contain
`XDM.dmg`. This is free as long as the repository is public. For a private one GitHub charges for minutes on a Mac.

## Licences

The app contains [FFmpeg](https://ffmpeg.org) (LGPL 2.1) and [LAME](https://lame.sourceforge.io) (LGPL 2), built from the
sources that `scripts/build-ffmpeg.sh` names. The only change is one line less in LAME's list of symbols. [yt-dlp](https://github.com/yt-dlp/yt-dlp) (Unlicense) is
downloaded separately. Please respect the rights of the people whose work you download.
