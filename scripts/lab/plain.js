// Does an ordinary download work in the browser of this machine at all, without XDM?   plain.js [--headless=new]
const { chromium } = require(process.env.PLAYWRIGHT), fs = require('fs'), os = require('os'), path = require('path');
const { spawn, execSync } = require('child_process');
const sleep = ms => new Promise(r => setTimeout(r, ms)), name = process.argv[2] ? 'headless' : 'headed';
(async () => {
  const profile = fs.mkdtempSync(path.join(os.tmpdir(), 'xdm-plain-')), kept = path.join(profile, 'downloads');
  for (const f of ['Default', 'downloads']) fs.mkdirSync(path.join(profile, f));
  fs.writeFileSync(path.join(profile, 'Default/Preferences'), JSON.stringify({ download: { default_directory: kept, prompt_for_download: false } }));
  const browser = spawn(process.env.XDM_BROWSER, [`--user-data-dir=${profile}`, '--remote-debugging-port=0', '--no-first-run', '--no-default-browser-check', '--use-mock-keychain', ...process.argv.slice(2), 'about:blank'], { stdio: ['ignore', 'ignore', 'pipe'] });
  let log = ''; browser.stderr.on('data', d => { log += d; });
  const address = () => /DevTools listening on (ws:\S+)/.exec(log)?.[1];
  for (let i = 0; i < 200 && !address(); i++) await sleep(100);
  const connection = await chromium.connectOverCDP(address());
  await (await connection.newBrowserCDPSession()).send('Browser.setDownloadBehavior', { behavior: 'default' });
  const page = await connection.contexts()[0].newPage();
  await page.goto('http://127.0.0.1:8099/'); await page.click('a'); const start = Date.now();
  while (Date.now() - start < 9000 && !fs.existsSync(path.join(kept, 'big.zip'))) await sleep(50);
  const files = fs.readdirSync(kept).map(f => `${f} ${fs.statSync(path.join(kept, f)).size}`);
  console.log(`${name}: after ${Date.now() - start} ms: ${files.join(', ') || 'nothing'}; pid ${browser.pid}`);
  if (!files.some(f => f.startsWith('big.zip'))) {
    try { execSync(`sudo -n spindump ${browser.pid} 1 10 -file ${process.cwd()}/out/plain-${name}.txt`, { timeout: 30_000, stdio: 'ignore' }); } catch (e) { console.log(String(e).slice(0, 200)); }
    const alive = await Promise.race([page.title(), sleep(3000).then(() => 'no answer')]); console.log(`${name}: the page says: ${alive}`);
  }
  browser.kill('SIGKILL'); process.exit(0);
})().catch(e => { console.log(name, 'FAILED', e.message); process.exit(1); });
