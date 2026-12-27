# XDM

A small, native download manager for Intel Macs with macOS 26 Tahoe (runs from macOS 13 on).

- **A button on every video** in Chrome, Edge, Brave and their relatives. While you watch, XDM already finds out what there is,
  so the list of qualities is there when you click.
- **Four tools to choose from**: yt-dlp, Lux, you-get and gallery-dl, each with a page of its own in the menu, because each
  finds different things. XDM installs them from their makers when they are needed, and keeps them up to date.
- **YouTube, Instagram, Facebook** and thousands of other sites, with the sign-in from your browser where a site asks for one.
- **Streams without a link**: HLS (`.m3u8`, `.ts`), also when the page hides the address, uses it only once or encrypts the pieces.
- **Parallel downloads**: up to 32 connections per file, several files at a time, speed limit, pause and resume, even after a
  restart, and even if the link has died in the meantime: give it a new one and it goes on where it stopped.
- **Original files first**, as the site has them, without converting. If you want another format, there are 32.
- **Light**: about 6 MB of memory in the background, also while it downloads.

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

3. XDM fetches yt-dlp by itself. The other tools come when you use them for the first time.

### Set up the browser

In XDM choose *Help → Set Up Browser…* and follow the three steps:

1. Open `chrome://extensions` and turn on **Developer mode**, top right. In Edge the switch is in the bar on the left, which
   a small window hides behind ☰.
2. Drag the folder *Chrome Extension* onto that page. Or click *Copy Path* in XDM and **Load unpacked** on the page, press
   ⇧⌘G, paste, and press Return twice. If Chrome shows a list of files instead, Developer mode is still off.
3. Reload pages that were already open.

After an update of XDM, click the round arrow on XDM's card in `chrome://extensions` once.

## Use

Move the pointer over a video, click **Download**, pick a quality. When the button names one, such as *Download · 1080p*, the
list is ready. The tabs at the top of the list ask another tool. *Original formats* at the end shows every track the site has,
each as it is.

The toolbar icon lists all videos and streams of a page, and the context menu has *Download link with XDM*. In the app, ⌘V adds
the links you have copied, and *Read by* in the Add window chooses the tool.

XDM offers H.264 first, because it plays everywhere. Above 1080p YouTube has only VP9 and AV1, and so do some videos on
Facebook. QuickTime Player on an Intel Mac cannot show these; VLC, IINA and Chrome can.

| Key | |
| --- | --- |
| ⌘N, ⌘V | Add a download, add the copied links |
| Space | Pause or resume |
| Return | Open the file |
| ⌘I, or ⓘ in the row | Properties |
| ⌘R | Show in Finder |
| ⌘T | Run a command |
| ⌫ | Remove from the list |

Closing the last window leaves only the menu bar item, and downloads go on. ⌘Q ends XDM.

### Properties, and links that have expired

Properties show the link, the web page, where the file goes and what is left. Name and folder can be changed while a download
is running. If the link has expired:

- paste a new one and click **Use This Link**, or
- click **Get New Link from Web Page**, and click *Download* there again. XDM recognises that it is the same file.

It checks that the new file has the same size before it goes on, and asks if it cannot be sure. For videos from yt-dlp and the
other tools this happens by itself.

### Sign-ins

If a site asks for a sign-in, XDM uses the one in your browser, just for that download. To use it for links you paste into the
app as well, open the site, click XDM in the toolbar and turn on **Keep my sign-in**. *Settings → Sign-ins* lists what is kept,
removes it, and takes cookies from a file. All four tools use it.

### Convert

XDM keeps what the site has. *Convert To* in the context menu makes something else out of a finished file, next to it:

- video: MP4, MKV, MOV, WebM, AVI, MPEG-2, WMV, OGV, with H.264, HEVC, AV1, VVC, VP8, VP9, MPEG-4, Theora, ProRes, DNxHR or FFV1
- sound: MP3, AAC, ALAC, FLAC, WAV, AIFF, Opus, Vorbis, AC-3, E-AC-3, DTS, TrueHD, MP2, WMA, TTA, WavPack

The first time this needs the complete FFmpeg, which XDM then fetches (95 MB). Joining picture and sound and making MP3s works
without it.

### Run the tools yourself

*Tools → Run a Command…* (⌘T) runs yt-dlp, Lux, you-get and gallery-dl with whatever you type, and nothing else. *Settings →
Tools* has options for all downloads with a tool, and gallery-dl's own configuration file.

The same in Terminal:

```bash
/Applications/XDM.app/Contents/Helpers/xdm run gallery-dl --list-extractors
```

```bash
/Applications/XDM.app/Contents/Helpers/xdm look "https://www.instagram.com/reel/…" --with lux
```

```bash
/Applications/XDM.app/Contents/Helpers/xdm get "https://www.youtube.com/watch?v=…" --quality 1080
```

`xdm` without anything lists all commands. Control-C stops a download and clears it away. A live recording ends there and is
kept.

## What it does not do

- Copy-protected streams (Netflix, Spotify, Disney+ and so on). They are recognised and refused.
- Sites that insist on a robot check. YouTube does so in some networks. Signing in to YouTube in the browser usually helps.

## Privacy

XDM talks to the sites you download from, to the sources of its tools listed below, and to nobody else. It uses the browser's
cookies only when a site asks for a sign-in, and removes them as soon as the download is done; *Settings → Sign-ins* turns that
off. Sign-ins you keep are stored in a file only you can read. Anyone who has these cookies can use your account.

*Fetch the qualities in advance* in the extension means that XDM reads the page of a video you play or point at. It can be
turned off there.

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
sources that `scripts/build-ffmpeg.sh` names. The only change is one line less in LAME's list of symbols.

Downloaded when needed, and checked against the makers' checksums:

| | From | Licence |
| --- | --- | --- |
| [yt-dlp](https://github.com/yt-dlp/yt-dlp), [you-get](https://github.com/soimort/you-get), [gallery-dl](https://github.com/mikf/gallery-dl) | pypi.org | Unlicense, MIT, GPL 2 |
| [Lux](https://github.com/iawia002/lux) | its releases on GitHub | MIT |
| [Python](https://github.com/astral-sh/python-build-standalone), which runs the first three | its releases on GitHub | PSF |
| [FFmpeg, complete](https://ffmpeg.martin-riedl.de) | martin-riedl.de. FFmpeg itself only publishes source code. XDM also checks the signature | GPL |
| [PhantomJS](https://phantomjs.org), for a few sites such as iq.com | its npm package's releases on GitHub | BSD |

Please respect the rights of the people whose work you download.
