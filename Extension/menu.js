// The list of what can be downloaded, shown below the button on a video or a photo and in the toolbar popup. If a page has
// more than one kind of thing, each has a tab.
// Everything is built from elements and text: page rules against inserted markup do not matter, and titles
// cannot turn into code.
globalThis.XDMMenu = (() => {
  const STYLE = `
    :host { color-scheme: light dark; }
    * { box-sizing: border-box; margin: 0; }
    .menu { font: 13px/1.35 -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, sans-serif; color: light-dark(#1d1d1f, #f2f2f4); text-align: left; user-select: none; }
    .tabs { display: flex; gap: 2px; padding: 6px 8px; position: sticky; top: 0; z-index: 1; background: light-dark(#fff, #242427); border-bottom: 1px solid light-dark(#e3e3e6, #3a3a3d); }
    .tab { flex: auto; padding: 4px 5px; border: 0; border-radius: 6px; background: none; color: light-dark(#6e6e73, #a1a1a6); font: inherit; font-size: 12px; white-space: nowrap; cursor: pointer; }
    .tab:hover, .tab:focus-visible { background: light-dark(#f0f0f3, #333337); outline: none; }
    .tab[aria-selected="true"] { background: #2f6fed; color: #fff; }
    .title { padding: 9px 12px 7px; font-weight: 600; white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }
    .live { color: #e5383b; margin-right: 6px; }
    .row { display: grid; grid-template-columns: minmax(64px, auto) 1fr auto; gap: 10px; align-items: baseline; width: 100%; padding: 6px 12px; border: 0;
      background: none; color: inherit; font: inherit; text-align: left; cursor: pointer; }
    .row:hover, .row:focus-visible { background: light-dark(#e8f0fe, #2b3a55); outline: none; }
    .row[disabled] { cursor: default; opacity: .7; }
    .label { font-weight: 600; white-space: nowrap; }
    .detail, .size { color: light-dark(#6e6e73, #a1a1a6); white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }
    .size { font-variant-numeric: tabular-nums; }
    .done .label { color: light-dark(#1a7f45, #4cc97f); }
    .line { height: 1px; margin: 4px 0; background: light-dark(#e3e3e6, #3a3a3d); }
    .note { padding: 9px 12px; color: light-dark(#6e6e73, #a1a1a6); }
    .note.error { color: light-dark(#b3261e, #ff8a80); }
    .quiet { color: light-dark(#2f6fed, #8ab4ff); }
    .quiet .label { font-weight: 500; }
    .spin { display: inline-block; width: 11px; height: 11px; margin-right: 8px; vertical-align: -1px; border: 2px solid currentColor; border-right-color: transparent;
      border-radius: 50%; animation: turn .8s linear infinite; }
    @keyframes turn { to { transform: rotate(1turn); } }
    @media (prefers-reduced-motion: reduce) { .spin { animation-duration: 4s; } }`;

  function make(tag, className, ...children) {
    const element = document.createElement(tag);
    if (className) element.className = className;
    element.append(...children);
    return element;
  }

  const PHOTOS = 'gallery-dl';
  /** What can be chosen before the list is there. */
  const QUICK = {
    'yt-dlp': [[{ label: 'Best quality' }, 'video'], [{ label: 'Audio', detail: 'MP3' }, 'mp3']],
    [PHOTOS]: [[{ label: 'All files' }, 'all']],
  };

  /** What one of the tools has found, or without one what the page itself has loaded. */
  class View {
    constructor({ gallery, ...query }, tool, { onAdded, onResize, onFound, onFailed }, hasOthers = false) {
      if (tool === PHOTOS) query.link = gallery;
      this.element = make('div', 'view');
      this.element.setAttribute('role', 'menu');
      Object.assign(this, { query, tool, onAdded, onResize, onFound, onFailed, hasOthers, quick: query.link ? QUICK[tool] ?? [] : [] });
      this.look();
    }

    close() { clearInterval(this.pulse); this.port?.disconnect(); this.port = null; this.more?.close(); }

    look() {
      this.close();
      const port = this.port = chrome.runtime.connect({ name: 'menu' });
      port.onMessage.addListener(message => this.receive(message));
      port.onDisconnect.addListener(() => {
        if (this.port !== port) return;
        this.close();
        if (!this.isDone) this.fail({ message: 'The connection was lost.' });
      });
      // After half a minute of silence Chrome stops the background script, which knows what the rows stand for.
      this.pulse = setInterval(() => port.postMessage({ type: 'stay' }), 20_000);
      this.isDone = false;
      this.asked = performance.now();
      this.port.postMessage({ type: 'look', ...this.query, tool: this.tool });
      this.status = make('span', '', this.tool === PHOTOS ? 'Looking for photos…' : 'Looking for qualities…');
      const waiting = make('div', 'note', make('span', 'spin'), this.status);
      waiting.setAttribute('role', 'status');
      this.show(waiting, ...this.quick.length ? [make('div', 'line'), ...this.quick.map(([row, pick]) => this.row(row, pick))] : []);
    }

    show(...children) { this.element.replaceChildren(...children); this.onResize(); }

    receive(message) {
      const button = message.pick === undefined ? null : [...this.element.querySelectorAll('.row')].find(b => b.dataset.pick === JSON.stringify(message.pick));
      if (message.type === 'progress') this.status.textContent = `Installing ${message.name}… ${Math.floor(message.fraction * 100)} %`;
      if (message.type === 'found' && (!this.onFound || this.onFound(message.sources))) this.list(message.sources);
      if (message.type === 'added') { if (button) this.mark(button, message.isResumed ? 'Continues where it stopped' : 'Added to XDM', 'done'); this.onAdded(); }
      if (message.type === 'error') this.fail(message, button);
    }

    row({ label, detail = '', size = '' }, pick) {
      const button = make('button', 'row', make('span', 'label', label), make('span', 'detail', detail), make('span', 'size', size));
      button.type = 'button';
      button.setAttribute('role', 'menuitem');
      button.title = detail;
      button.dataset.pick = JSON.stringify(pick);
      button.addEventListener('click', event => {
        if (event.detail && event.timeStamp - this.replaced < 400) return; // meant for the row that was here before
        if (!this.port) return this.look(); // the list is no longer valid
        button.disabled = true;
        button.lastChild.textContent = '…';
        this.port.postMessage({ type: 'pick', pick });
      });
      return button;
    }

    action(label, run) {
      const button = make('button', 'row quiet', make('span', 'label', label));
      button.type = 'button';
      button.addEventListener('click', run);
      return button;
    }

    mark(button, text, className) {
      button.classList.add(className);
      button.lastChild.textContent = '';
      button.firstChild.textContent = `✓ ${text}`;
    }

    list(sources) {
      this.isDone = true;
      // The rows shown while waiting go away now, perhaps in the very moment someone clicks one of them.
      if (this.quick.length && performance.now() - this.asked > 300) this.replaced = performance.now();
      const parts = [...this.element.querySelectorAll('.row:disabled, .error')]; // what was chosen while waiting stays, with the answer
      sources.forEach(({ title, rows, isLive, isFile }, s) => {
        const heading = make('div', 'title', title ?? 'Video');
        heading.title = title ?? '';
        if (isLive) heading.prepend(make('span', 'live', '● Live'));
        // Files of the same video in several sizes make one list.
        const isMore = isFile && sources[s - 1]?.isFile && sources[s - 1].title === title;
        if (!isMore) parts.push(...parts.length ? [make('div', 'line')] : [], heading);
        const buttons = rows.map((row, r) => ({ row, button: this.row(row, [s, r]) }));
        const pick = test => buttons.filter(({ row }) => test(row)).map(({ button }) => button);
        /** Rows that few people need stay behind one that opens them. */
        const fold = (buttons, label) => {
          if (!buttons.length) return;
          const open = this.action(label, () => { open.replaceWith(make('div', 'line'), ...buttons); this.onResize(); });
          parts.push(open);
        };
        const main = pick(r => !r.isSound && !r.isMore && !r.isTrack), sound = pick(r => r.isSound), more = pick(r => r.isMore), tracks = pick(r => r.isTrack);
        parts.push(...main);
        if (sound.length) parts.push(...main.length ? [make('div', 'line')] : [], ...sound);
        fold(more, `${more.length} more ${more.length === 1 ? 'encoding' : 'encodings'}…`);
        fold(tracks, `${tracks.length} original ${tracks.length === 1 ? 'format' : 'formats'}, as the site has them…`);
      });
      this.show(...parts);
      if (!this.tool && !this.query.all && sources.every(s => s.isFile)) this.lookForMore(sources.flatMap(s => s.rows).length);
    }

    /** A page often plays one file of several. The site may have the others, which yt-dlp adds below if there are any. */
    lookForMore(known) {
      const rest = make('div', '', make('div', 'line')), end = () => { this.more?.close(); rest.remove(); this.onResize(); };
      this.more = new View({ ...this.query, isMore: true }, 'yt-dlp', {
        onAdded: this.onAdded, onResize: this.onResize, onFailed: end,
        onFound: sources => sources.flatMap(s => s.rows).filter(r => !r.isSound && !r.isMore && !r.isTrack).length > known || end(),
      });
      this.more.status.textContent = 'Looking for more qualities…';
      rest.append(this.more.element);
      this.element.append(rest);
      this.onResize();
    }

    fail({ message, kind }, button) {
      if (this.onFailed && !button) return this.onFailed();
      this.isDone = true;
      const note = make('div', 'note error', message);
      note.setAttribute('role', 'alert');
      if (button) { button.disabled = false; button.lastChild.textContent = ''; button.after(note); return this.onResize(); }
      if (kind === 'none') note.classList.remove('error');
      const hasOthers = this.hasOthers && !['missing', 'unavailable', 'drm'].includes(kind);
      this.show(note, this.action('Try again', () => this.look()), ...hasOthers ? [make('div', 'note', 'Another tab above may find something.')] : []);
    }
  }

  return class XDMMenu {
    static make = make;
    static styleFor(root, extra = '') {
      const sheet = new CSSStyleSheet();
      sheet.replaceSync(STYLE + extra);
      root.adoptedStyleSheets = [sheet];
    }

    /** `query` says which video is meant; see `look` in background.js. `gallery` is the address for photos, and `isPhoto` means nothing else is wanted. */
    constructor(query, { onAdded = () => {}, onResize = () => {} } = {}) {
      Object.assign(this, { query, events: { onAdded, onResize }, views: new Map() });
      const videos = [...query.link ? [] : [[null, 'This page']], ['yt-dlp', 'yt-dlp']], photos = query.gallery ? [[PHOTOS, 'Photos']] : [];
      this.tabs = [...query.isPhoto ? [] : videos, ...photos].map(([tool, name]) => {
        const button = make('button', 'tab', name);
        button.type = 'button';
        button.setAttribute('role', 'tab');
        button.addEventListener('click', () => this.select(tool));
        return { tool, button };
      });
      const strip = make('div', 'tabs', ...this.tabs.map(t => t.button));
      strip.setAttribute('role', 'tablist');
      this.element = make('div', 'menu', ...this.tabs.length > 1 ? [strip] : []);
      this.select(query.gallery && !query.hasVideo ? PHOTOS : this.tabs[0].tool);
    }

    /** Each tab asks once, when it is opened for the first time. */
    select(tool) {
      for (const t of this.tabs) t.button.setAttribute('aria-selected', t.tool === tool);
      this.view?.element.remove();
      if (!this.views.has(tool)) this.views.set(tool, new View(this.query, tool, this.events, this.tabs.length > 1));
      this.view = this.views.get(tool);
      this.element.append(this.view.element);
      this.events.onResize();
    }

    close() { for (const view of this.views.values()) view.close(); }
  };
})();
