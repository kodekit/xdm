// The part of PhantomJS that yt-dlp uses. A few sites, iq.com for one, sign their requests in JavaScript that expects a browser
// around it, and yt-dlp hands that to a program called `phantomjs`. PhantomJS itself ended in 2018 with its holes open. This gives
// the scripts of a page what they look for, in a context of their own that has no way to files, programs or the network.
//
// Tests/phantom.js runs both parts in Node, with the real yt-dlp.

enum Phantom {
    /// For yt-dlp's own script. Gets `host`, which can do what JavaScript cannot, and returns what runs the timers.
    static let outside = #"""
    (function (host) {
      const timers = [], cookies = [];
      let last = 0;
      const later = (run, delay) => { timers.push({ id: ++last, at: Date.now() + (Number(delay) || 0), run }); return last; };
      const drop = id => { const i = timers.findIndex(t => t.id === id); if (i >= 0) timers.splice(i, 1); };

      class Page {
        constructor() { Object.assign(this, { url: '', content: '', settings: {}, onLoadStarted: null, onLoadFinished: null }); this.enter('', ''); }
        // Nothing is ever loaded from here: yt-dlp fetches the pages itself.
        open(url) { this.finish(url ? 'fail' : 'success'); }
        finish(status) { later(() => { this.onLoadStarted?.(); this.onLoadFinished?.(status); }, 0); }
        enter(html, url) {
          Object.assign(this, { content: html, url });
          host.page(`(${JSON.stringify({ html, url, agent: this.settings.userAgent ?? '', cookies: cookies.map(c => `${c.name}=${c.value}`) })})`, true);
        }
        setContent(html, url) {
          this.enter(html, url);
          const known = new Map(cookies.map(c => [c.name, c])), domain = /^https?:\/\/([^/:?#]+)/.exec(url)?.[1] ?? '';
          for (const [name, value] of this.evaluate(function () { return document.changedCookies(); })) {
            if (known.has(name)) known.get(name).value = value; else phantom.addCookie({ name, value, domain });
          }
          this.finish('success');
        }
        evaluate(body, ...values) {
          const answer = host.page(`JSON.stringify([(${body}).apply(null, ${JSON.stringify(values)})])`, false);
          return JSON.parse(answer)[0];
        }
        close() {}
      }

      globalThis.phantom = {
        cookies, version: { major: 2, minor: 1, patch: 1 }, onError: null,
        addCookie(cookie) { cookies.push({ path: '/', httponly: false, secure: false, ...cookie }); return true; },
        exit(code) { host.exit(code ?? 0); },
      };
      globalThis.require = name => {
        if (name === 'webpage') return { create: () => new Page() };
        if (name === 'fs') return { read: path => host.read(path), write: (path, text) => host.write(path, text) };
        throw new Error(`There is no module called ${name}.`);
      };
      globalThis.window = globalThis;
      Object.assign(globalThis, { setTimeout: later, clearTimeout: drop });

      return () => {
        while (timers.length) {
          const next = timers.reduce((a, b) => b.at < a.at ? b : a);
          drop(next.id);
          host.sleep(Math.max(0, next.at - Date.now()));
          next.run();
        }
      };
    })
    """#

    /// For the scripts of the page. Gets `{ html, url, agent, cookies }`.
    static let inside = #"""
    (function ({ html, url, agent, cookies }) {
      const nothing = () => {}, waiting = [], jar = new Map(cookies.map(c => [c.slice(0, c.indexOf('=')), c.slice(c.indexOf('=') + 1)])), changed = new Map();
      const [, protocol = '', host = '', path = '', search = '', hash = ''] = /^(\w+:)\/\/([^/?#]*)([^?#]*)(\?[^#]*)?(#.*)?$/.exec(url) ?? [];
      const location = { href: url, protocol, host, hostname: host.replace(/:\d+$/, ''), port: /:(\d+)$/.exec(host)?.[1] ?? '', pathname: path || '/', search, hash,
        origin: `${protocol}//${host}`, reload: nothing, replace: nothing, assign: nothing, toString: () => url };
      const element = name => ({
        tagName: name.toUpperCase(), nodeName: name.toUpperCase(), nodeType: 1, style: {}, children: [], childNodes: [], attributes: {}, innerHTML: '', src: '', clientWidth: 1440, clientHeight: 800,
        appendChild: child => child, removeChild: child => child, insertBefore: child => child, remove: nothing, addEventListener: nothing, removeEventListener: nothing,
        getElementsByTagName: () => [], querySelector: () => null, querySelectorAll: () => [], getContext: () => null,
        setAttribute(key, value) { this.attributes[key] = String(value); }, getAttribute(key) { return this.attributes[key] ?? null; },
      });
      const store = () => { const kept = new Map(); return { getItem: k => kept.get(String(k)) ?? null, setItem: (k, v) => { kept.set(String(k), String(v)); }, removeItem: k => { kept.delete(String(k)); }, clear: () => kept.clear() }; };
      const [documentElement, head, body] = ['html', 'head', 'body'].map(element);
      const document = {
        documentElement, head, body, location, doctype: { name: 'html' }, URL: url, domain: location.hostname, title: '', referrer: '', readyState: 'complete', characterSet: 'UTF-8', charset: 'UTF-8', hidden: false,
        get cookie() { return [...jar].map(pair => pair.join('=')).join('; '); },
        set cookie(text) {
          const pair = String(text).split(';')[0], cut = pair.indexOf('=');
          if (cut < 1) return;
          const [name, value] = [pair.slice(0, cut).trim(), pair.slice(cut + 1).trim()];
          jar.set(name, value);
          changed.set(name, value);
        },
        changedCookies: () => [...changed],
        createElement: element, createTextNode: text => ({ nodeType: 3, data: text }), write: nothing, addEventListener: nothing, removeEventListener: nothing,
        getElementById: () => null, getElementsByTagName: name => ({ html: [documentElement], head: [head], body: [body] })[String(name).toLowerCase()] ?? [],
        getElementsByClassName: () => [], querySelector: () => null, querySelectorAll: () => [],
      };
      // iq.com signs wrongly on purpose if this does not look like a browser. There these objects have nothing of their own.
      const inherited = values => Object.create(values);
      const LETTERS = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
      Object.assign(globalThis, {
        window: globalThis, self: globalThis, top: globalThis, parent: globalThis, document, location,
        navigator: inherited({ userAgent: agent, appVersion: agent.replace(/^Mozilla\//, ''), appName: 'Netscape', appCodeName: 'Mozilla', product: 'Gecko', vendor: '', platform: 'MacIntel', language: 'en-US', languages: ['en-US'], cookieEnabled: true, onLine: true, plugins: [], mimeTypes: [], javaEnabled: () => false }),
        screen: inherited({ width: 1440, height: 900, availWidth: 1440, availHeight: 875, colorDepth: 24, pixelDepth: 24 }),
        innerWidth: 1440, innerHeight: 800, outerWidth: 1440, outerHeight: 875, devicePixelRatio: 1, history: inherited({ length: 1 }), localStorage: store(), sessionStorage: store(),
        console: { log: nothing, info: nothing, debug: nothing, warn: nothing, error: nothing },
        addEventListener: nothing, removeEventListener: nothing, alert: nothing, setInterval: () => 0, clearInterval: nothing, clearTimeout: nothing,
        setTimeout: run => waiting.push(typeof run === 'function' ? run : () => (0, eval)(String(run))),
        btoa(text) {
          let out = '';
          for (let i = 0; i < text.length; i += 3) {
            const [a, b, c] = [0, 1, 2].map(n => text.charCodeAt(i + n)), bits = a << 16 | (b || 0) << 8 | (c || 0);
            out += LETTERS[bits >> 18] + LETTERS[bits >> 12 & 63] + (i + 1 < text.length ? LETTERS[bits >> 6 & 63] : '=') + (i + 2 < text.length ? LETTERS[bits & 63] : '=');
          }
          return out;
        },
        atob(text) {
          let out = '', bits = 0, count = 0;
          for (const letter of String(text).replace(/[\s=]/g, '')) {
            bits = (bits << 6 | LETTERS.indexOf(letter)) & 0xffffff;
            if ((count += 6) >= 8) out += String.fromCharCode(bits >> (count -= 8) & 255);
          }
          return out;
        },
      });
      // One script that fails does not stop the others, as in any browser.
      const attempt = run => { try { run(); } catch {} };
      for (const [, attributes, code] of html.matchAll(/<script\b([^>]*)>([\s\S]*?)<\/script>/gi)) {
        const type = /\btype\s*=\s*["']?([^"'\s>]*)/i.exec(attributes)?.[1];
        if (!/\bsrc\s*=/i.test(attributes) && (!type || /javascript$/i.test(type))) attempt(() => (0, eval)(code));
      }
      const onload = /<body\b[^>]*?\sonload\s*=\s*(?:"([^"]*)"|'([^']*)')/i.exec(html);
      if (onload) attempt(() => (0, eval)(onload[1] ?? onload[2]));
      if (typeof globalThis.onload === 'function') attempt(globalThis.onload);
      for (let runs = 0; waiting.length && runs < 1000; runs++) attempt(waiting.shift());
    })
    """#
}
