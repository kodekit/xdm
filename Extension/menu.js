// The list of qualities, shown below the button on a video and in the toolbar popup.
// Everything is built from elements and text: page rules against inserted markup do not matter, and titles
// cannot turn into code.
globalThis.XDMMenu = (() => {
  const STYLE = `
    :host { color-scheme: light dark; }
    * { box-sizing: border-box; margin: 0; }
    .menu { font: 13px/1.35 -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, sans-serif; color: light-dark(#1d1d1f, #f2f2f4); text-align: left; user-select: none; }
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

  return class XDMMenu {
    static make = make;
    static styleFor(root, extra = '') {
      const sheet = new CSSStyleSheet();
      sheet.replaceSync(STYLE + extra);
      root.adoptedStyleSheets = [sheet];
    }

    /** `query` says which video is meant; see `look` in background.js. */
    constructor(query, { onAdded = () => {}, onResize = () => {} } = {}) {
      this.element = make('div', 'menu');
      this.element.setAttribute('role', 'menu');
      Object.assign(this, { query, onAdded, onResize });
      this.look();
    }

    close() { clearInterval(this.pulse); this.port?.disconnect(); this.port = null; }

    look(change = {}) {
      Object.assign(this.query, change);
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
      this.port.postMessage({ type: 'look', ...this.query });
      const waiting = make('div', 'note', make('span', 'spin'), 'Looking for qualities…');
      waiting.setAttribute('role', 'status');
      this.show(waiting, ...this.query.link ? [make('div', 'line'), this.row({ label: 'Best quality' }, 'video'), this.row({ label: 'Audio', detail: 'MP3' }, 'mp3')] : []);
    }

    show(...children) { this.element.replaceChildren(...children); this.onResize(); }

    receive(message) {
      const button = message.pick === undefined ? null : [...this.element.querySelectorAll('.row')].find(b => b.dataset.pick === JSON.stringify(message.pick));
      if (message.type === 'found') this.list(message.sources);
      if (message.type === 'added') { if (button) this.mark(button, 'Added to XDM', 'done'); this.onAdded(); }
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
      if (this.query.link && performance.now() - this.asked > 300) this.replaced = performance.now();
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
        const main = pick(r => !r.isSound && !r.isMore), sound = pick(r => r.isSound), more = pick(r => r.isMore);
        parts.push(...main);
        if (sound.length) parts.push(...main.length ? [make('div', 'line')] : [], ...sound);
        if (more.length) {
          const open = this.action(`${more.length} more ${more.length === 1 ? 'encoding' : 'encodings'}…`, () => { open.replaceWith(...more); this.onResize(); });
          parts.push(open);
        }
      });
      if (!this.query.link && !this.query.search) parts.push(make('div', 'line'), this.action('Search the page with yt-dlp', () => this.look({ search: true })));
      this.show(...parts);
    }

    fail({ message, kind }, button) {
      this.isDone = true;
      const note = make('div', 'note error', message);
      note.setAttribute('role', 'alert');
      if (button) { button.disabled = false; button.lastChild.textContent = ''; button.after(note); return this.onResize(); }
      const offerSearch = !this.query.link && !this.query.search && !['missing', 'unavailable', 'drm'].includes(kind);
      if (kind === 'none') note.classList.remove('error');
      this.show(note, this.action('Try again', () => this.look()), ...offerSearch ? [this.action('Search the page with yt-dlp', () => this.look({ search: true }))] : []);
    }
  };
})();
