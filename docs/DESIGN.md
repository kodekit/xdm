# Design

## Goals

A download manager for Intel Macs with Tahoe that does what people know from IDM: a button on every video with a choice
of qualities, fast downloads over parallel connections, and a list to pause and resume them. Native, small, and quiet
when there is nothing to do.

Not goals: getting around copy protection, sign-ins or robot checks.

## Parts

```
 Chrome                                        XDM.app
┌───────────────────────────────┐             ┌──────────────────────────────────────────────┐
│ content.js   button on videos │             │ XDMApp      windows, menu bar, notifications │
│ hook.js      hidden playlists │   native    │ XDMCore                                      │
│ streams.js   media per tab    │  messaging  │   Bridge    private socket, requests         │
│ background.js menus, choices  ├── xdm-host ─┤   Manager   queue, list, one Transfer each   │
│ takeover.js  normal downloads │             │   Media     yt-dlp, qualities, FFmpeg        │
└───────────────────────────────┘             │   HTTP, HLS parallel engines                 │
                                              │ Helpers     xdm (command line), xdm-js,      │
                                              │             ffmpeg, ffprobe                  │
                                              └──────────────────────────────────────────────┘
```

- **XDMCore** has no user interface and no dependencies. It also builds on Linux, where most tests run.
- **HTTPDownload** writes every byte straight to its place in one part file. A small file beside it records what is done.
- **StreamDownload** keeps one file per piece of a stream, so order does not matter and resuming is free.
- **Prober** answers "what is behind this link?" once for the menu and once for the download, from the same lookup.
- **FormatPicker** reduces yt-dlp's list of up to a hundred formats to a few rows a person can choose from.
- **DownloadManager** is the single owner of the list. The app and the command line only see snapshots of it.
- **xdm-host** uses nothing but the C library. Chrome keeps one running while the extension talks to the app.

## How a video gets from the page to the disk

1. The pointer rests on a video. `content.js` shows the button.
2. A click asks `background.js` for choices. On a site yt-dlp knows, that is the address of the post the video belongs
   to. Elsewhere it is the video's own address or the streams the tab has loaded.
3. The app looks the link up. Menu rows are labels only; the page never learns addresses or cookies.
4. The choice goes back with the lookup's token. The download starts without a second lookup.
5. Picture and sound arrive in parallel, FFmpeg joins them without re-encoding, and the file moves to its folder.
6. If an address expires halfway, the lookup is repeated and the download continues where it was.

If yt-dlp fails on a site it should know, the streams the tab has loaded are offered instead.

## Safety

- The socket lies in a folder only the user can open. Chrome lets only XDM's own extension start `xdm-host`.
- A request from the browser cannot name a folder, a program or yt-dlp options. yt-dlp can run commands if told to, so
  options come only from the app's own windows or the command line.
- Cookies are sent to yt-dlp only after a site has asked for a sign-in, in a file that is deleted right after. They stay
  with a download until it is finished and are never written to logs.
- File names from servers cannot leave the download folder or hide the file.
- yt-dlp comes from its official releases over HTTPS and must match the published checksum. It has to run once before it
  replaces the previous version.

## Light

- AppKit instead of a web view or SwiftUI; no background work without downloads; lists and menus are updated only while
  they can be seen; progress is reported twice a second.
- Nothing is held in memory that can go to disk.

## Tests

| What | How |
| --- | --- |
| Engines, formats, queue | `scripts/test.sh`: unit tests against a small server that throttles, cuts off, refuses and lies |
| Extension | `scripts/test-browser.sh`: a real browser, moved and clicked like a person would, up to the finished file |
| Real sites | `Tests/e2e/live.js` and the command line, with the real yt-dlp |
| Everything together on Tahoe | `.github/workflows/macos.yml` on an Intel Mac |
