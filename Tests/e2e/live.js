// The same steps on real pages, with the real yt-dlp. Needs a connection to the sites.
//
//   XDM_YTDLP=… node Tests/e2e/live.js <name> <address> <label of the quality to pick> [selector of the video or photo]
//
// With REST=1 the pointer rests on the video first, until the button names the best quality. TOOL=yt-dlp opens that tab of the menu.
const fs = require('fs'), path = require('path'), os = require('os');
const { root, sleep, until, launch, startApp, ask, find, rows, click, openMenu } = require('./browser.js');

const [name, address, label, selector = 'video'] = process.argv.slice(2);
const bin = path.resolve(process.env.XDM_BIN ?? path.join(root, '.build/debug'));
const work = fs.mkdtempSync(path.join(os.tmpdir(), 'xdm-live-')), out = path.resolve(process.env.OUT ?? work, name), shots = process.env.SHOTS;
const home = process.env.XDM_HOME ?? path.join(work, 'home');
let step = 'start', browser, app, page;

async function main() {
  for (const folder of [home, out]) fs.mkdirSync(folder, { recursive: true });
  const env = { ...process.env, XDM_HOME: home, XDM_FFMPEG: process.env.XDM_FFMPEG ?? path.join(root, 'vendor/ffmpeg/ffmpeg') };
  app = await startApp({ bin, env, folder: out });
  browser = await launch({ profile: path.join(work, 'profile'), bin, env, args: process.env.HTTPS_PROXY ? [`--proxy-server=${process.env.HTTPS_PROXY}`] : [] });
  page = await browser.context.newPage();
  step = 'open the page';
  await page.goto(address, { waitUntil: 'domcontentloaded', timeout: 40_000 });
  step = 'wait for a video';
  await until('a video', () => page.evaluate(selector => {
    const v = [...document.querySelectorAll(selector)].find(v => v.getBoundingClientRect().width >= 200); // Facebook's is empty until you sign in
    if (v) { v.muted = true; v.play?.().catch(() => {}); v.setAttribute('data-test', 'here'); }
    return !!v;
  }, selector).catch(() => false), 25_000);
  await sleep(2500);
  if (process.env.REST) {
    step = 'rest on the video';
    const video = page.locator('[data-test=here]'), before = Date.now();
    await video.scrollIntoViewIfNeeded();
    const box = await video.boundingBox();
    await page.mouse.move(box.x + box.width / 2, box.y + box.height / 2, { steps: 4 });
    let moves = 0; // a pointer that does not move lets the button disappear
    const { text } = await until('a named quality', async () => {
      await page.mouse.move(box.x + box.width / 2 + ++moves % 5, box.y + box.height / 2);
      return find(page, 'pill', '·', 400).catch(() => null);
    }, 45_000);
    console.log(`${name}: the button says "${text}" after ${Date.now() - before} ms`);
    if (shots) await page.screenshot({ path: path.join(shots, `live-${name}-button.png`) });
  }
  step = 'find the button';
  await openMenu(page, '[data-test=here]');
  step = 'wait for the list';
  let start = Date.now();
  if (process.env.TOOL) { await click(page, await find(page, 'tab', process.env.TOOL)); start = Date.now(); }
  await find(page, 'title', '', 45_000);
  const listed = Date.now() - start, row = await find(page, 'row', label, 2000).catch(() => null);
  console.log(`${name}: list after ${listed} ms\n  ${(await rows(page)).join('\n  ')}`);
  if (shots) await page.screenshot({ path: path.join(shots, `live-${name}.png`) });
  if (!row) throw new Error(`no quality called ${label}`);
  step = 'download';
  await click(page, row);
  await find(page, 'row', 'Added to XDM');
  const item = await until('the download', async () => {
    const item = (await ask(home, { type: 'status' })).status.recent[0];
    return ['completed', 'failed'].includes(item?.state) && item;
  }, 60_000);
  console.log(`  -> ${JSON.stringify(item)} after ${Date.now() - start} ms`);
  if (item.state !== 'completed') throw new Error('the download failed');
}

main().then(() => 0, async error => {
  console.log(`${name}: FAILED at "${step}": ${String(error.message).split('\n')[0]}`);
  if (page) console.log(`  page: ${page.url()} "${await page.title().catch(() => '')}"  note: ${(await require('./browser.js').inspect(page).catch(() => [])).filter(e => /note/.test(e.class)).map(e => e.text)}`);
  if (shots && page) await page.screenshot({ path: path.join(shots, `live-${name}-failed.png`) }).catch(() => {});
  return 1;
}).then(async code => {
  await browser?.close().catch(() => {});
  app?.kill();
  await sleep(300);
  fs.rmSync(work, { recursive: true, force: true, maxRetries: 3 });
  process.exit(code);
});
