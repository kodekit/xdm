// Works out what a menu offers and passes the choice on to the app. The menus themselves live in web pages,
// so they only get to see labels and send back which row was clicked.

import './galleries.js';
import './sites.js';
import './takeover.js';
import { ask, cookiesFor, cookiesFrom, headersFor } from './app.js';
import { streamsIn, noticed } from './streams.js';

const TOOLS = ['yt-dlp', 'gallery-dl'];

chrome.runtime.onMessage.addListener((message, sender, reply) => {
  if (message.type === 'playlist' && sender.tab && typeof message.url === 'string') noticed(sender.tab.id, sender.documentId, message);
  if (message.type === 'pointer' && sender.tab && sender.frameId) chrome.tabs.sendMessage(sender.tab.id, message, { frameId: 0 }).catch(() => {});
  if (message.type === 'ahead' && sender.tab) {
    lookAhead(message, sender).then(() => reply(null), () => reply(null));
    return true;
  }
});

chrome.runtime.onConnect.addListener(port => {
  if (port.name !== 'menu') return;
  const menu = { sources: [], meant: null };
  const send = message => { try { port.postMessage(message); } catch {} };
  port.onMessage.addListener(async message => {
    try {
      if (message.type === 'look') await look(message, port.sender, menu, send);
      if (message.type === 'pick') { const { isResumed } = await pick(message, menu); send({ type: 'added', pick: message.pick, isResumed }); }
    } catch (error) { send({ type: 'error', pick: message.pick, kind: error.kind, message: error.message }); }
  });
});

// Looking up

async function look(query, sender, menu, send) {
  query = behindAd(query, sender);
  const { tab, frame, candidates } = await (menu.meant = videosMeant(query, sender));
  const onProgress = ({ name, fraction }) => send({ type: 'progress', name, fraction });
  const inspectAll = async candidates => {
    const looked = await Promise.all(candidates.map(c => inspect(c, tab.id, { onProgress }).catch(error => ({ ...c, error }))));
    // Of what the page was only told about, just the video that plays is meant.
    // It may have been told twice, for example the address of the playlist and its text, or several servers.
    const seen = new Set(), isNew = c => { const key = JSON.stringify([Math.round(lengthOf(c)), c.reply.media?.qualities.map(q => q.label)]); return !seen.has(key) && !!seen.add(key); };
    return looked.filter(c => !c.isHint || c.error || (!query.duration || near(lengthOf(c), query.duration)) && isNew(c));
  };
  const looked = await inspectAll(candidates);
  if (candidates.some(c => c.isHint) && !looked.some(c => c.reply)) looked.unshift(...await inspectAll(await candidatesFor({ ...query, tool: 'yt-dlp' }, tab, frame, sender.documentId)));
  let found = arrange(looked.filter(c => c.reply), query);
  if (!found.length && query.link && query.tool === 'yt-dlp' && query.duration && !['drm', 'missing', 'unavailable', 'closed'].includes(looked[0].error.kind)) {
    // yt-dlp is stuck on a site it should know. What the player itself loaded may still do.
    const streams = (await candidatesFor({ ...query, link: null, tool: null }, tab, frame, sender.documentId)).filter(c => c.kind !== 'page');
    found = arrange((await inspectAll(streams)).filter(c => c.reply && near(lengthOf(c), query.duration)), query);
  }
  // An addition to the file that plays has to be the same video, not another one of the page.
  if (query.isMore && query.duration) found = found.filter(c => near(lengthOf(c), query.duration));
  if (!found.length) throw looked[0].error ?? Object.assign(new Error('Nothing else was found.'), { kind: 'none' });
  menu.sources = found;
  send({ type: 'found', sources: found.map(describe) });
}

/** Google's player for ads lies over that of the site, in a frame of its own. Someone who clicks there wants the video behind it. */
function behindAd(query, sender) {
  const isAd = sender.tab && /^https:\/\/imasdk\.googleapis\.com\//.test(sender.url) && XDMSites.isKnown(sender.tab.url);
  return isAd ? { ...query, link: XDMSites.link(null, sender.tab.url), tool: 'yt-dlp', duration: null, height: null } : query;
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
  const tool = TOOLS.find(t => t === query.tool);
  const ofPage = async url => ({
    kind: 'page', request: { ...common, url, tool, headers: headersFor(frame === url ? page : frame), cookies: await cookiesFor(url) },
  });
  if (query.link) return [await ofPage(query.link)];
  if (tool) return [await ofPage(frame)];

  // What the page has loaded comes first. Playlists it was only told about count if there is nothing else.
  const known = await streamsIn(tab.id), loaded = known.filter(s => !s.isHint), all = loaded.some(s => s.kind !== 'file') ? loaded : known, own = all.filter(s => s.document === document || !s.document);
  const streams = query.all || !own.length ? all : own;
  const direct = (query.addresses ?? []).slice(0, 12).map(({ url, height }) => ({ kind: 'file', ...all.find(s => s.url === url), url, height })).sort((a, b) => (b.height ?? 0) - (a.height ?? 0));
  const lists = streams.filter(s => s.kind !== 'file').slice(0, query.all ? 8 : 5);
  // A video with an address of its own is that file. Otherwise the page feeds it from one of its streams.
  const chosen = query.all ? [...new Map([...direct, ...lists, ...streams].map(s => [s.url, s])).values()].slice(0, 12)
    : direct.length ? direct : lists.length ? lists : streams.slice(0, 3);
  if (!chosen.length) return query.all && !query.hasVideo ? [] : [await ofPage(frame)];
  // What the page sent is best. It is not always known, for example if the page itself found the playlist somewhere.
  const sent = async s => s.headers ? { headers: s.headers } : { headers: headersFor(frame), cookies: await cookiesFrom(frame, s.url) };
  return Promise.all(chosen.map(async s => ({ kind: s.kind, document: s.document, bytes: s.bytes, height: s.height, isHint: s.isHint, request: { ...common, url: s.url, isStream: s.kind === 'hls', ...await sent(s) } })));
}

async function inspect(candidate, tab, { quiet, opened, onProgress } = {}) {
  const look = async request => {
    const key = JSON.stringify([request.url, request.tool ?? null, ...candidate.kind === 'page' ? [] : [request.height ?? null, request.title ?? null]]);
    const known = await answers.get(key);
    if (known) return { ...candidate, request, reply: known };
    return { ...candidate, request, reply: await answers.add(key, ask('look', { ...request, quiet, opened }, undefined, onProgress), quiet) };
  };
  try {
    return await look(candidate.request);
  } catch (error) {
    // Some playlist addresses work only once. The page still has what it received.
    if (candidate.kind !== 'hls' || error.kind === 'drm' || !candidate.document || candidate.request.url.startsWith('data:')) throw error;
    const url = await chrome.tabs.sendMessage(tab, { type: 'text', url: candidate.request.url }, { documentId: candidate.document }).catch(() => null);
    if (!url) throw error;
    return look({ ...candidate.request, url });
  }
}

/** What the app has said within the last hour, so that a list opens without asking it again. Chrome stops this script now and then,
 *  hence the copy in its session storage. A click waits for a question that is under way, and asks again if that comes to nothing. */
const answers = {
  LIMIT: 60, AGE: 55 * 60_000, running: new Map(),
  stored: chrome.storage.session.get('answers').then(all => new Map(all.answers ?? []), () => new Map()),
  async get(key) {
    const stored = await this.stored, known = stored.get(key);
    if (known?.until > Date.now()) return known.reply;
    stored.delete(key);
    return this.running.get(key)?.catch(() => null) ?? null;
  },
  async add(key, question, isQuiet) {
    if (isQuiet) this.running.set(key, question);
    try {
      const reply = await question, stored = await this.stored;
      stored.delete(key);
      stored.set(key, { until: Date.now() + this.AGE, reply });
      while (stored.size > this.LIMIT) stored.delete(stored.keys().next().value);
      // Long playlists are not worth the space.
      chrome.storage.session.set({ answers: [...stored].filter(([, a]) => (a.reply.media?.entries.length ?? 0) < 50) }).catch(() => {});
      return reply;
    } finally { if (this.running.get(key) === question) this.running.delete(key); }
  },
};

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

// Looking ahead: as soon as the page of a video is open, or a video plays or has the pointer on it, the app finds out what
// there is, so that the list is there at once when someone clicks.

const ahead = { asked: new Map(), waiting: [], isBusy: false, pausedUntil: 0 };

async function lookAhead(query, sender) {
  const { ahead: isOn = true } = await chrome.storage.local.get('ahead');
  if (!isOn || sender.tab.incognito || Date.now() < ahead.pausedUntil) return;
  query = behindAd(query, sender);
  // Only the page itself can say what it is about, not a frame in it.
  const opened = !!query.link && query.link === XDMSites.ofPage(sender.tab.url) || undefined;
  query.tool = query.link ? 'yt-dlp' : null;
  const { tab, frame, candidates } = await videosMeant(query, sender);
  // The menu also asks what else the site has if the page plays a single file.
  if (!query.link && candidates.every(c => c.kind === 'file')) candidates.push(...await candidatesFor({ ...query, tool: 'yt-dlp' }, tab, frame, sender.documentId));
  const key = candidates.map(c => c.request.url).join(' '), before = ahead.asked.get(key);
  if (before && before.until > Date.now()) return;
  ahead.asked.set(key, { until: Date.now() + 50 * 60_000 });
  if (ahead.asked.size > 200) ahead.asked.delete(ahead.asked.keys().next().value);
  const isDone = await inTurn(async () => {
    const looked = await Promise.all(candidates.map(c => inspect(c, tab.id, { quiet: true, opened }).catch(error => ({ error }))));
    const isAway = looked.some(c => ['unavailable', 'missing', 'closed'].includes(c.error?.kind));
    if (isAway) ahead.pausedUntil = Date.now() + 30_000;
    return !isAway;
  });
  if (!isDone) ahead.asked.delete(key);
}

/** One after the other, the latest first. What had to wait for long is no longer looked at by anyone. */
function inTurn(work) {
  return new Promise(resolve => {
    ahead.waiting.push({ work, resolve });
    if (ahead.waiting.length > 3) ahead.waiting.shift().resolve(false);
    if (!ahead.isBusy) workOff();
  });
}

async function workOff() {
  ahead.isBusy = true;
  for (let next; next = ahead.waiting.pop();) next.resolve(await next.work().catch(() => true));
  ahead.isBusy = false;
}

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
      label: q.label, detail: detailOf(q), size: q.bytes ? (q.isEstimate ? '≈ ' : '') + bytes(q.bytes) : '',
      isSound: q.kind === 'audio' && !q.isTrack, isMore: q.isAlternate, isTrack: q.isTrack,
    })),
  };
}

const detailOf = q => (['file', 'all'].includes(q.kind) ? [q.name, q.codecs] : [q.container?.toUpperCase(), q.codecs, q.isSilent && 'no sound'])
  .filter(text => text && text.toUpperCase() !== q.label.toUpperCase()).join(' · ');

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

/** `choice` is `[source, row]`, or what is wanted if the list was not there yet. */
async function pick({ pick: choice }, menu) {
  if (typeof choice === 'string') {
    const { candidates } = await menu.meant; // a quick click comes before this is known
    return ask('add', { ...candidates[0].request, want: { kind: ['mp3', 'all'].includes(choice) ? choice : 'video' } });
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
  const { id, kind, height } = media.qualities[row];
  return ask('add', { ...request, title: media.title, token: media.token, want: { kind: kind === 'audio' && id.startsWith('mp3:') ? 'mp3' : kind, height, id } });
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
