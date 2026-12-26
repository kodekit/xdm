// The app is not running. Does the browser bring it up by itself, without its window, and how long does the first list take?
const http = require('http'), fs = require('fs'), path = require('path'), os = require('os');
const { execSync } = require('child_process');
const { root, ID, sleep, until, launch, ask, find, rows, openMenu } = require('../../Tests/e2e/browser.js');
const home = path.join(os.homedir(), 'Library/Application Support/XDM'), app = process.argv[2];
const say = command => { try { return execSync(command, { timeout: 10_000 }).toString().trim(); } catch (e) { return 'failed: ' + String(e.stderr ?? e).trim().slice(0, 200); } };
(async () => {
  const clip = fs.readFileSync(path.join(root, 'Tests/XDMCoreTests/Fixtures/media/clip.mp4'));
  const server = http.createServer((q, r) => q.url === '/clip.mp4' ? r.writeHead(200, { 'content-type': 'video/mp4', 'content-length': clip.length, 'accept-ranges': 'bytes' }).end(clip)
    : r.writeHead(200, { 'content-type': 'text/html' }).end('<!doctype html><title>Start</title><video src="/clip.mp4" width="640" height="360"></video>'));
  await new Promise(r => server.listen(0, '127.0.0.1', r));
  const env = { ...process.env }; delete env.XDM_HOME;
  const running = () => say("pgrep -f 'XDM.app/Contents/MacOS/XDM' || true");
  console.log('running before:', running() || 'no', '| socket:', fs.existsSync(path.join(home, 'xdm.sock')));
  const profile = fs.mkdtempSync(path.join(os.tmpdir(), 'xdm-start-')), begin = Date.now();
  const browser = await launch({ profile, bin: path.join(app, 'Contents/Helpers'), env });
  await until('the app', () => ask(home, { type: 'hello' }).then(r => r.ok, () => false), 25_000);
  console.log(`installing the extension started the app; it answered ${Date.now() - begin} ms after the browser was launched. Version: ${JSON.stringify(await ask(home, { type: 'hello' }))}`);
  await sleep(1500);
  console.log('windows:', say(`osascript -e 'tell application "System Events" to tell process "XDM" to count windows'`), '| only in the menu bar:', say(`osascript -e 'tell application "System Events" to get background only of process "XDM"'`));
  say("pkill -f 'XDM.app/Contents/MacOS/XDM'"); await until('the end', () => !running());
  const page = await browser.context.newPage();
  await page.goto(`http://127.0.0.1:${server.address().port}/`);
  const click = Date.now();
  await openMenu(page);
  await find(page, 'row', 'MP4', 25_000);
  console.log(`with the app closed again, the list came ${Date.now() - click} ms after the click: ${await rows(page)}`);
  console.log('still the only copy:', running());
  await browser.close(); server.close();
  process.exit(0);
})().catch(e => { console.log('FAILED', e.message); process.exit(1); });
