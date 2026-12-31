// Knows the sites that yt-dlp reads by the address of a video's page and those where gallery-dl finds pictures, and how to
// find the address of a post when a page shows many. Used by the page scripts and by the background script.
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
    [['iq.com', 'wetv.vip', 'iflix.com'], (video, here) => /\/play\//.test(here) && here],
    [['vimeo.com', 'dailymotion.com', 'twitch.tv', 'soundcloud.com'], (video, here) => (video || /\/(videos?|clip)\/|\/\d{6,}/.test(here)) && here],
  ];

  const rule = address => {
    let host;
    try { host = new URL(address).hostname; } catch { return null; }
    return sites.find(([names]) => within(host, ...names))?.[1] ?? null;
  };

  // Pictures. What the address of a single post looks like, where pages show many of them. Whatever follows does not matter.

  const posts = [
    [['instagram.com'], instagramPost],
    [['twitter.com', 'x.com'], /(?:twitter|x)\.com\/\w+\/status\/(\d+)/],
    [['reddit.com'], /reddit\.com\/(?:r|user)\/[^/]+\/comments\/(\w+)/],
    [['facebook.com'], /facebook\.com\/(?:photo(?:\.php)?\/?\?(?:[^#]*&)?fbid=(\d+)|[^/?#]+\/photos\/(?:[^/?#]+\/)?(\d+))/],
    [['bsky.app'], /bsky\.app\/profile\/[^/]+\/post\/(\w+)/],
    [['tumblr.com'], /tumblr\.com\/(?:post|[\w-]+)\/(\d+)/],
    [['pinterest.com'], /pinterest\.[a-z.]+\/pin\/(\d+)/],
    [['deviantart.com'], /deviantart\.com\/[\w-]+\/art\/([\w-]+)/],
    [['artstation.com'], /artstation\.com\/(?:artwork|projects)\/(\w+)/],
    [['flickr.com'], /flickr\.com\/photos\/[^/]+\/(\d+)/],
    [['pixiv.net'], /pixiv\.net\/(?:en\/)?artworks\/(\d+)/],
    [['imgur.com'], /imgur\.com\/(?:a|gallery|t\/\w+)\/([\w-]+)/],
    [['behance.net'], /behance\.net\/gallery\/(\d+)\/[^/?#]+/],
    [['unsplash.com'], /unsplash\.com\/photos\/([\w-]+)/],
    [['500px.com'], /500px\.com\/photo\/(\d+)/],
    [['tiktok.com'], /tiktok\.com\/@[^/]*\/(?:photo|video)\/(\d+)/],
    [['weibo.com'], /weibo\.com\/\d+\/(\w{9})/],
    [['newgrounds.com'], /newgrounds\.com\/art\/view\/([\w-]+\/[\w-]+)/],
    [['furaffinity.net'], /furaffinity\.net\/view\/(\d+)/],
    [['wallhaven.cc'], /wallhaven\.cc\/w\/(\w+)/],
    [['donmai.us', 'e621.net'], /(?:donmai\.us|e621\.net)\/posts\/(\d+)/],
  ];

  /** The name under which a site is on the list of those with pictures. */
  function gallerySite(host) {
    if (/(^|\.)pinterest\.[a-z.]{2,6}$/.test(host)) return 'pinterest.com'; // one for every country
    for (let name = host; name.includes('.'); name = name.slice(name.indexOf('.') + 1)) if (XDMGalleries.has(name)) return name;
    return null;
  }

  /** The one post around `image`. Nothing if there are several, as nobody could say which of them is meant. */
  function postAround(image, address) {
    let found;
    climb(image, node => {
      const all = new Map([...node.querySelectorAll('a[href]')].map(link => address(link.href)).filter(Boolean).map(post => [post.id, post.url]));
      if (all.size) found = all.size === 1 ? [...all.values()][0] : null;
      return all.size;
    });
    return found;
  }

  /** Where gallery-dl finds `image`: the post it belongs to, or else the page with everything on it. Null if it does not know the site. */
  function gallery(image, here) {
    let page;
    try { page = new URL(here); } catch { return null; }
    const site = /^https?:$/.test(page.protocol) && gallerySite(page.hostname);
    if (!site) return null;
    const pattern = posts.find(([names]) => within(site, ...names))?.[1];
    const address = link => {
      const match = pattern?.exec(link);
      return match && { id: match.slice(1).findLast(Boolean), url: link.slice(0, match.index) + match[0] };
    };
    // A picture that is a link leads to its own post, also next to the post that the page is about.
    const post = address(image?.closest('a[href]')?.href ?? '')?.url ?? address(here)?.url ?? (image && postAround(image, address));
    if (post) return post;
    // The start page is a stream of all kinds of things, and no gallery.
    return /^\/(home\/?)?$/.test(page.pathname) && page.hostname.replace(/^www\./, '') === site ? null : here;
  }

  return {
    gallery,
    /** Whether gallery-dl knows the site of a page. */
    hasPhotos: address => { try { return gallerySite(new URL(address).hostname) !== null; } catch { return false; } },
    isKnown: address => rule(address) !== null,
    /** The address of the video that a page is about, or null if it is about none, such as a start page. */
    ofPage: here => rule(here)?.(null, here) || null,
    /** The page address of `video`, or null where the site is not known. Without a video: that of the page. */
    link: (video, here) => { const find = rule(here); return find ? find(video, here) || here : null; },
  };
})();
