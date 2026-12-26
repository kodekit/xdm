// Hands ordinary downloads to XDM. The browser only lets go once the app has confirmed that it can get
// the same file, so nothing is lost if a link works just once or the app is not there.

import { ask, cookiesFor, headersFor } from './app.js';

const MINIMUM = 1_000_000;
let missingUntil = 0;

chrome.downloads.onDeterminingFilename.addListener((item, suggest) => {
  if (Date.now() < missingUntil || item.byExtensionId || item.incognito || !/^https?:/.test(item.url)
    || item.totalBytes < MINIMUM || /^text\/html/.test(item.mime) || item.state !== 'in_progress') return;
  takeOver(item).then(async taken => {
    if (taken) {
      await chrome.downloads.cancel(item.id).catch(() => {});
      await chrome.downloads.erase({ id: item.id }).catch(() => {});
    }
    try { suggest(); } catch {}
  });
  return true;
});

async function takeOver(item) {
  const { takeover = true } = await chrome.storage.local.get('takeover');
  if (!takeover) return false;
  const final = item.finalUrl || item.url;
  try {
    await ask('add', {
      url: item.url, alternative: final === item.url ? undefined : final, page: item.referrer || undefined,
      name: item.filename, size: item.totalBytes, headers: headersFor(item.referrer), cookies: await cookiesFor(item.url, final),
    }, 30_000);
    return true;
  } catch (error) {
    if (error.kind === 'missing') missingUntil = Date.now() + 60_000;
    console.info('Left to the browser:', error.message);
    return false;
  }
}
