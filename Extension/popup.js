import { ask, cookiesOf } from './app.js';

const $ = id => document.getElementById(id);
const defaults = { button: true, photos: true, excluded: [], takeover: true, ahead: true };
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

for (const name of ['button', 'photos', 'takeover', 'ahead']) {
  $(name).checked = settings[name];
  $(name).onchange = event => chrome.storage.local.set({ [name]: event.target.checked });
}
$('site').hidden = !isWeb;
$('site').lastElementChild.textContent = `Also on ${host}`;
$('here').checked = !settings.excluded.includes(host);
$('here').onchange = async event => {
  const { excluded } = await chrome.storage.local.get({ excluded: [] });
  await chrome.storage.local.set({ excluded: event.target.checked ? excluded.filter(h => h !== host) : [...new Set([...excluded, host])] });
};

// The sign-in for this site

const signIn = { note: $('signin').querySelector('p') };
signIn.usual = signIn.note.textContent;

function showSignIn({ site, isSaved, isAlways }) {
  signIn.site = site;
  $('signin').hidden = false;
  $('keep').nextElementSibling.textContent = `Keep my sign-in for ${site} in XDM`;
  $('keep').checked = isSaved;
  $('always').checked = isAlways;
  $('everywhere').hidden = !isSaved;
}

async function changeSignIn() {
  const { site } = signIn, isKept = $('keep').checked, before = { site, isSaved: !isKept, isAlways: false };
  signIn.note.className = '';
  signIn.note.textContent = signIn.usual;
  try {
    const { signIn: now } = isKept
      ? await ask('signIn', { url: tab.url, cookies: await cookiesOf(site), headers: { 'User-Agent': navigator.userAgent }, always: $('always').checked })
      : await ask('signOut', { url: tab.url });
    showSignIn(now);
  } catch (error) {
    showSignIn(before);
    signIn.note.className = 'error';
    signIn.note.textContent = error.message;
  }
}
$('keep').onchange = $('always').onchange = changeSignIn;
if (isWeb && !tab.incognito) ask('signIn', { url: tab.url }).then(reply => showSignIn(reply.signIn), () => {});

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
