// Runs inside the page. Some players fetch their playlist from an address that gives nothing away, put it together in the
// page itself, or get it in the middle of an answer of the site, as JSON or as a script that calls the page (JSONP). This looks
// at what the page reads and mentions playlists to content.js. It changes nothing the page can see and sends nothing anywhere.
(() => {
  const MARK = '#EXTM3U';
  const kept = new Map(); // address -> text, in case it only works once
  let size = 0;

  function children(text, base) {
    if (!text.includes('#EXT-X-STREAM-INF')) return undefined;
    const found = [];
    for (const line of text.split(/\r?\n/)) {
      const address = line.startsWith('#') ? line.match(/^#EXT-X-(?:MEDIA|I-FRAME-STREAM-INF):.*URI="([^"]+)"/)?.[1] : line.trim();
      if (address) try { found.push(new URL(address, base).href); } catch {}
    }
    return found;
  }

  function report(url, text) {
    const address = url || `inline:${text.length}:${text.slice(0, 2000)}`;
    if (kept.has(address)) return;
    if (text.length < 2_000_000) {
      kept.set(address, { url, text });
      size += text.length;
      while (size > 8_000_000 || kept.size > 20) {
        const [oldest, entry] = kept.entries().next().value;
        kept.delete(oldest);
        size -= entry.text.length;
      }
    }
    const isInline = !/^https?:/.test(url);
    tell({ url: isInline ? inline(text) : url, children: children(text, isInline ? document.baseURI : url) });
  }

  const tell = detail => document.dispatchEvent(new CustomEvent('xdm-playlist', { detail: JSON.stringify(detail) }));

  /** The playlist itself as an address, with every link in it spelled out. */
  function inline(text, base = document.baseURI) {
    const absolute = address => { try { return new URL(address, base).href; } catch { return address; } };
    const full = text.split(/\r?\n/).map(line => line.startsWith('#')
      ? line.replace(/URI="([^"]+)"/, (_, address) => `URI="${absolute(address)}"`)
      : line.trim() && absolute(line.trim())).join('\n');
    let bytes = '';
    for (const byte of new TextEncoder().encode(full)) bytes += String.fromCharCode(byte);
    return 'data:application/vnd.apple.mpegurl;base64,' + btoa(bytes);
  }

  // Playlists named or written out in an answer of the site. The answer may be about other videos too, so these are only hints.

  const ADDRESS = /^[^\s<>"{}]{1,4000}\.m3u8(?:[?#][^\s<>"{}]*)?$/i, SUBTITLES = /\.(?:web)?(?:vtt|srt)\.m3u8/i;

  function search(answer, base) {
    let left = 20_000;
    const whole = new Set(), partial = new Map(), texts = []; // partial: folder -> names in it
    const folderIn = value => Object.values(value).find(v => typeof v === 'string' && /^https?:\/\/[^\s?#]+\/$/.test(v));
    /** Where the pieces of a playlist lie that is written out: named next to it, or a little below that. */
    const folderNear = (value, depth = 0) => folderIn(value) ?? (depth < 3 ? Object.values(value).map(v => v && typeof v === 'object' && folderNear(v, depth + 1)).find(Boolean) : null);
    (function walk(value, folder, depth, parent) {
      if (left-- < 0 || depth > 12) return;
      if (typeof value === 'string') {
        if (value.startsWith(MARK)) texts.push(inline(value, folder ?? folderNear(parent) ?? base));
        else if (value.length < 4000 && ADDRESS.test(value) && !SUBTITLES.test(value)) {
          if (/^(https?:)?\/\//i.test(value)) whole.add(new URL(value, base).href);
          else if (folder) partial.set(folder, [...partial.get(folder) ?? [], value]);
        }
      } else if (value && typeof value === 'object') {
        // Some sites name the folder and the file apart.
        const own = folderIn(value);
        for (const item of Array.isArray(value) ? value : Object.values(value)) walk(item, own ?? folder, depth + 1, value);
      }
    })(answer, null, 0, {});
    const names = new Set(); // the same file on several servers is one
    for (const [folder, files] of partial) {
      for (const file of files) if (!names.has(file) && !files.some(f => f !== file && f.startsWith(file))) { names.add(file); whole.add(new URL(file, folder).href); }
    }
    for (const url of [...texts.slice(0, 3), ...[...whole].slice(0, 7)]) if (!kept.has(url)) tell({ url, isHint: true });
  }

  const mayName = text => text.length < 5_000_000 && /\.m3u8|#EXTM3U/i.test(text);
  function searchText(url, text) { if (/^\s*[[{]/.test(text) && mayName(text)) search(JSON.parse(text), url || document.baseURI); }

  // content.js asks for the text if the address has stopped working.
  document.addEventListener('xdm-playlist-text', event => {
    const entry = kept.get(event.detail);
    document.dispatchEvent(new CustomEvent('xdm-playlist-answer', { detail: JSON.stringify({ url: event.detail, inline: entry ? inline(entry.text, entry.url) : null }) }));
  });

  const isPlaylist = text => text.startsWith(MARK);
  const startsLikeOne = buffer => buffer.byteLength > MARK.length && String.fromCharCode(...new Uint8Array(buffer, 0, MARK.length)) === MARK;
  const quietly = (body, ...values) => { try { body(...values); } catch {} };

  /** Runs `after` with every result of a built-in function. A proxy keeps everything else about it as it was. */
  function follow(owner, name, after) {
    const original = owner[name];
    owner[name] = new Proxy(original, {
      apply(target, self, args) {
        const result = Reflect.apply(target, self, args);
        quietly(after, self, result, args[0]);
        return result;
      },
    });
    return original;
  }

  const text = follow(Response.prototype, 'text', (response, result) => {
    result.then(value => quietly(isPlaylist(value) ? report : searchText, response.url, value), () => {});
  });
  follow(Response.prototype, 'json', (response, result) => {
    result.then(value => quietly(search, value, response.url || document.baseURI), () => {});
  });
  follow(Response.prototype, 'arrayBuffer', (response, result) => {
    result.then(value => startsLikeOne(value) && quietly(report, response.url, new TextDecoder().decode(value)), () => {});
  });

  follow(XMLHttpRequest.prototype, 'open', request => {
    request.addEventListener('load', () => quietly(() => {
      const { responseURL: url, responseType: type } = request;
      if (type === '' || type === 'text') {
        (isPlaylist(request.responseText) ? report : searchText)(url, request.responseText);
      } else if (type === 'json') {
        search(request.response, url);
      } else if (type === 'arraybuffer' && request.response && startsLikeOne(request.response)) {
        report(url, new TextDecoder().decode(request.response));
      }
    }), { once: true });
  });

  // An answer that is a script calls a function of the page, whose name is in the address.
  new MutationObserver(changes => {
    for (const { addedNodes } of changes) for (const node of addedNodes) {
      if (node.nodeName !== 'SCRIPT' || !node.src) continue;
      const name = /[?&](?:json_?)?(?:callback|cb|jsonp)=([\w$]+)/i.exec(node.src)?.[1], address = node.src;
      if (name && typeof window[name] === 'function') quietly(() => follow(window, name, (_, result, answer) => search(answer, address)));
    }
  }).observe(document, { childList: true, subtree: true });

  follow(URL, 'createObjectURL', (_, url, object) => {
    if (!(object instanceof Blob) || object.size > 2_000_000 || !/^$|mpegurl|text|octet/i.test(object.type)) return;
    text.call(new Response(object.slice(0, MARK.length))).then(head => {
      if (head === MARK) text.call(new Response(object)).then(value => quietly(report, '', value));
    }, () => {});
  });
})();
