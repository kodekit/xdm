// Works out what a menu offers and passes the choice on to the app. The menus themselves live in web pages,
// so they only get to see labels and send back which row was clicked.

import './sites.js';
import './takeover.js';
import { ask, cookiesFor, cookiesFrom, headersFor } from './app.js';
import { streamsIn, noticed } from './streams.js';

chrome.runtime.onMessage.addListener((message, sender) => {
  if (message.type === 'playlist' && sender.tab && typeof message.url === 'string') noticed(sender.tab.id, sender.documentId, message);
});

chrome.runtime.onConnect.addListener(port => {
  if (port.name !== 'menu') return;
  const menu = { sources: [], meant: null };
  const send = message => { try { port.postMessage(message); } catch {} };
  port.onMessage.addListener(async message => {
    try {
      if (message.type === 'look') await look(message, port.sender, menu, send);
      if (message.type === 'pick') { await pick(message, menu); send({ type: 'added', pick: message.pick }); }
    } catch (error) { send({ type: 'error', pick: message.pick, kind: error.kind, message: error.message }); }
  });
});

// Looking up

async function look(query, sender, menu, send) {
  const { tab, frame, candidates } = await (menu.meant = videosMeant(query, sender));
  const inspectAll = candidates => Promise.all(candidates.map(c => inspect(c, tab.id).catch(error => ({ ...c, error }))));
  const looked = await inspectAll(candidates);
  let found = arrange(looked.filter(c => c.reply), query);
  if (!found.length && query.link && query.duration && !['drm', 'missing', 'unavailable', 'closed'].includes(looked[0].error.kind)) {
    // yt-dlp is stuck on a site it should know. What the player itself loaded may still do.
    const streams = (await candidatesFor({ ...query, link: null }, tab, frame, sender.documentId)).filter(c => c.kind !== 'page');
    found = arrange((await inspectAll(streams)).filter(c => c.reply && near(lengthOf(c), query.duration)), query);
  }
  if (!found.length) throw looked[0].error;
  menu.sources = found;
  send({ type: 'found', sources: found.map(describe) });
}

async function videosMeant(query, sender) {
  // Only our own popup may name a tab; a page is always asked about itself.
  const isPopup = sender.url.startsWith(chrome.runtime.getURL('')), tab = isPopup ? await chrome.tabs.get(query.tab) : sender.tab;
  // A frame without an address of its own, such as `about:srcdoc`, belongs to the page around it.
  const frame = !isPopup && /^https?:/.test(sender.url) ? sender.url : tab.url;
  const candidates = await candidatesFor(query, tab, frame, sender.documentId);
  if (!candidates.length) throw Object.assign(new Error('No video was found on this page.'), { kind: 'none' });
  return { tab, frame, candidates };
}

async function candidatesFor(query, tab, frame, document) {
  const page = tab.url, title = pageTitle(tab), common = { page, title, height: query.height ?? undefined };
  const ofPage = async url => ({
    kind: 'page', request: { ...common, url, headers: headersFor(frame === url ? page : frame), cookies: await cookiesFor(url) },
  });
  if (query.link) return [await ofPage(query.link)];
  if (query.search) return [await ofPage(frame)];

  const all = await streamsIn(tab.id), own = all.filter(s => s.document === document || !s.document);
  const streams = query.all || !own.length ? all : own;
  const direct = (query.addresses ?? []).slice(0, 12).map(({ url, height }) => ({ kind: 'file', ...all.find(s => s.url === url), url, height })).sort((a, b) => (b.height ?? 0) - (a.height ?? 0));
  const lists = streams.filter(s => s.kind !== 'file').slice(0, query.all ? 8 : 5);
  // A video with an address of its own is that file. Otherwise the page feeds it from one of its streams.
  const chosen = query.all ? [...new Map([...direct, ...lists, ...streams].map(s => [s.url, s])).values()].slice(0, 12)
    : direct.length ? direct : lists.length ? lists : streams.slice(0, 3);
  if (!chosen.length) return query.all && !query.hasVideo ? [] : [await ofPage(frame)];
  // What the page sent is best. It is not always known, for example if the page itself found the playlist somewhere.
  const sent = async s => s.headers ? { headers: s.headers } : { headers: headersFor(frame), cookies: await cookiesFrom(frame, s.url) };
  return Promise.all(chosen.map(async s => ({ kind: s.kind, document: s.document, bytes: s.bytes, height: s.height, request: { ...common, url: s.url, isStream: s.kind === 'hls', ...await sent(s) } })));
}

async function inspect(candidate, tab) {
  try {
    return { ...candidate, reply: await ask('look', candidate.request) };
  } catch (error) {
    // Some playlist addresses work only once. The page still has what it received.
    if (candidate.kind !== 'hls' || error.kind === 'drm' || !candidate.document || candidate.request.url.startsWith('data:')) throw error;
    const url = await chrome.tabs.sendMessage(tab, { type: 'text', url: candidate.request.url }, { documentId: candidate.document }).catch(() => null);
    if (!url) throw error;
    const request = { ...candidate.request, url };
    return { ...candidate, request, reply: await ask('look', request) };
  }
}

const lengthOf = source => source.reply.media?.duration ?? null;
const near = (a, b) => a !== null && b !== null && Math.abs(a - b) < 1.5;

/** Puts the stream that is playing first and drops single versions of a stream that is there as a whole. */
function arrange(found, query) {
  const isWhole = source => source.reply.media?.qualities.some(q => q.kind === 'video' && q.id !== 'stream');
  const kept = found.filter(s => isWhole(s) || !s.reply.media || !found.some(o => o !== s && isWhole(o) && near(lengthOf(o), lengthOf(s))));
  const matches = source => query.duration && near(lengthOf(source), query.duration) ? 0 : 1;
  return kept.map((source, order) => ({ source, order })).sort((a, b) => matches(a.source) - matches(b.source) || a.order - b.order).map(s => s.source);
}

const pageTitle = tab => (tab.title ?? '').replace(/^\(\d+\+?\)\s*/, '').trim() || undefined;

// Describing

function describe({ reply, request, height }) {
  if (reply.file) {
    const kind = reply.file.name.split('.').pop().toUpperCase();
    return { title: request.title ?? reply.file.name, isFile: true, rows: [{ label: height ? `${height}p` : kind, detail: height ? kind : '', size: bytes(reply.file.bytes) }] };
  }
  const { title, qualities, entries, isLive } = reply.media;
  if (entries.length) {
    return { title, rows: [{ label: `All ${entries.length} videos`, detail: 'Best quality' }, ...entries.slice(0, 100).map((e, n) => ({ label: `${n + 1}`, detail: e.title, size: clock(e.duration) }))] };
  }
  return {
    title, isLive,
    rows: qualities.map(q => ({
      label: q.label, detail: [q.kind === 'video' && q.container.toUpperCase(), q.kind === 'video' && q.codecs, q.isSilent && 'no sound'].filter(Boolean).join(' · '),
      size: q.bytes ? (q.isEstimate ? '≈ ' : '') + bytes(q.bytes) : '', isSound: q.kind === 'audio', isMore: q.isAlternate,
    })),
  };
}

function bytes(count) {
  if (!count) return '';
  const units = ['B', 'KB', 'MB', 'GB', 'TB'];
  let unit = 0;
  while (count >= 999.5 && unit < 4) { count /= 1000; unit++; }
  return `${count.toFixed(count >= 100 || unit < 2 ? 0 : 1)} ${units[unit]}`;
}

function clock(seconds) {
  if (!seconds) return '';
  const s = Math.round(seconds), two = n => String(n).padStart(2, '0');
  return s >= 3600 ? `${Math.floor(s / 3600)}:${two(Math.floor(s % 3600 / 60))}:${two(s % 60)}` : `${Math.floor(s / 60)}:${two(s % 60)}`;
}

// Downloading

/** `choice` is `[source, row]`, or a kind of file if the list was not there yet. */
async function pick({ pick: choice }, menu) {
  if (typeof choice === 'string') {
    const { candidates } = await menu.meant; // a quick click comes before this is known
    return ask('add', { ...candidates[0].request, want: { kind: choice === 'mp3' ? 'mp3' : 'video' } });
  }
  const { request, reply } = menu.sources[choice[0]], row = choice[1], media = reply.media;
  if (reply.file) {
    const extension = reply.file.name.includes('.') ? '.' + reply.file.name.split('.').pop() : '';
    return ask('add', { ...request, name: request.title && !request.title.endsWith(extension) ? request.title + extension : reply.file.name });
  }
  if (media.entries.length) {
    const entry = media.entries[row - 1];
    return ask('add', { ...request, title: entry?.title ?? media.title, url: entry?.url ?? request.url, playlistIndex: entry?.index, want: { kind: 'video' } });
  }
  const quality = media.qualities[row], kind = quality.kind === 'video' ? 'video' : quality.id.startsWith('mp3:') ? 'mp3' : 'm4a';
  return ask('add', { ...request, title: media.title, token: media.token, want: { kind, height: quality.height, id: quality.id } });
}

// The context menu

chrome.runtime.onInstalled.addListener(() => {
  ask('hello').catch(() => {}); // the app's settings then show that the connection works
  chrome.contextMenus.removeAll(() => {
    chrome.contextMenus.create({ id: 'link', title: 'Download link with XDM', contexts: ['link'] });
    chrome.contextMenus.create({ id: 'media', title: 'Download with XDM', contexts: ['video', 'audio', 'image'] });
    chrome.contextMenus.create({ id: 'page', title: 'Download video on this page with XDM', contexts: ['page'], documentUrlPatterns: ['http://*/*', 'https://*/*'] });
  });
});

chrome.contextMenus.onClicked.addListener(async (info, tab) => {
  const isWeb = url => /^https?:/.test(url ?? ''), frame = [info.frameUrl, info.pageUrl].find(isWeb);
  const url = [info.menuItemId === 'link' && info.linkUrl, info.menuItemId === 'media' && info.srcUrl, frame].find(isWeb);
  if (!url) return;
  try {
    await ask('add', { url, page: tab?.url, title: info.menuItemId === 'page' && tab ? pageTitle(tab) : undefined, headers: headersFor(frame), cookies: await cookiesFor(url) });
    flash(tab, '✓', '#1f9d55');
  } catch { flash(tab, '!', '#d93025'); }
});

async function flash(tab, text, color) {
  if (!tab) return;
  const before = await chrome.action.getBadgeText({ tabId: tab.id });
  const set = async (text, color) => { await chrome.action.setBadgeText({ tabId: tab.id, text }); await chrome.action.setBadgeBackgroundColor({ tabId: tab.id, color }); };
  await set(text, color).catch(() => {});
  setTimeout(() => set(before, '#2f6fed').catch(() => {}), 2000);
}
chrome.action.setBadgeBackgroundColor({ color: '#2f6fed' });
