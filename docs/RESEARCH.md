# Research

What was found out before and while building XDM, and what followed from it. Everything marked *measured* was
tried in December 2026, on macOS 26.7 (Tahoe) in a virtual machine on an Intel Core i7-8700B, or in a Linux container.

## Platform: Tahoe on Intel

| Finding | Consequence |
| --- | --- |
| macOS 26 is the last macOS for Intel Macs. | The app is built for x86_64. The code also compiles for arm64 (`ARCH=arm64`). |
| QuickTime Player and Finder previews on Intel Macs cannot show AV1 or VP9. | H.264 with AAC in MP4 is offered first. The other encodings are one click away. |
| GitHub offers `macos-26-intel`, a Tahoe virtual machine on Intel hardware. | The app is built and tested there, on the kind of processor it is meant for. |
| macOS may ask the user when an app reads the clipboard without a paste. | XDM never watches the clipboard. ⌘V in the list opens the Add window with the link. |
| *Measured*: macOS does not ask before XDM puts a new file into *Downloads*, and a No entered by hand changes nothing. | No question at the first download. Should another folder or disk be refused, the message says where to allow it. |
| *Measured*: 0.1 to 0.2 seconds after a click on a notification, macOS also tells the app to open. | XDM ignores that if the Finder shows the file. Its window would cover the Finder's. |
| On GitHub's virtual Macs the icon service of macOS crashes, and Chrome waits for it at every download. | `scripts/vm-icons.sh` repairs it there. Real Macs do not need this. |
| Apps without a paid Apple certificate have to be allowed once under Privacy & Security. | The README explains it. `SIGN_IDENTITY` signs with a certificate if you have one. |

## Memory

Version 1 took about 40 MB with its window open, which was one program for everything. *Measured* on Tahoe, as the Activity
Monitor counts it (physical footprint), with small programs written for the purpose:

| A program with | MB |
| --- | --- |
| a menu bar item | 2.7 |
| a menu bar item with an icon it draws itself | 4.5 |
| one empty window | 8.2 |
| a window with a table | 9.6 |
| a window with a table and a sidebar | 12.5 to 14.8 |

- So no program with windows can stay below 9 MB, whatever it does. And after its window is closed, macOS keeps nearly all of
  that memory until the program ends. Two programs solve both.
- Downloading in version 1, without a window: usually 11.5 MB, at most 17.3, nearly all of it in `URLSession`. The same engine
  on top of the libcurl in macOS: 4.0 to 4.6 MB for the whole program, with the same speed.
- The background program of 2.0 and 3.0, on the same kind of machine: 6.3 and 6.3 MB idle, 7.3 and 7.5 while downloading, 7.1 and
  7.2 with the window open. The window itself takes 21 MB in both, and nothing once it is closed.
- Small things add up: icons from SF Symbols, `FileHandle` and JSON of any size leave buffers behind. XDM draws its menu bar
  icon itself, reads files with plain system calls, and hands freed memory back to macOS when a job is done.

## Speed

- *Measured* on YouTube's servers with ranges of 10 MB: 10.5 MB/s over one connection, 20.7 over four, 37.1 over eight.
  Requests for more than 10 MB at once are slowed down on purpose, so XDM never asks for more there.
- Requests that share a `URLSession` or a libcurl handle can end up on one HTTP/2 connection, which would quietly turn
  "8 connections" into one. XDM uses HTTP/1.1 with libcurl, and a session of its own for every connection with `URLSession`.
- *Measured* with a server that counts, 40 MB at 5 MB/s per connection: 8.4 s with one connection, 2.8 with four,
  1.4 with eight, 1.1 with sixteen. The server saw as many connections as asked for, and one more for the lookup.
- A speed limit cannot rely on `URLSessionTask.suspend()`. *Measured* at a limit of 4 MB/s: a suspended transfer went on
  receiving, all 400 MB in under a second. If the receiving code waits instead, the limit holds to within a few percent
  and memory grows by 5 MB. `URLSession` takes that waiting for silence of the server, so XDM keeps its own clock.
- *Measured*: `URLSession` hands over up to 4 MB at once per connection. What is already on its way cannot be held back. Under a
  limit XDM therefore asks for small ranges, opens fewer connections, and counts what arrives bit by bit.
- *Measured*: if a server hangs up in the middle, macOS drops what has arrived but was not handed over yet, which can be
  everything, 250 KB in the test. XDM asks for that part again and counts only what it has written.
- Many servers limit the number of connections, end them early or have no ranges at all. The engine starts with one
  request, adds connections once ranges have proven to work, splits the stretch that would finish last, and gives
  connections up when a server refuses them.

## Websites

- **yt-dlp** knows about 1750 kinds of pages and is the only realistic way to keep up with them. Sites change every few weeks, so
  it is not part of the app but installed and updated by it, checked against the published SHA-256 sums.
- **YouTube** makes players solve JavaScript puzzles. yt-dlp needs an external JavaScript engine for them and suggests
  Deno (about 100 MB). It also accepts QuickJS, which is driven by a very small command line. `xdm-js` offers that
  command line on top of JavaScriptCore, which is part of macOS: 60 KB instead of 100 MB. *Measured* against Node on a
  real YouTube puzzle: same answers.
- **The yt-dlp program**: the single-file build unpacks itself at every start, and every Python tool would bring a Python of its
  own. XDM installs one Python and the packages the makers publish on pypi.org. *Measured* on Tahoe: yt-dlp then starts in 0.7
  seconds, gallery-dl in 0.2.
- **Two tools are enough.** yt-dlp knows the most sites and all their formats, gallery-dl pictures and whole profiles. Version 2
  also had Lux and you-get. By December 2026 both failed on YouTube, so version 3 is without them.
- **iq.com** and a few others sign their requests in JavaScript that expects a browser, for which yt-dlp calls PhantomJS. That
  ended in 2018 and nobody mends its holes any more. `xdm-js` stands in for it under the name `phantomjs`: a page without
  drawing or network, in a JavaScript context of its own. *Measured*: iq.com's code gives the same signatures there as in
  PhantomJS. It gives wrong ones on purpose if, for example, `navigator` has properties of its own.
- **yt-dlp without a JavaScript engine** warns and then finds hardly any formats on YouTube. By itself it only looks for Deno.
  Version 2 named `xdm-js` to it for the button but not for typed commands, which therefore failed.
- **wetv.vip** lost its `__NEXT_DATA__` in 2026, which yt-dlp 2026.12.12 needs for the title and the episodes, not for the video.
  `Toolbox.launcher` takes them from the JSON-LD part of the page instead, if yt-dlp's own way fails. The player gets its playlist as
  text inside a JSONP answer, so no request for an m3u8 is ever made. 1080p of many episodes is only given to accounts that have it.
- **Real pages in tests**: some sites, wetv.vip for one, show no player to a browser without a window. `HEADED=1` with `Xvfb` helps.
- **gallery-dl 1.32** cannot do `--resolve-json` line by line if a page queues others: the jobs for those have no output
  (`'NoneType' object has no attribute 'write'`). `Toolbox.launcher` gives them one.
- **gallery-dl** waits for a minute and more when a site gets too many requests. That is right for a download, but not while
  someone looks at a menu, so XDM shortens it there and says what the matter is.
- **Instagram** has sound and picture together up to 720p and separate beyond. **Facebook** has two complete versions
  (SD, HD) and separate tracks. Both let public videos be read without signing in. If one asks for a sign-in, XDM tries
  again with the browser's cookies.
- **YouTube** refuses some networks, mostly data centres, with "confirm you're not a bot". XDM does not try to get
  around that. At home the browser's sign-in normally helps.

## Streams without a link (HLS, `.m3u8`, `.ts`)

- The playlist's address is often hidden: it has no `.m3u8` ending, works only once, or the page puts the playlist
  together itself. Watching the network is not enough, so a small script in the page also looks at the text that
  players read. Only text starting with `#EXTM3U` is of interest to it.
- Servers often check `Referer`, `User-Agent` and cookies. XDM repeats the request the way the page made it.
- Pieces may be encrypted with AES-128. The key is meant for any player and is simply loaded. Streams with real copy
  protection (Widevine, FairPlay, PlayReady, SAMPLE-AES) are recognised and refused.
- Picture and sound may be cut at different points or start at different times. Tests measure with a flash and a beep
  that they still fit together afterwards.

## Chrome

- Extensions reach a program on the computer only through *native messaging*. Chrome starts the program and accepts at
  most 1 MB per message from it. `xdm-host` passes messages on to the running app, or starts it.
- The background script of an extension is stopped after 30 seconds without work, so nothing important is only in memory.
  Waking it up takes time. *Measured* on a slow Mac: it had not begun 0.7 seconds after the click on the button. A quality
  chosen in the meantime waits for it.
- Since version 137 Chrome no longer loads extensions from the command line. Without the Chrome Web Store, the way in is
  *Load unpacked*, or dropping the folder onto the same page. *Measured* on macOS 26: both work in Chrome 159,
  and dropping also in Edge and Brave 159, up to "Connected ✓" in XDM and a finished video. With Developer mode off,
  Chrome opens a list of the dropped folder's files instead. The page, `chrome://extensions`, can be opened from outside
  on macOS. The tests use `Extensions.loadUnpacked` of the debugging interface and also pass in Edge.
- Chrome shows PNG icons only; an SVG named in the manifest is ignored. Everything else is drawn from `Extension/icon.svg`.
- Pages must not notice the button or break because of it. It lives in a closed shadow tree and is styled without
  inline style rules, so strict security policies do not matter.

## FFmpeg

Joining picture and sound and converting to MP3 needs FFmpeg. The usual ready-made build for Intel
Macs has 82 MB and is under the GPL. `scripts/build-ffmpeg.sh` builds one with only what XDM uses: 6 MB, LGPL, no
network access.

Facebook has many sizes only as VP9 with AAC. *Measured*: without its decoder for VP9, FFmpeg joins them into an MP4 that
does not describe the picture (an empty `vpcC` box), calls that a success, and Chrome refuses the file. Nothing is
decoded for the joining, but the decoder has to be there.

The small one stays, because it is enough for almost everything. For conversions XDM fetches a complete one, 95 MB. *Measured* on
Tahoe with that one, all 32 conversions work. What macOS itself can play of them, in QuickTime Player for example: MP4 and MOV
with H.264, HEVC, ProRes, MPEG-2; AAC, AC-3, AIFF, ALAC, E-AC-3, FLAC, MP2, MP3, Opus, Vorbis, WAV. Not on an Intel Mac: AV1, VVC, VP8,
VP9, DNxHR, FFV1, Theora, WMV, MPEG-4 in AVI, everything in MKV and WebM, DTS, TrueHD, TTA, WavPack, WMA. VLC and IINA play them.

## Sources

[gallery-dl](https://github.com/mikf/gallery-dl) ·
[Python builds](https://github.com/astral-sh/python-build-standalone) ·
[complete FFmpeg for Macs](https://ffmpeg.martin-riedl.de) ·
[macOS 26 on GitHub's machines](https://github.blog/changelog/2026-02-26-macos-26-is-now-generally-available-for-github-hosted-runners/) ·
[yt-dlp](https://github.com/yt-dlp/yt-dlp) and [its JavaScript engines](https://github.com/yt-dlp/yt-dlp/wiki/EJS) ·
[HLS, RFC 8216](https://datatracker.ietf.org/doc/html/rfc8216) ·
[Native messaging](https://developer.chrome.com/docs/extensions/develop/concepts/native-messaging) ·
[Life of a service worker](https://developer.chrome.com/docs/extensions/develop/concepts/service-workers/lifecycle) ·
[Removal of --load-extension](https://groups.google.com/a/chromium.org/g/chromium-extensions/c/1-g8EFx2BBY) ·
[URLSession and HTTP/2](https://forums.swift.org/t/single-urlsession-for-all-requests-versus-per-request-performance/68002/3) ·
[Clipboard access on macOS](https://developer.apple.com/documentation/appkit/nspasteboard/accessbehavior-swift.enum/default) ·
[Opening apps from unidentified developers](https://support.apple.com/guide/mac-help/open-a-mac-app-from-an-unidentified-developer-mh40616/mac) ·
[FFmpeg releases](https://ffmpeg.org/releases/) · [ready-made FFmpeg for Intel Macs](https://evermeet.cx/ffmpeg/)
