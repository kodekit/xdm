// Runs inside the page. Some players fetch their playlist from an address that gives nothing away, or put it
// together in the page itself. This looks at the first characters of what the page reads and mentions playlists
// to content.js. It changes nothing the page can see and sends nothing anywhere.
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
    result.then(value => isPlaylist(value) && quietly(report, response.url, value), () => {});
  });
  follow(Response.prototype, 'arrayBuffer', (response, result) => {
    result.then(value => startsLikeOne(value) && quietly(report, response.url, new TextDecoder().decode(value)), () => {});
  });

  follow(XMLHttpRequest.prototype, 'open', request => {
    request.addEventListener('load', () => quietly(() => {
      const { responseURL: url, responseType: type } = request;
      if (type === '' || type === 'text') {
        if (isPlaylist(request.responseText)) report(url, request.responseText);
      } else if (type === 'arraybuffer' && request.response && startsLikeOne(request.response)) {
        report(url, new TextDecoder().decode(request.response));
      }
    }), { once: true });
  });

  follow(URL, 'createObjectURL', (_, url, object) => {
    if (!(object instanceof Blob) || object.size > 2_000_000 || !/^$|mpegurl|text|octet/i.test(object.type)) return;
    text.call(new Response(object.slice(0, MARK.length))).then(head => {
      if (head === MARK) text.call(new Response(object)).then(value => quietly(report, '', value));
    }, () => {});
  });
})();
