// Puts a download button on videos while the pointer is over them, and for a moment when one starts to play. On the sites
// that gallery-dl knows, photos get one as well.
(() => {
  const MARGIN = 10, WIDTH = 330;
  const { make } = XDMMenu;
  const defaults = { button: true, photos: true, excluded: [], ahead: true };
  let settings = { ...defaults };
  /** What the button belongs to: a video or a photo. */
  let ui = null, video = null, menu = null, hideTimer = 0, follow = 0, lastMove = 0;

  // An embedded player follows the choice made for the page around it.
  const site = new URL(([...location.ancestorOrigins].at(-1) ?? location.origin).replace(/^null$/, 'https://unknown')).hostname;
  const isPhoto = target => target instanceof HTMLImageElement;
  const isOff = target => !settings[isPhoto(target) ? 'photos' : 'button'] || settings.excluded.includes(site) || !chrome.runtime?.id;
  chrome.storage.local.get(defaults).then(stored => { settings = { ...stored, isRead: true }; pageChanged(); });
  chrome.storage.onChanged.addListener((changes, area) => {
    if (area !== 'local') return;
    for (const key in defaults) if (changes[key]) settings[key] = changes[key].newValue ?? defaults[key];
    if (isOff(video)) hide();
  });

  // Playlists the script in the page came across

  document.addEventListener('xdm-playlist', event => {
    try {
      const { url, children } = JSON.parse(event.detail);
      if (typeof url !== 'string' || XDMSites.isKnown(location.href)) return;
      chrome.runtime.sendMessage({ type: 'playlist', url, children: Array.isArray(children) ? children.filter(c => typeof c === 'string').slice(0, 100) : undefined }).catch(() => {});
    } catch {}
  });

  chrome.runtime.onMessage.addListener((message, sender, reply) => {
    if (message.type === 'text') {
      const answered = event => {
        const { url, inline } = JSON.parse(event.detail);
        if (url !== message.url) return;
        document.removeEventListener('xdm-playlist-answer', answered);
        reply(inline);
      };
      document.addEventListener('xdm-playlist-answer', answered);
      document.dispatchEvent(new CustomEvent('xdm-playlist-text', { detail: message.url }));
    }
    if (message.type === 'pointer') pointerInFrame(message);
    if (message.type === 'video') reply({ ...describe(mainVideo()), gallery: XDMSites.gallery(null, location.href) });
  });

  // Finding videos

  const area = v => { const r = v.getBoundingClientRect(); return r.width * r.height; };
  const isMedia = v => (v.currentSrc || v.src || v.srcObject) && !(v.srcObject instanceof MediaStream);
  const isLarge = r => r.width >= 200 && r.height >= 110;

  function videoAt(x, y, path) {
    const roots = [document, ...path.filter(node => node instanceof ShadowRoot)];
    const hit = roots.flatMap(root => [...root.querySelectorAll('video')]).filter(v => {
      const r = v.getBoundingClientRect();
      return isLarge(r) && x >= r.left && x <= r.right && y >= r.top && y <= r.bottom && isMedia(v) && v.checkVisibility();
    });
    return hit.sort((a, b) => a.paused - b.paused || area(a) - area(b))[0] ?? null;
  }

  /** Pictures often lie below something that catches clicks. */
  function photoAt(x, y) {
    if (!settings.photos || !XDMSites.hasPhotos(location.href)) return null;
    const photo = document.elementsFromPoint(x, y).find(e => isPhoto(e) && isLarge(e.getBoundingClientRect()));
    return photo && XDMSites.gallery(photo, location.href) ? photo : null;
  }

  const mainVideo = () => [...document.querySelectorAll('video')].filter(isMedia).sort((a, b) => a.paused - b.paused || area(b) - area(a))[0] ?? null;

  /** Players write the quality of a file into one of several attributes, since there is no official one. */
  function heightOf(source) {
    const names = ['data-height', 'size', 'res', 'label', 'title', 'data-quality', 'data-res'];
    for (const text of names.map(name => source.getAttribute(name))) {
      const height = /(?<!\d)(\d{3,4})(?:p|$)/i.exec(text?.trim() ?? '')?.[1];
      if (height) return Number(height);
    }
    return null;
  }

  function describe(v) {
    if (isPhoto(v)) return { isPhoto: true, gallery: XDMSites.gallery(v, location.href) };
    const link = XDMSites.link(v, location.href);
    if (!v) return { link: null, hasVideo: false, addresses: [] };
    const height = Math.min(v.videoWidth, v.videoHeight) || null, addresses = new Map([[v.currentSrc, height]]);
    for (const source of v.querySelectorAll('source')) if (!addresses.has(source.src)) addresses.set(source.src, heightOf(source));
    return {
      link, hasVideo: true, addresses: [...addresses].filter(([url]) => /^https?:/.test(url)).map(([url, height]) => ({ url, height })), isProtected: !!v.mediaKeys,
      duration: Number.isFinite(v.duration) ? v.duration : null, height,
    };
  }

  // The button

  function build() {
    const host = document.createElement('xdm-button');
    host.style.cssText = 'all: initial !important; color-scheme: light dark !important; position: fixed !important; z-index: 2147483647 !important; display: none !important;';
    const root = host.attachShadow({ mode: 'closed' });
    XDMMenu.styleFor(root, `
      .pill { display: flex; align-items: center; justify-content: center; gap: 7px; box-sizing: border-box; width: 112px; margin-left: auto; padding: 6px 0; white-space: nowrap; border: 0; border-radius: 8px; cursor: pointer;
        background: rgb(22 24 29 / .88); color: #fff; font: 600 13px/1.3 -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, sans-serif; box-shadow: 0 1px 6px rgb(0 0 0 / .35); }
      .pill:hover, .pill:focus-visible { background: #2f6fed; outline: none; }
      .pill svg { width: 15px; height: 15px; flex: none; }
      .panel { width: ${WIDTH}px; margin-top: 6px; max-height: var(--room, 400px); overflow-y: auto; overscroll-behavior: contain; border-radius: 10px; padding-bottom: 4px;
        background: light-dark(#fff, #242427); box-shadow: 0 6px 24px rgb(0 0 0 / .4); }`);
    const svg = document.createElementNS('http://www.w3.org/2000/svg', 'svg'), path = document.createElementNS('http://www.w3.org/2000/svg', 'path');
    svg.setAttribute('viewBox', '0 0 16 16');
    path.setAttribute('d', 'M8 1.5v8.2M4.4 6.4 8 10l3.6-3.6M2 13.5h12');
    path.setAttribute('style', 'fill: none; stroke: currentColor; stroke-width: 2; stroke-linecap: round; stroke-linejoin: round');
    svg.append(path);
    const label = make('span', '', 'Download'), pill = make('button', 'pill', svg, label), panel = make('div', 'panel');
    pill.type = 'button';
    pill.setAttribute('aria-haspopup', 'menu');
    pill.addEventListener('click', () => menu ? closeMenu() : openMenu());
    root.append(pill);
    // The page must not take a click on the button for a click on the video.
    for (const type of ['click', 'dblclick', 'mousedown', 'mouseup', 'pointerdown', 'pointerup', 'touchstart', 'touchend', 'contextmenu', 'wheel', 'keydown', 'keyup', 'keypress']) {
      host.addEventListener(type, event => { event.stopPropagation(); if (type === 'keydown' && event.key === 'Escape') closeMenu(); }, { passive: true });
    }
    host.addEventListener('pointerenter', event => { clearTimeout(hideTimer); if (event.isTrusted && !menu) prepare(); });
    host.addEventListener('pointerleave', () => hideSoon());
    return { host, root, pill, label, panel };
  }

  const nameOf = target => isPhoto(target) ? 'Photos' : 'Download';

  /** Page rules must not reach the button, which takes `all: initial`, and that only gives way to the same rank. */
  const style = (name, value) => ui.host.style.setProperty(name, value, 'important');

  function show(target, duration) {
    if (menu || isOff(target) || document.fullscreenElement) return;
    ui ??= build();
    if (!ui.host.isConnected) document.documentElement.append(ui.host);
    const address = target.currentSrc;
    if (video !== target || address !== prepared.address) {
      ui.label.textContent = nameOf(target);
      clearTimeout(prepared.timer);
      prepared = { address, timer: setTimeout(prepare, 100) };
    }
    video = target;
    style('display', 'block');
    place();
    follow ||= setInterval(place, 250);
    if (duration) hideSoon(duration); else clearTimeout(hideTimer);
  }

  // Before anyone clicks, the app finds out what there is to choose from, so that a click shows it at once.

  let prepared = {};
  function prepare(target = video) {
    // Sites with photos soon refuse to answer if they are asked too often, so for those only a click counts.
    if (!target || isPhoto(target) || !settings.ahead || document.hidden || !chrome.runtime?.id) return;
    const query = describe(target);
    if (query.isProtected) return;
    chrome.runtime.sendMessage({ type: 'ahead', ...query }).catch(() => {});
  }

  /** The page of a video is reason enough, before its player is there. Sites that also have posts without videos have to show one. */
  let opened = null;
  function prepareForPage(target = null) {
    const link = window === top ? XDMSites.ofPage(location.href) : null;
    if (!link || document.hidden || link === opened || !settings.isRead || !settings.ahead || isOff(null)) return;
    if (!target && XDMSites.hasPhotos(location.href)) return;
    opened = link;
    chrome.runtime.sendMessage({ type: 'ahead', ...describe(target), link, hasVideo: true, addresses: [] }).catch(() => {});
  }

  /** Sites change their address without loading a new page. Whoever only passes through does not stay this long. */
  let settled = 0;
  function pageChanged() { clearTimeout(settled); settled = setTimeout(prepareForPage, 300); }
  globalThis.navigation?.addEventListener('currententrychange', pageChanged);
  document.addEventListener('visibilitychange', pageChanged);
  document.addEventListener('loadedmetadata', event => {
    if (event.target instanceof HTMLVideoElement && isLarge(event.target.getBoundingClientRect())) prepareForPage(event.target);
  }, true);

  function place() {
    if (!video?.isConnected || document.fullscreenElement) return hide();
    const r = video.getBoundingClientRect(), width = document.documentElement.clientWidth;
    const top = Math.max(r.top, 0) + MARGIN, right = Math.min(r.right, width) - MARGIN;
    if (r.bottom - top < 40 || right < 60 || top > innerHeight - 30) return menu ? undefined : hide();
    const size = menu ? WIDTH : ui.pill.offsetWidth;
    style('left', `${Math.max(4, right - size)}px`);
    style('top', `${top}px`);
    if (menu) ui.panel.style.setProperty('--room', `${Math.max(140, innerHeight - top - ui.pill.offsetHeight - 20)}px`);
  }

  function hideSoon(delay = 700) {
    clearTimeout(hideTimer);
    if (!menu) hideTimer = setTimeout(hide, delay);
  }

  function hide() {
    clearTimeout(hideTimer);
    clearTimeout(prepared.timer);
    clearInterval(follow);
    follow = 0;
    closeMenu();
    video = null;
    prepared = {};
    if (ui) style('display', 'none');
  }

  function openMenu() {
    const query = describe(video);
    ui.label.textContent = nameOf(video);
    ui.pill.setAttribute('aria-expanded', 'true');
    if (query.isProtected) {
      menu = { element: make('div', 'menu', make('div', 'note', 'This video is protected (DRM) and cannot be downloaded.')), close() {} };
    } else {
      menu = new XDMMenu(query, {
        onResize: () => place(),
        onAdded: () => { ui.label.textContent = 'Added ✓'; setTimeout(() => { closeMenu(); hideSoon(1500); }, 900); },
      });
    }
    ui.panel.replaceChildren(menu.element);
    ui.root.append(ui.panel);
    place();
  }

  function closeMenu() {
    if (!menu) return;
    menu.close();
    menu = null;
    ui.panel.remove();
    ui.pill.setAttribute('aria-expanded', 'false');
    if (video) { place(); hideSoon(1500); }
  }

  // Advertisements and controls often lie over a video in a frame of their own. The page hears nothing of a pointer in there,
  // so the script in the frame lets it know, once when the pointer comes and once when it goes.
  let cover = null, isTold = false;
  const isCovered = target => {
    const a = cover?.getBoundingClientRect(), b = target.getBoundingClientRect();
    return !!a && a.left < b.right && a.right > b.left && a.top < b.bottom && a.bottom > b.top;
  };
  const tell = message => { if (chrome.runtime?.id) chrome.runtime.sendMessage({ type: 'pointer', ...message }).catch(() => {}); };
  if (window !== top) document.addEventListener('pointerout', event => {
    if (event.relatedTarget || !isTold) return;
    isTold = false;
    tell({ isAway: true });
  }, { capture: true, passive: true });

  function pointerInFrame({ isAway, x, y, width, height }) {
    if (isAway) {
      cover = null;
      if (video && !ui.host.matches(':hover')) hideSoon();
      return;
    }
    for (const frame of document.querySelectorAll('iframe')) {
      if (Math.abs(frame.clientWidth - width) > 1 || Math.abs(frame.clientHeight - height) > 1) continue;
      const r = frame.getBoundingClientRect(), found = videoAt(r.left + x, r.top + y, []);
      cover ??= frame; // the video may come later
      if (found) { cover = frame; return show(found); }
    }
  }

  addEventListener('pointermove', event => {
    if (event.timeStamp - lastMove < 120) return;
    lastMove = event.timeStamp;
    pointed(event);
  }, { capture: true, passive: true });

  function pointed(event) {
    cover = null;
    if (event.composedPath().includes(ui?.host)) return;
    const found = videoAt(event.clientX, event.clientY, event.composedPath()) ?? photoAt(event.clientX, event.clientY);
    if (found) show(found); else if (video) hideSoon();
    if (window !== top && !found && !isTold && isLarge({ width: innerWidth, height: innerHeight })) {
      isTold = true;
      tell({ x: event.clientX, y: event.clientY, width: innerWidth, height: innerHeight });
    }
  }

  document.addEventListener('play', event => {
    const target = event.target;
    if (target instanceof HTMLVideoElement && isLarge(target.getBoundingClientRect()) && isMedia(target) && !target.loop && !(target.autoplay && target.muted)) show(target, isCovered(target) ? 0 : 4000);
  }, true);

  addEventListener('pointerdown', event => { if (menu && !event.composedPath().includes(ui.host)) closeMenu(); }, { capture: true, passive: true });
  addEventListener('scroll', () => { if (video) place(); }, { capture: true, passive: true });
  document.addEventListener('fullscreenchange', () => { if (document.fullscreenElement) hide(); });
})();
