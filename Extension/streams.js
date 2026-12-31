// Remembers the media each tab loads, so that videos without a visible address can be downloaded too.
// Chrome stops this script when nothing happens for a while, so the lists are kept in session storage.

import './sites.js';

const LIMIT = 40;
const tabs = new Map();
const requests = new Map();

const pathOf = url => { try { return new URL(url).pathname.toLowerCase(); } catch { return ''; } };

function load(tab) {
  if (!tabs.has(tab)) tabs.set(tab, chrome.storage.session.get(`tab${tab}`).then(all => all[`tab${tab}`] ?? []));
  return tabs.get(tab);
}

async function change(tab, edit) {
  const list = await load(tab);
  if (edit(list) === false) return;
  if (list.length > LIMIT) list.splice(0, list.length - LIMIT);
  chrome.storage.session.set({ [`tab${tab}`]: list }).catch(() => {});
  // On sites that yt-dlp reads, the number of streams says nothing about the number of videos.
  const { url } = await chrome.tabs.get(tab).catch(() => ({}));
  const count = XDMSites.isKnown(url) ? 0 : visible(list).filter(e => !e.isHint).length;
  chrome.action.setBadgeText({ tabId: tab, text: count ? String(count) : '' }).catch(() => {});
}

/** Versions of a stream that belong to a list we also have are not worth showing by themselves. */
const visible = list => {
  const children = new Set(list.flatMap(e => e.children ?? []));
  return list.filter(e => !children.has(e.url));
};

export async function streamsIn(tab) { return visible(await load(tab)).toReversed(); }

export function forget(tab) {
  tabs.delete(tab);
  chrome.storage.session.remove(`tab${tab}`).catch(() => {});
}

/** Adds what the script inside the page noticed (see hook.js). A hint is a playlist that was named, but not loaded so far. */
export function noticed(tab, document, { url, children, isHint }) {
  return change(tab, list => {
    const known = list.find(e => e.url === url);
    if (isHint) {
      const hints = list.filter(e => e.isHint);
      if (known) return false;
      if (hints.length >= 10) list.splice(list.indexOf(hints[0]), 1);
      list.push({ url, kind: 'hls', document, isHint });
    } else if (known) {
      delete known.isHint;
      if (!children?.length || known.children) return false;
      known.children = children;
    } else {
      list.push({ url, kind: 'hls', document, children });
    }
  });
}

/** What kind of media a response is, or null. Pieces of streams are of no use alone. */
export function classify(url, type, mime, bytes) {
  const path = pathOf(url);
  if (/mpegurl/.test(mime) || path.endsWith('.m3u8')) return 'hls';
  if (/dash\+xml/.test(mime) || path.endsWith('.mpd')) return 'dash';
  if (/mp2t|iso\.segment/.test(mime) || /\.(ts|m4s|cmfv|cmfa|vtt|key)$/.test(path)) return null;
  const isMedia = /^(video|audio)\//.test(mime) || type === 'media' && /octet-stream/.test(mime);
  if (!isMedia) return null;
  // Players that assemble a video themselves fetch it in small stretches; the ones worth having are whole.
  if (type === 'media' || type === 'main_frame') return bytes === null || bytes > 100_000 ? 'file' : null;
  return bytes > 3_000_000 ? 'file' : null;
}

function watch() {
  const filter = { urls: ['http://*/*', 'https://*/*'], types: ['xmlhttprequest', 'media', 'main_frame'] };

  chrome.webRequest.onSendHeaders.addListener(details => {
    if (details.tabId < 0) return;
    if (requests.size > 500) requests.delete(requests.keys().next().value);
    requests.set(details.requestId, details.requestHeaders);
  }, filter, ['requestHeaders', 'extraHeaders']);

  chrome.webRequest.onResponseStarted.addListener(details => {
    const sent = requests.get(details.requestId); // not there if this script had not started yet when the request went out
    requests.delete(details.requestId);
    if (details.tabId < 0) return;
    const header = name => details.responseHeaders?.find(h => h.name.toLowerCase() === name)?.value ?? '';
    const mime = header('content-type').toLowerCase();
    // A new page starts a new list. A click that only starts a download does not.
    const isPage = details.type === 'main_frame' && !/attachment/i.test(header('content-disposition')) && /^(text|image|video|audio)\/|html|json|pdf/.test(mime);
    if (isPage) change(details.tabId, list => list.length ? void (list.length = 0) : false);
    if (![200, 206].includes(details.statusCode) || details.method !== 'GET' || (details.type === 'main_frame' && !isPage)) return;

    const bytes = Number(header('content-range').split('/')[1]) || Number(header('content-length')) || null;
    const kind = classify(details.url, details.type, mime, bytes);
    // Known sites load their videos in small stretches of plain files, which would only be in the way.
    if (!kind || kind !== 'hls' && XDMSites.isKnown(details.initiator ?? details.url)) return;
    const headers = sent && Object.fromEntries(sent.filter(h => h.value && !/^(range|sec-|accept-encoding|if-|priority|upgrade)/i.test(h.name)).map(h => [h.name, h.value]));
    change(details.tabId, list => {
      const known = list.find(e => e.url === details.url);
      if (known?.headers) return false;
      if (known) { Object.assign(known, { headers, kind, bytes }); delete known.isHint; }
      else list.push({ url: details.url, kind, bytes, headers, document: details.documentId });
    });
  }, filter, ['responseHeaders', 'extraHeaders']);

  chrome.webRequest.onErrorOccurred.addListener(details => { requests.delete(details.requestId); }, filter);
  chrome.tabs.onRemoved.addListener(forget);
}

if (globalThis.chrome?.webRequest) watch();
