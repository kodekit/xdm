// Starts a browser with the extension and works the download button the way a person would.
const { chromium } = require(process.env.PLAYWRIGHT ?? 'playwright');
const fs = require('fs'), path = require('path');
const { spawn } = require('child_process');
const assert = require('assert/strict');

const root = path.join(__dirname, '../..'), ID = 'calnkgodbbfhkomkpfcnbaoconciehdb';
const sleep = ms => new Promise(r => setTimeout(r, ms));
const until = async (what, test, ms = 15_000) => {
  for (const end = Date.now() + ms; Date.now() < end; await sleep(50)) { const value = await test(); if (value) return value; }
  throw new Error(`Timed out: ${what}`);
};

/** Not started by Playwright, which would handle downloads itself, before any extension sees them. */
async function launch({ profile, bin, env, args = [] }) {
  const extension = path.join(root, 'Extension'), kept = path.join(profile, 'downloads');
  for (const folder of ['Default', 'downloads', 'NativeMessagingHosts']) fs.mkdirSync(path.join(profile, folder), { recursive: true });
  fs.writeFileSync(path.join(profile, 'Default/Preferences'), JSON.stringify({ download: { default_directory: kept, prompt_for_download: false } }));
  fs.writeFileSync(path.join(profile, 'NativeMessagingHosts/com.kodekit.xdm.json'), JSON.stringify({
    name: 'com.kodekit.xdm', description: 'x', type: 'stdio', path: path.join(bin, 'xdm-host'), allowed_origins: [`chrome-extension://${ID}/`],
  }));
  const browser = spawn(process.env.XDM_BROWSER ?? chromium.executablePath(), [
    `--user-data-dir=${profile}`, '--remote-debugging-port=0', '--remote-debugging-pipe', '--enable-unsafe-extension-debugging',
    '--no-first-run', '--no-default-browser-check', '--disable-search-engine-choice-screen', '--password-store=basic', '--use-mock-keychain', '--window-size=1000,740',
    '--autoplay-policy=no-user-gesture-required', '--lang=en-US',
    '--disable-features=LocalNetworkAccessChecks', // the test pages of "public" sites load media from this computer
    ...process.env.HEADED ? [] : ['--headless=new'], ...process.platform === 'linux' ? ['--no-sandbox'] : [], ...args, 'about:blank',
  ], { env, stdio: ['ignore', 'ignore', 'pipe', 'pipe', 'pipe'] });
  const [, , messages, input, output] = browser.stdio;
  let log = '', answers = '';
  messages.on('data', data => { log += data; });
  output.on('data', data => { answers += data; });
  const address = await until('the browser', () => /DevTools listening on (ws:\S+)/.exec(log)?.[1], 40_000);
  input.write(JSON.stringify({ id: 1, method: 'Extensions.loadUnpacked', params: { path: extension } }) + '\0'); // Google Chrome ignores --load-extension
  assert.match(await until('the browser to load the extension', () => answers.includes('\0') && answers, 40_000), new RegExp(ID));
  const connection = await chromium.connectOverCDP(address);
  const context = connection.contexts()[0];
  await (await connection.newBrowserCDPSession()).send('Browser.setDownloadBehavior', { behavior: 'default' }); // undo what Playwright sets
  const background = () => until('the extension', () => context.serviceWorkers().findLast(w => w.url().includes(ID)));
  await background();
  return {
    context, background,
    /** Ends the extension's background script, as Chrome does after a while without work. */
    async stopBackground() {
      const page = await context.newPage(), versions = new Map();
      await page.goto(`chrome-extension://${ID}/icons/16.png`);
      const session = await context.newCDPSession(page), own = () => [...versions.values()].find(v => v.scriptURL.includes(ID));
      session.on('ServiceWorker.workerVersionUpdated', event => event.versions.forEach(v => versions.set(v.versionId, v)));
      await session.send('ServiceWorker.enable');
      await session.send('ServiceWorker.stopWorker', { versionId: (await until('the background script', own)).versionId });
      await until('the end of the background script', () => own().runningStatus === 'stopped');
      await page.close();
    },
    async close() { await Promise.race([connection.close(), sleep(3000)]); browser.kill(); }, // Edge never says goodbye
  };
}

/** The app, or `xdm serve`, which is the app without its windows. `folder` is where its downloads go. */
async function startApp({ bin, env, folder }) {
  const home = env.XDM_HOME, start = Date.now();
  fs.writeFileSync(path.join(home, 'settings.json'), JSON.stringify({ folder: `file://${folder}/`, updatesYTDLP: false }));
  const app = process.env.XDM_APP ? spawn(process.env.XDM_APP, ['--background'], { env, stdio: 'inherit' }) : spawn(path.join(bin, 'xdm'), ['serve'], { env, stdio: 'inherit' });
  await until('the app', () => ask(home, { type: 'hello' }).then(r => r.ok, () => false), 30_000);
  if (process.env.XDM_APP) console.log(`(the app was ready after ${Date.now() - start} ms)`);
  return app;
}

/** Asks the app something, without the browser. */
const ask = (home, request) => new Promise((resolve, reject) => {
  const socket = require('net').connect(path.join(home, 'xdm.sock')), body = Buffer.from(JSON.stringify(request)), head = Buffer.alloc(4);
  let got = Buffer.alloc(0);
  head.writeUInt32LE(body.length);
  socket.on('error', reject).on('data', data => {
    got = Buffer.concat([got, data]);
    if (got.length >= 4 && got.length >= 4 + got.readUInt32LE()) { socket.end(); resolve(JSON.parse(got.subarray(4))); }
  });
  socket.write(Buffer.concat([head, body]));
});

// The button lives in a closed shadow tree, which only the debugger can look into

async function inspect(page) {
  page.cdp ??= await page.context().newCDPSession(page);
  const { root } = await page.cdp.send('DOM.getDocument', { depth: -1, pierce: true });
  const all = (node, test, found = []) => {
    if (test(node)) found.push(node);
    for (const child of [...node.children ?? [], ...node.shadowRoots ?? [], ...node.contentDocument ? [node.contentDocument] : []]) all(child, test, found);
    return found;
  };
  const text = node => node.nodeType === 3 ? node.nodeValue : (node.children ?? []).map(text).filter(Boolean).join(' ');
  const className = node => { const i = node.attributes?.indexOf('class') ?? -1; return i < 0 ? '' : node.attributes[i + 1]; };
  return all(root, n => n.localName === 'xdm-button').flatMap(host => all(host, n => n.nodeType === 1 && n !== host)).map(n => ({ id: n.nodeId, class: className(n), text: text(n) }));
}
async function middle(page, element) {
  const box = await page.cdp.send('DOM.getBoxModel', { nodeId: element.id }).catch(() => null);
  if (!box || !box.model.width) return null;
  const [x1, y1, , , x2, y2] = box.model.border;
  return { x: (x1 + x2) / 2, y: (y1 + y2) / 2, left: x1, top: y1, right: x2, bottom: y2 };
}
/** Waits until something with this class and text can be seen, and says where. */
const find = (page, className, text = '', ms) => until(`${className} "${text}"`, async () => {
  for (const e of await inspect(page).catch(() => [])) {
    if (!e.class.split(' ').includes(className) || !e.text.includes(text)) continue;
    const place = await middle(page, e);
    if (place) return { ...e, ...place };
  }
}, ms);
const rows = async page => (await inspect(page)).filter(e => e.class.split(' ').includes('row')).map(e => e.text);
const click = async (page, place) => {
  await page.mouse.move(place.x, place.y);
  if (/row/.test(place.class)) await sleep(400); // nobody reads a list any faster
  await page.mouse.click(place.x, place.y);
};
async function openMenu(page, selector = 'video') {
  await page.locator(selector).first().scrollIntoViewIfNeeded();
  const box = await page.locator(selector).first().boundingBox();
  await page.mouse.move(box.x + box.width / 3, box.y + box.height / 2);
  await page.mouse.move(box.x + box.width / 2, box.y + box.height / 2, { steps: 4 });
  await sleep(150);
  await page.mouse.move(box.x + box.width / 2 + 5, box.y + box.height / 2);
  const pill = await find(page, 'pill');
  assert.ok(pill.left >= box.x && pill.right <= box.x + box.width + 1 && pill.top >= box.y - 1 && pill.top < box.y + 60, 'the button sits in the corner of the video');
  await click(page, pill);
}
module.exports = { root, ID, sleep, until, launch, startApp, ask, inspect, middle, find, rows, click, openMenu };
