// The connection to the XDM app, by way of the small program Chrome starts for us (xdm-host).
// It is opened when something is needed, which also starts the app, and closed again when idle.

const HOST = 'com.kodekit.xdm';
const IDLE = 60_000;

export class AppError extends Error {
  constructor(kind, message) { super(message); this.kind = kind; }
}

let port = null, nextId = 1, idleTimer = 0;
const waiting = new Map();

/** Sends a request to the app and resolves with its answer. Rejects with an AppError. `onProgress` hears about tools being installed for it. */
export function ask(type, fields = {}, timeout = 90_000, onProgress = null) {
  return new Promise((resolve, reject) => {
    const id = nextId++, giveUp = () => settle(id, null, new AppError('timeout', 'XDM did not answer.'));
    waiting.set(id, { resolve, reject, timer: setTimeout(giveUp, timeout), giveUp, timeout, onProgress });
    clearTimeout(idleTimer);
    try {
      connect().postMessage({ id, type, ...fields, progress: onProgress ? true : undefined });
    } catch (error) {
      settle(id, null, new AppError('closed', String(error?.message ?? error)));
    }
  });
}

function connect() {
  if (port) return port;
  const mine = port = chrome.runtime.connectNative(HOST);
  mine.onMessage.addListener(message => {
    if (message.progress) return stillBusy(message.id, message.progress);
    const error = message.ok ? null : new AppError(message.error?.kind ?? 'invalid', message.error?.message ?? 'Something went wrong.');
    if (message.id) settle(message.id, message, error); else settleAll(error ?? new AppError('closed', 'XDM closed the connection.'));
  });
  mine.onDisconnect.addListener(() => {
    const reason = chrome.runtime.lastError?.message ?? '';
    if (port === mine) port = null;
    settleAll(/not found|forbidden/i.test(reason)
      ? new AppError('missing', 'The XDM app was not found. Install it and open it once.')
      : new AppError('closed', 'The connection to XDM was closed.'));
  });
  return mine;
}

/** The time starts again as long as something moves. */
function stillBusy(id, progress) {
  const request = waiting.get(id);
  if (!request) return;
  clearTimeout(request.timer);
  request.timer = setTimeout(request.giveUp, request.timeout);
  request.onProgress?.(progress);
}

function settle(id, message, error) {
  const request = waiting.get(id);
  if (!request) return;
  waiting.delete(id);
  clearTimeout(request.timer);
  if (error) request.reject(error); else request.resolve(message);
  if (!waiting.size) idleTimer = setTimeout(() => { port?.disconnect(); port = null; }, IDLE);
}

function settleAll(error) { for (const id of [...waiting.keys()]) settle(id, null, error); }

/** The cookies the browser would send to `urls`. The app gives them to yt-dlp only if a site insists on a sign-in. */
export const cookiesFor = (...urls) => cookies(urls, () => true);

/** Everything the browser knows about its user on `site`, which stands for all its subdomains. */
export const cookiesOf = async site => (await chrome.cookies.getAll({ domain: site })).map(record);

/** The cookies that go along when `page` loads something from `url`. Other sites get only those meant for that. */
export const cookiesFrom = (page, url) => cookies([url], isSameSite(page, url) ? () => true : c => c.sameSite === 'no_restriction');

async function cookies(urls, isWanted) {
  const found = new Map();
  for (const url of urls) {
    if (!/^https?:/.test(url ?? '')) continue;
    for (const c of (await chrome.cookies.getAll({ url }).catch(() => [])).filter(isWanted)) {
      found.set(`${c.domain}|${c.path}|${c.name}`, record(c));
    }
  }
  return [...found.values()];
}

const record = c => ({ name: c.name, value: c.value, domain: c.domain, path: c.path, secure: c.secure, hostOnly: c.hostOnly, expires: c.expirationDate });

/** Close enough without the list of public suffixes: endings such as `co.uk` count as one. */
export function isSameSite(a, b) {
  const site = address => {
    const { hostname } = new URL(address), names = hostname.split('.');
    if (/^[\d.]+$|:/.test(hostname)) return hostname;
    return names.slice(names.at(-1).length === 2 && /^(com?|org|net|gov|edu|ac)$/.test(names.at(-2)) ? -3 : -2).join('.');
  };
  try { return site(a) === site(b); } catch { return false; }
}

export function headersFor(page) {
  const headers = { 'User-Agent': navigator.userAgent };
  if (/^https?:/.test(page ?? '')) headers.Referer = page;
  return headers;
}
