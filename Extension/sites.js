// Knows the sites that yt-dlp reads by the address of a video's page, and how to find that address when a
// page shows many videos. Used by the page scripts and by the background script.
globalThis.XDMSites = (() => {
  const within = (host, ...names) => names.some(name => host === name || host.endsWith('.' + name));

  /** Goes up from the video, through shadow roots, until `test` finds something. */
  function climb(video, test) {
    for (let node = video; node; node = node.parentElement ?? node.getRootNode().host) {
      const found = test(node);
      if (found) return found;
    }
    return null;
  }

  /** The closest link of the wanted kind. */
  const nearest = (video, pattern) => video && climb(video, node => {
    if (pattern.test(node.href ?? '')) return node.href;
    for (const link of node.querySelectorAll('a[href]')) if (pattern.test(link.href)) return link.href;
    return null;
  });

  const youtubeVideo = /youtube(?:-nocookie)?\.com\/(?:watch\?(?:.*&)?v=|embed\/|shorts\/|live\/|v\/)([\w-]{11})/;
  const instagramPost = /instagram\.com\/(?:[\w.]+\/)?(p|reels?|tv)\/([\w-]+)/;
  const facebookVideo = /facebook\.com\/(?:reel\/\d+|watch\/?\?(?:.*&)?v=\d+|[^/]+\/videos\/(?:[^/]+\/)?\d+|share\/[rv]\/\w+)/;

  const sites = [
    [['youtube.com', 'youtube-nocookie.com', 'youtu.be'], (video, here) => {
      // Previews of other videos play inside the page of the current one.
      const isPreview = video?.closest('ytd-video-preview, #inline-preview-player, ytd-miniplayer');
      const id = (isPreview ? null : here.match(youtubeVideo)?.[1]) ?? nearest(video, youtubeVideo)?.match(youtubeVideo)[1];
      return id && `https://www.youtube.com/watch?v=${id}`;
    }],
    [['instagram.com'], (video, here) => {
      const post = (here.match(instagramPost) ?? nearest(video, instagramPost)?.match(instagramPost));
      return post ? `https://www.instagram.com/${post[1] === 'reels' ? 'reel' : post[1]}/${post[2]}/` : here.includes('/stories/') && here;
    }],
    [['facebook.com', 'fb.watch'], (video, here) => {
      const id = video && climb(video, node => node.dataset?.videoId);
      if (/^\d+$/.test(id ?? '')) return `https://www.facebook.com/watch/?v=${id}`;
      return here.match(facebookVideo) ? here : nearest(video, facebookVideo);
    }],
    [['twitter.com', 'x.com'], (video, here) => {
      const post = /(?:twitter|x)\.com\/\w+\/status\/\d+/;
      return nearest(video, post)?.match(post)[0].replace(/^/, 'https://') ?? (post.test(here) && here);
    }],
    [['tiktok.com'], (video, here) => {
      const id = video && climb(video, node => node.id?.match?.(/^xgwrapper-\d+-(\d+)/)?.[1]);
      const post = /tiktok\.com\/@[^/]*\/video\/\d+/;
      return id ? `https://www.tiktok.com/@/video/${id}` : post.test(here) ? here : nearest(video, post);
    }],
    [['reddit.com'], (video, here) => {
      const link = video && climb(video, node => node.matches?.('shreddit-post') && node.getAttribute('permalink'));
      return link ? new URL(link, 'https://www.reddit.com').href : /\/comments\//.test(here) && here;
    }],
    [['vimeo.com', 'dailymotion.com', 'twitch.tv', 'soundcloud.com'], (video, here) => here],
  ];

  const rule = address => {
    let host;
    try { host = new URL(address).hostname; } catch { return null; }
    return sites.find(([names]) => within(host, ...names))?.[1] ?? null;
  };

  return {
    isKnown: address => rule(address) !== null,
    /** The page address of `video`, or null where the site is not known. Without a video: that of the page. */
    link: (video, here) => { const find = rule(here); return find ? find(video, here) || here : null; },
  };
})();
