#!/usr/bin/env python3
"""Writes Extension/galleries.js: the sites gallery-dl knows, for the Photos button.

    python3 -m pip install gallery-dl && python3 scripts/gallery-sites.py

Run it now and then. gallery-dl itself is kept up to date by XDM; this list only decides where the button appears.
"""
import pathlib
from urllib.parse import urlsplit
from gallery_dl import extractor, version

# Short links, chats and drives: known to gallery-dl, but no places to look at pictures.
LEFT_OUT = {"bit.ly", "t.co", "pin.it", "discord.com", "app.koofr.net", "pbs.twimg.com", "i.redd.it"}
# Other names of sites, which gallery-dl's examples do not mention.
MORE = {"twitter.com", "donmai.us", "civitai.com", "4chan.org", "exhentai.org", "imgbb.com"}


def host_of(link):
    host = (urlsplit(link).hostname or "").removeprefix("www.")
    return host if "." in host and not host.startswith("example.") else ""


def site_of(cls):
    """The host of the example. A name in capitals stands for any user: `https://USER.fanbox.cc/`."""
    host = host_of(cls.example)
    first, _, rest = host.partition(".")
    return rest if "://" + first.upper() + "." in cls.example else host


sites = set(MORE)
for cls in extractor._list_classes():
    if getattr(cls, "instances", None):
        sites.update(host_of(root) for _, root, *_ in cls.instances if root)
    if getattr(cls, "example", None) and "://" in cls.example:
        sites.add(site_of(cls))
sites -= LEFT_OUT | {""}
# A site stands for everything below it.
sites = sorted(s for s in sites if not any(s.endswith("." + other) for other in sites))

target = pathlib.Path(__file__).parent.parent / "Extension/galleries.js"
target.write_text("// The sites gallery-dl knows. Made by scripts/gallery-sites.py from gallery-dl " + version.__version__ + ".\n"
                  "globalThis.XDMGalleries = new Set(`\n" + "\n".join(sites) + "`.trim().split('\\n'));\n")
print(len(sites), "sites")
