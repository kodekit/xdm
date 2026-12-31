# Changes

## 4.0.1

- **Fixed**: wetv.vip. The site was rebuilt and yt-dlp could no longer read its pages. XDM now helps yt-dlp with them, so every quality the
  site gives you is listed, and a series as a whole.
- **New**: XDM's own stream engine also finds playlists (m3u8) that a site hides in the middle of its answers, as JSON or in a script. It
  works by itself on any site, also where yt-dlp fails.
- **Fixed**: some videos were called HDR although they are not.
- **Changed**: the dark window is the neutral grey of other Mac apps, without a blue or purple tint, and what is chosen is grey with
  white text.
- **Fixed**: *New Download* is as wide as the sidebar, the buttons begin where the list begins, and the search field is above the details.

After updating, click the round arrow on XDM's card in `chrome://extensions` once.

## 4.0.0

- **New window**: buttons for everything common at the top; tabs for downloads, videos, galleries, scheduler, queues and settings; a list
  with columns that can be sorted; details, connections and log of the chosen download on the right; speed, connections and
  statistics below; the speed limit at the bottom. The sidebar counts every state and kind. Follows light, dark and the accent colour.
- **Scheduler**: a queue downloads only at the hours and on the days you choose. Off unless you turn it on.
- **Queues**: as many as you like, each with its own limit, and *Download Next* for what cannot wait.
- **Batch**: many links at once, from a text file too, and numbered ones such as `photo[01-20].jpg`.
- **Grabber**: lists the files a web page links to and downloads the ones you choose.
- **Log** for each download, and a **category** you can change by hand.
- **Changed**: the settings are a tab of the window. *Properties* is where name, link and folder are changed.
- **Changed**: *Start* on a download that waits for its turn or its hours starts it as soon as there is room, whatever the schedule.

Everything version 3 could do is still there. Lists and settings are taken over. After updating, click the round arrow on XDM's card in
`chrome://extensions` once.

## 3.0.3

- **Fixed**: the button on a video that lies below a frame of another site, such as an advertisement on iq.com. It did not appear or
  went away after some seconds.

After updating, click the round arrow on XDM's card in `chrome://extensions` once.

## 3.0.2

- **Changed**: sizes and formats are fetched by themselves as soon as the page of a video is open, or a video plays or has the
  pointer on it. A click on *Download* shows them at once, and they stay ready for about an hour.
- **Changed**: this also works for videos that need a sign-in, if the page is about that video, and on sites XDM has no rule for.

After updating, click the round arrow on XDM's card in `chrome://extensions` once.

## 3.0.1

- **Fixed**: iq.com and the few other sites for which yt-dlp wants PhantomJS. XDM's own small JavaScript helper answers in its
  place, so nothing has to be installed.
- **Changed**: if a page plays a single file, the list also gets the other qualities the site has, without a change of tab.
- **Fixed**: while an advertisement plays over the video of a known site such as iq.com, the button offers the video and not the advertisement.
- **Changed**: the button on videos always says *Download* and keeps its width. The qualities are fetched as soon as the pointer
  rests on a video, so that the list is there when you click.

After updating, click the round arrow on XDM's card in `chrome://extensions` once.

## 3.0.0

- **Photos**: a button on photos on the sites gallery-dl knows, and a *Photos* tab in the toolbar popup for whole pages. It can be
  turned off there.
- **Fixed**: yt-dlp in *Run a Command…* and `xdm run` could not read YouTube, because it was started without a JavaScript engine.
- **Fixed**: gallery-dl could not list pages that lead to further ones, such as profiles, albums and feeds.
- **Fixed**: Instagram profiles and Reddit are tried again with the sign-in from the browser when they turn strangers away.
- **Fixed**: commands copied over several lines with `\` at the end work, and macOS no longer turns `--` into a dash while typing.
- **Removed**: Lux, you-get and PhantomJS. XDM deletes its copies of them at the first start. Unfinished downloads of Lux and
  you-get go on with yt-dlp.
- **Removed**: the setting that sorted files into folders by kind. Everything goes to the download folder. Files that are sorted
  already stay where they are.

After updating, click the round arrow on XDM's card in `chrome://extensions` once.

## 2.0.0

Two programs instead of one for less memory, a page for each of four tools, sign-ins per site, new links for unfinished
downloads, conversions to 32 formats.
