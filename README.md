# XDM

A small, native download manager for Intel Macs with macOS 26 Tahoe (runs from macOS 13 on).

- **A button on every video** in Chrome, Edge, Brave and their relatives. While you watch, XDM already finds out what there is,
  so the list of qualities is there when you click.
- **A button on photos** on the 400 sites that [gallery-dl](https://github.com/mikf/gallery-dl) knows, such as Instagram, X,
  Reddit, Pinterest and Flickr: one picture, the whole post or a whole profile.
- **Two tools do the reading**: yt-dlp for videos and gallery-dl for photos. XDM installs them from their makers when they are
  needed, and keeps them up to date.
- **YouTube, Instagram, Facebook** and thousands of other sites, with the sign-in from your browser where a site asks for one.
- **Streams without a link**: HLS (`.m3u8`, `.ts`), also when the page hides the address, uses it only once or encrypts the pieces.
- **Parallel downloads**: up to 32 connections per file, several files at a time, speed limit, pause and resume, even after a
  restart, and even if the link has died in the meantime: give it a new one and it goes on where it stopped.
- **Queues and hours**: queues with their own limits, which download only at night or on weekends if you like.
- **Many at once**: a list of links, numbered links, or all files a page links to.
- **Original files first**, as the site has them, without converting. If you want another format, there are 32.
- **Light**: 6 to 8 MB of memory in the background, also while it downloads.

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

3. XDM fetches yt-dlp by itself. gallery-dl comes when you use it for the first time.

### Set up the browser

In XDM choose *Help → Set Up Browser…* and follow the three steps:

1. Open `chrome://extensions` and turn on **Developer mode**, top right. In Edge the switch is in the bar on the left, which
   a small window hides behind ☰.
2. Drag the folder *Chrome Extension* onto that page. Or click *Copy Path* in XDM and **Load unpacked** on the page, press
   ⇧⌘G, paste, and press Return twice. If Chrome shows a list of files instead, Developer mode is still off.
3. Reload pages that were already open.

After an update of XDM, click the round arrow on XDM's card in `chrome://extensions` once.

## Use

Move the pointer over a video, click **Download**, pick a quality. XDM looks them up as soon as the page is open or
the video plays, so the list is there at once. *Original formats* at the end shows every track the site has, each as it is.

On sites with photos, move the pointer over one and click **Photos**. The list has every file of the post, and *All files* at the
top puts them into a folder. For everything on a page, such as a profile or a search, open that page and click XDM in the toolbar.
Many of these sites, Instagram among them, want you to be signed in. XDM then uses the sign-in in your browser.

The toolbar icon lists all videos and streams of a page, and the context menu has *Download link with XDM*. In the app, ⌘V adds
the links you have copied, and *Read by* in the *New Download* window chooses the tool.

XDM offers H.264 first, because it plays everywhere. Above 1080p YouTube has only VP9 and AV1, and so do some videos on
Facebook. QuickTime Player on an Intel Mac cannot show these; VLC, IINA and Chrome can.

| Key | |
| --- | --- |
| ⌘N, ⌘V | Add a download, add the copied links |
| ⌘B, ⌘G | Batch download, Grabber |
| ⌘1 to ⌘6 | Downloads, Videos, Galleries, Scheduler, Queues, Settings |
| ⌘F | Search |
| Space | Pause or start |
| Return | Open the file |
| ⌘I | Properties: change name, link and folder |
| ⌃⌘S, ⌃⌘I, ⌃⌘J | Show or hide sidebar, details, speed |
| ⌘R | Show in Finder |
| ⌘T | Run a command |
| ⌫ | Remove from the list |

Closing the last window leaves only the menu bar item, and downloads go on. ⌘Q ends XDM.

### The window

The sidebar narrows the list down to a state, a category or a queue. *Videos* and *Galleries* show what yt-dlp and gallery-dl have
fetched, with a field for the next link. A click on a column heading sorts, a third one brings back the newest first. The checkboxes
and the selection are the same thing. The button with the sliders shows and hides the sidebar, the details and the speed; in a
small window the details and the speed make room for the list by themselves.

### Queues and schedule

*Queues* adds queues and limits how many of their downloads run at once. A right-click on a download, or its details, puts it into
one. *Scheduler* gives a queue hours and days. Outside of them its downloads wait; those that run are paused at the end and go on the
next time. **Start** on a download works at any time. XDM has to be running and the Mac awake: it does not wake a sleeping Mac.

### Batch and Grabber

*Batch* takes one link per line, or a text file. `https://example.com/photo[001-120].jpg` stands for 120 links, `part[a-f].zip` for six.

*Grabber* reads one web page and lists the files it links to. It does not run the page's JavaScript and does not follow links to other
pages. For videos and photos use the tabs of the same name.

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
removes it, and takes cookies from a file. Both tools use it.

### Convert

XDM keeps what the site has. *Convert To* in the context menu makes something else out of a finished file, next to it:

- video: MP4, MKV, MOV, WebM, AVI, MPEG-2, WMV, OGV, with H.264, HEVC, AV1, VVC, VP8, VP9, MPEG-4, Theora, ProRes, DNxHR or FFV1
- sound: MP3, AAC, ALAC, FLAC, WAV, AIFF, Opus, Vorbis, AC-3, E-AC-3, DTS, TrueHD, MP2, WMA, TTA, WavPack

The first time this needs the complete FFmpeg, which XDM then fetches (95 MB). Joining picture and sound and making MP3s works
without it.

### Run the tools yourself

*Tools → Run a Command…* (⌘T) runs yt-dlp and gallery-dl with whatever you type, and nothing else. *Settings →
Tools* has options for all downloads with a tool, and gallery-dl's own configuration file.

The same in Terminal:

```bash
/Applications/XDM.app/Contents/Helpers/xdm run gallery-dl --list-extractors
```

```bash
/Applications/XDM.app/Contents/Helpers/xdm get "https://www.instagram.com/p/…" --with gallery-dl --quality all
```

```bash
/Applications/XDM.app/Contents/Helpers/xdm get "https://www.youtube.com/watch?v=…" --quality 1080
```

`xdm` without anything lists all commands. Control-C stops a download and clears it away. A live recording ends there and is
kept.

## What it does not do

- Copy-protected streams (Netflix, Spotify, Disney+ and so on). They are recognised and refused.
- One picture out of a page with many posts, if you gave gallery-dl options of your own in *Settings*: it counts per post and may
  bring another one. Without such options XDM fetches the picture itself, and it is always the right one.
- Sites that insist on a robot check. YouTube does so in some networks. Signing in to YouTube in the browser usually helps.

## Privacy

XDM talks to the sites you download from, to the sources of its tools listed below, and to nobody else. It uses the browser's
cookies only when a site asks for a sign-in, and removes them as soon as the download is done; *Settings → Sign-ins* turns that
off. Sign-ins you keep are stored in a file only you can read. Anyone who has these cookies can use your account.

*Fetch the qualities in advance* in the extension means that XDM reads the page of a video you open, play or point at. If
the site asks for a sign-in, it only gets it for the video the open page is about. It can be turned off there.

## Build it yourself

Needs Xcode 26 or its command line tools.

```bash
scripts/build-app.sh
```

This makes `build/XDM.app` and `build/XDM.dmg`. The first time it also builds FFmpeg from source, which takes about three
minutes. `ARCH=arm64 scripts/build-app.sh` builds for Apple silicon.

How it works and why is described in [docs/DESIGN.md](docs/DESIGN.md) and [docs/RESEARCH.md](docs/RESEARCH.md). What changed
from version to version is in [CHANGELOG.md](CHANGELOG.md).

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
| [yt-dlp](https://github.com/yt-dlp/yt-dlp), [gallery-dl](https://github.com/mikf/gallery-dl) | pypi.org | Unlicense, GPL 2 |
| [Python](https://github.com/astral-sh/python-build-standalone), which runs both | its releases on GitHub | PSF |
| [FFmpeg, complete](https://ffmpeg.martin-riedl.de) | martin-riedl.de. FFmpeg itself only publishes source code. XDM also checks the signature | GPL |

Please respect the rights of the people whose work you download.
