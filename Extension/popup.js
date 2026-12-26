import { ask } from './app.js';

const $ = id => document.getElementById(id);
const defaults = { button: true, excluded: [], takeover: true };
const settings = await chrome.storage.local.get(defaults);
const [tab] = await chrome.tabs.query({ active: true, currentWindow: true });
const isWeb = /^https?:/.test(tab?.url ?? ''), host = isWeb ? new URL(tab.url).hostname : '';

// What there is to download

if (isWeb) {
  const video = await chrome.tabs.sendMessage(tab.id, { type: 'video' }, { frameId: 0 }).catch(() => null);
  const menu = new XDMMenu({ hasVideo: false, addresses: [], ...video, tab: tab.id, all: true });
  XDMMenu.styleFor(document);
  $('found').append(menu.element);
} else {
  $('found').append(Object.assign(document.createElement('p'), { textContent: 'Open a page with a video to download it.', style: 'padding: 10px 12px; margin: 0' }));
}

// Settings

$('button').checked = settings.button;
$('takeover').checked = settings.takeover;
$('button').onchange = event => chrome.storage.local.set({ button: event.target.checked });
$('takeover').onchange = event => chrome.storage.local.set({ takeover: event.target.checked });
$('site').hidden = !isWeb;
$('site').lastElementChild.textContent = `Also on ${host}`;
$('here').checked = !settings.excluded.includes(host);
$('here').onchange = async event => {
  const { excluded } = await chrome.storage.local.get({ excluded: [] });
  await chrome.storage.local.set({ excluded: event.target.checked ? excluded.filter(h => h !== host) : [...new Set([...excluded, host])] });
};

// The app

$('open').onclick = () => ask('show').then(() => window.close(), error => { $('status').textContent = error.message; });

async function update() {
  try {
    const { status } = await ask('status', {}, 25_000);
    const speed = status.speed / 1e6;
    $('status').textContent = status.active ? `${status.active} running${speed > 0.05 ? ` · ${speed.toFixed(1)} MB/s` : ''}` : 'Ready';
    setTimeout(update, 1000);
  } catch (error) {
    $('status').textContent = error.kind === 'missing' ? 'App not found' : 'App not running';
  }
}
update();
