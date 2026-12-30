# Changes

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
