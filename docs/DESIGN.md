# Design

## Goals

A download manager for Intel Macs with Tahoe that does what people know from IDM: a button on every video with a choice
of qualities, one on photos, fast downloads over parallel connections, and a list to pause and resume them. Native, small, and quiet
when there is nothing to do.

Not goals: getting around copy protection, sign-ins or robot checks.

## Parts

```
 Chrome                                        XDM.app
┌───────────────────────────────┐             ┌───────────────────────────────────────────────┐
│ content.js   videos, photos   │             │ XDM          menu bar, notifications, always  │
│ menu.js      what there is    │             │              there: 6 to 7 MB                 │
│ hook.js      hidden playlists │   native    │  XDMCore     Bridge   private sockets         │
│ streams.js   media per tab    │  messaging  │              Manager  queue, list, transfers  │
│ background.js choices, and    ├── xdm-host ─┤              Media    tools, qualities, FFmpeg│
│              looking ahead    │             │              HTTP, HLS parallel engines       │
│ takeover.js  normal downloads │             │ XDM --window windows, only while one is open  │
└───────────────────────────────┘             │ Helpers      xdm (command line), xdm-js,      │
                                              │              ffmpeg, ffprobe                  │
                                              └───────────────────────────────────────────────┘
```

- **One app, two programs.** The one that downloads and answers the browser has no windows. The windows are a second start of
  the same file, which ends with the last of them. An empty window alone takes more memory than everything else, and only the
  end of a program gives all of it back. They talk over a pair of sockets (`Window.swift`): the window sends orders and
  questions, the other side sends what is new. If the window crashes, no download notices.
- **XDMCore** has no user interface and no dependencies. It also builds on Linux, where most tests run.
- **CurlTransport** moves the data with the libcurl that is part of macOS. **SessionTransport** does the same with
  `URLSession`, for networks with a proxy and for servers that turn curl away.
- **HTTPDownload** writes every byte straight to its place in one part file. A small file beside it records what is done.
- **StreamDownload** keeps one file per piece of a stream, so order does not matter and resuming is free.
- **Toolbox** installs yt-dlp, gallery-dl, the Python for them and the complete FFmpeg, each when it is needed for the first
  time, and keeps them current. Every start of yt-dlp gets the JavaScript engine from here, whether a button or the user asked.
- **YTDLP, GalleryDL** each translate one tool into the same description of what there is. An **Errand** is what they
  get: the link, the sign-in, the options.
- **Prober** answers "what is behind this link?" once for the menu and once for the download, from the same lookup, which it
  remembers for an hour. That is what makes looking ahead worthwhile.
- **FormatPicker** puts a few rows a person can choose from on top of the up to a hundred formats a site has.
- **Queues** are part of the settings; a download only knows the id of its own, and one whose queue is gone belongs to the main one. While
  a queue has hours the manager looks at the clock every 15 seconds, which survives sleep, a changed clock and a new time zone.
  Otherwise there is no timer. What the user starts by hand counts for more than the hours.
- **Journal** appends what happens to a download to a small file of its own, without addresses. Only the window reads it, so the log takes
  no memory.
- **Grabber** lists the files in the HTML of one page.
- **DownloadManager** is the single owner of the list. The windows and the command line only see snapshots of it.
- **xdm-host** uses nothing but the C library. Chrome keeps one running while the extension talks to the app.

## How a video gets from the page to the disk

1. The page of a video opens, a video starts to play, or the pointer rests on one. `content.js` shows the button in the last two
   cases, and in all of them `background.js` asks the app what there is: for the address of the post the video belongs to on a
   site yt-dlp knows, elsewhere for the video's own address or the streams the tab has loaded, and for the page if there is
   nothing else. One such question at a time, the latest first. In feeds only what plays or is pointed at counts.
2. The answer stays with the extension for an hour (`answers`), and with the app.
3. A click opens the list from there. If the question is still under way, it waits for that one.
4. Menu rows are labels only; the page never learns addresses or cookies.
5. The choice goes back with the lookup's token. The download starts without a second lookup.
6. Picture and sound arrive in parallel, FFmpeg joins them without re-encoding, and the file moves to its folder.
7. If an address expires halfway, the lookup is repeated and the download continues where it was. A plain link that has expired
   cannot be looked up again. The user gives a new one, in Properties or by clicking *Download* on the page once more. If size
   and marks of the file are the same, the download goes on where it was.

A page that plays a single file is also given to yt-dlp, and the list grows if it knows more qualities of the same length.
Advertisements of Google's player lie in a frame of their own; on known sites the button there means the page around it. If such a
frame only covers the video, the script in it tells the page where the pointer is, since the page hears nothing of it.

If yt-dlp fails on a site it should know, the streams the tab has loaded are offered instead.

XDM's own way to a stream has three steps, each for what the one before does not see: `streams.js` watches for playlists by address and
type, `hook.js` looks at the beginning of what the page reads, and then for playlists named or written out inside JSON and scripts that
call the page (JSONP). The last are only hints, since a site also talks about other videos: they count if nothing was loaded, and if
their length is that of the video that plays. `StreamDownload` does the rest: parallel pieces, AES-128, TS and fMP4, joined without
re-encoding. Protected streams (DRM) are refused.

## How a photo is found

`galleries.js` lists the sites gallery-dl knows (`scripts/gallery-sites.py` makes it). `sites.js` finds the address of the post: the
link the photo is in, else the page itself if it is a post, else the only post around the photo. If none fits, it is the page
with everything on it, such as a search or a profile. gallery-dl is asked only after a click, never ahead, because these sites
soon refuse whoever asks too often.

## Safety

- The socket lies in a folder only the user can open. Chrome lets only XDM's own extension start `xdm-host`.
- A request from the browser cannot name a folder, a program or options, only one of the two tools. The tools can run commands
  if told to, so options come only from the app's own windows or the command line.
- Cookies are handed to a tool only after a site has asked for a sign-in, in a file that is deleted right after. They stay
  with a download until it is finished and are never written to logs.
- Sign-ins the user keeps are in a file only the user can read. The browser can add and remove them, but not read them.
- File names from servers cannot leave the download folder or hide the file.
- The tools come from their makers' own releases over HTTPS and must match the published checksums. Each has to run once before
  it replaces the previous version. Python runs them without looking at any other Python on the Mac.

## The window

`MainWindow` puts the parts together: `Sidebar`, `TabBar`, the list (`ListController`, with the cells in `Rows.swift`), `Inspector`,
`ActivityPanel`, and the pages `SchedulerPane`, `QueuesPane` and `SettingsPage`. Details, speed and pages are made when they are first
shown. The window must not ask macOS for the app's icon, which can hold it up while it opens; the one in the title is drawn.
`Look.swift` holds what they are made of: layers and system colours, no pictures. The history behind the graph is one number for
each of the last 180 seconds, taken only while the window is open and something is running.

*New Download* takes one link or many, so the design's extra button *Add URL* would have done the same and was left out.

## Light

- AppKit instead of a web view or SwiftUI; no background work without downloads; lists and menus are updated only while
  they can be seen; progress is reported twice a second.
- Nothing is held in memory that can go to disk, and what was needed for a moment is given back to macOS right after.
- *Measured* on Tahoe, as the Activity Monitor counts it:

| | MB |
| --- | --- |
| In the background, idle | 5.2 to 6.6 |
| With three downloads over 24 connections and the window open | 7.4 to 8.0 |
| Downloading 3 GB at full speed | 6.2 |
| Looking up a Facebook video, downloading and joining it | 6.3, for a moment 9.0 |
| The window process with the list, details and graph | 35 |
| The window process after every page was open | 60 |
| 20 seconds after the last window was closed | 7.1 |

While yt-dlp, gallery-dl or FFmpeg run, they are programs of their own with their own memory.

## Tests

| What | How |
| --- | --- |
| Engines, formats, queue | `scripts/test.sh`: unit tests against a small server that throttles, cuts off, refuses and lies |
| Extension | `scripts/test-browser.sh`: a real browser, moved and clicked like a person would, up to the finished file |
| Real sites | `Tests/e2e/live.js` and the command line, with the real yt-dlp |
| Everything together on Tahoe | `.github/workflows/macos.yml` on an Intel Mac |
