// Drives a real browser with the extension, xdm-host and the download engine, the way a person would:
// move the pointer onto a video, click the button, pick a quality, and look at the file that arrives.
//
//   node Tests/e2e/run.js [name of a test, or a part such as 1/3]
//
// XDM_BIN        folder with the built `xdm` and `xdm-host` (default .build/debug)
// XDM_BROWSER    path of any Chrome or Chromium (default: Playwright's own)
// XDM_APP        program inside a built XDM.app, to test with that instead of `xdm serve`
// SHOTS          folder for screenshots
const http = require('http'), fs = require('fs'), path = require('path'), os = require('os');
const { execFileSync } = require('child_process');
const assert = require('assert/strict');
const { root, ID, sleep, until, launch, startApp, ask: askApp, inspect, middle, find, rows, click, openMenu } = require('./browser.js');

const media = path.join(root, 'Tests/XDMCoreTests/Fixtures/media');
const bin = path.resolve(process.env.XDM_BIN ?? path.join(root, '.build/debug'));
const work = fs.mkdtempSync(path.join(os.tmpdir(), 'xdm-e2e-')), home = process.env.XDM_HOME ?? path.join(work, 'home');
const downloads = path.join(work, 'downloads'), profile = path.join(work, 'profile'), shots = process.env.SHOTS;
const ffmpeg = process.env.XDM_FFMPEG ?? path.join(root, 'vendor/ffmpeg/ffmpeg');
const ask = request => askApp(home, request);

// A web site with the kinds of pages people meet

const big = Buffer.alloc(3_000_000, 'xdm '), used = new Set(), seen = [];
let base = '';
const page = (title, body, script = '') => `<!doctype html><title>(3) ${title}</title><body style="margin:0;background:#556">
  <div style="height:40px"></div>${body}<script>${script}</script>`;
const video = (attributes = '') => `<video ${attributes} width="640" height="360" style="display:block;background:#000" muted></video>`;
const fromMemory = `fetch('/media/clip.mp4').then(r => r.blob()).then(b => { document.querySelector('video').src = URL.createObjectURL(b); });`;
const variants = [[1920, 1080, 5e6], [1280, 720, 2.5e6], [640, 360, 8e5]];
const master = prefix => ['#EXTM3U', `#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="a",NAME="a",DEFAULT=YES,URI="${prefix}sound/index.m3u8"`,
  ...variants.flatMap(([w, h, b]) => [`#EXT-X-STREAM-INF:BANDWIDTH=${b},RESOLUTION=${w}x${h},CODECS="avc1.4d400b,mp4a.40.2",AUDIO="a"`, `${prefix}picture/index.m3u8?${h}`]), ''].join('\n');

const routes = {
  '/hls': () => page('A lesson', video(), `${fromMemory} fetch('/media/fmp4/all.m3u8').then(r => r.text()); fetch('/media/fmp4/picture/index.m3u8?720').then(r => r.text());`),
  '/hidden': () => page('Hidden', video(), `${fromMemory} const x = new XMLHttpRequest(); x.open('GET', '/api/play?id=1'); x.responseType = 'arraybuffer'; x.send();`),
  '/foreign': () => page('Foreign', video(), `${fromMemory} fetch(location.origin.replace('127.0.0.1', 'localhost') + '/api/foreign').then(r => r.text());`),
  '/built': () => page('Built', video(), `${fromMemory} URL.createObjectURL(new Blob([${JSON.stringify(master('/media/fmp4/'))}]));`),
  // The page is told where the playlist is, by a script that calls it, among other videos, and never loads it itself.
  '/told': () => page('Told', video(), `${fromMemory} window.answered = () => {}; document.head.append(Object.assign(document.createElement('script'), { src: '/api/info?otype=json&callback=answered' }));`),
  '/spelled': () => page('Spelled', video(), `${fromMemory} fetch('/api/spelled').then(r => r.json());`),
  '/json': () => page('Json', video(), `${fromMemory} fetch('/api/info').then(r => r.json());`),
  '/direct': () => page('Direct', video('src="/media/clip.mp4" controls')),
  '/one': () => page('One of several', video('src="/media/video.mp4" controls')),
  '/other': () => page('Other', video('src="/media/clip.mp4"')),
  '/sizes': () => page('Sizes', video().replace('></video>', '><source src="/media/clip.webm" label="480p"><source src="/media/clip.mp4" size="720"><source src="/media/video.mp4" title="Full HD 1080p"></video>')),
  '/strict': () => page('Strict', video('src="/media/clip.mp4"')),
  '/frame': () => page('Frame', '<iframe src="/direct" width="700" height="420" style="border:0"></iframe>'),
  '/written': () => page('Written', `<iframe srcdoc='${video('src="/media/clip.mp4"')}' width="700" height="420" style="border:0"></iframe>`),
  '/nothing': () => page('Nothing', '<p>Text</p>'),
  '/files': () => page('Files', '<a id="ok" href="/get/big.zip">a</a> <a id="once" href="/once/big.zip">b</a> <a id="small" href="/get/small.zip">c</a>'),
};
const server = http.createServer((req, res) => {
  const { pathname } = new URL(req.url, 'http://x');
  seen.push({ path: pathname, headers: req.headers });
  const send = (body, type, more = {}) => {
    body = Buffer.from(body);
    more['Access-Control-Allow-Origin'] = '*';
    const range = /bytes=(\d+)-(\d*)/.exec(req.headers.range ?? '');
    if (range && +range[1] < body.length) {
      const end = Math.min(range[2] ? +range[2] : body.length - 1, body.length - 1);
      res.writeHead(206, { 'Content-Type': type, 'Content-Range': `bytes ${range[1]}-${end}/${body.length}`, 'Content-Length': end - range[1] + 1, ...more });
      return res.end(body.subarray(+range[1], end + 1));
    }
    res.writeHead(200, { 'Content-Type': type, 'Content-Length': body.length, 'Accept-Ranges': 'bytes', ...more });
    res.end(body);
  };
  if (pathname === '/strict') return send(routes[pathname](), 'text/html', { 'Content-Security-Policy': "default-src 'self'; style-src 'none'; require-trusted-types-for 'script'" });
  if (routes[pathname]) return send(routes[pathname](), 'text/html', { 'Set-Cookie': 'session=from-browser; Path=/' });
  if (pathname === '/media/fmp4/all.m3u8') return send(master(''), 'application/vnd.apple.mpegurl');
  if (pathname === '/api/play') { // works once, and says nothing about what it is
    if (used.has(pathname)) { res.writeHead(403); return res.end(); }
    used.add(pathname);
    return send(master('/media/fmp4/'), 'text/plain');
  }
  if (pathname === '/api/spelled') return send(JSON.stringify({ data: { list: master(''), hosts: [{ url: `${base}/media/fmp4/` }] } }), 'application/json');
  if (pathname === '/api/info') {
    const info = JSON.stringify({ other: { hls: `${base}/media/long.m3u8` }, subtitles: [{ url: `${base}/media/fmp4/en.vtt.m3u8` }],
      servers: ['fmp4', 'mirror'].map(name => ({ url: `${base}/media/${name}/`, hls: { name: 'all.m3u8', path: 'all.m3u8?ver=4' } })), text: master('') });
    // Written out, too: that has to be the same video, and not a second one.
    return req.url.includes('callback=') ? send(`answered(${info})`, 'application/javascript') : send(info, 'application/json');
  }
  if (pathname === '/api/foreign') return send(master('/media/fmp4/'), 'text/plain');
  if (pathname === '/get/big.zip') return send(big, 'application/zip', { 'Content-Disposition': 'attachment; filename="big file.zip"' });
  if (pathname === '/get/small.zip') return send(big.subarray(0, 5000), 'application/zip', { 'Content-Disposition': 'attachment' });
  if (pathname === '/once/big.zip') {
    if (used.has(pathname)) return send('<html>This link was already used', 'text/html');
    used.add(pathname);
    return send(big, 'application/zip', { 'Content-Disposition': 'attachment; filename="once.zip"' });
  }
  const file = path.join(media, path.normalize(pathname).replace('/media/', '/'));
  const type = { '.mp4': 'video/mp4', '.webm': 'video/webm', '.m4a': 'audio/mp4', '.m3u8': 'application/vnd.apple.mpegurl', '.m4s': 'video/iso.segment', '.ts': 'video/mp2t' }[path.extname(file)];
  if (type && fs.existsSync(file)) return send(fs.readFileSync(file), type);
  res.writeHead(404);
  res.end();
});

// What yt-dlp would say about a page of a video site

/** gallery-dl finds the same two files everywhere. */
function fakeGallery() {
  const file = path.join(work, 'gallery-dl');
  fs.writeFileSync(file, `#!/bin/sh
for a in "$@"; do last="$a"; done
echo "$last" >> '${work}/galleries'
case "$*" in
*--resolve-json*) echo '[2, {"title": "Pictures"}]'; for n in 1 2; do echo '[3, "${base}/media/clip.mp4", {"filename": "one '$n'", "extension": "mp4", "filesize": 5000}]'; done;;
*) while [ "$1" != -d ]; do shift; done; for n in 1 2; do echo x > "$2/$n.jpg"; echo "$2/$n.jpg"; done;;
esac
`, { mode: 0o755 });
  return file;
}
const galleries = () => fs.existsSync(path.join(work, 'galleries')) ? fs.readFileSync(path.join(work, 'galleries'), 'utf8').trim().split('\n') : [];
const photo = (width = 640, height = 400) => `<img alt="" width="${width}" height="${height}" style="display:block" src="data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' width='64' height='40'%3E%3Crect width='64' height='40' fill='teal'/%3E%3C/svg%3E">`;

function fakeYTDLP() {
  const file = path.join(work, 'yt-dlp');
  fs.writeFileSync(file, `#!/bin/sh
for a in "$@"; do last="$a"; done
echo "$last" >> '${work}/looked-up'
previous=; before=
for a in "$@"; do [ "$before" = --print-to-file ] && echo '{}' > "$a"; before="$previous"; previous="$a"; done
case "$last" in *QUICK*) for i in 1 2 3 4 5 6 7 8 9; do [ -e '${work}/chosen' ] || sleep 1; done;; esac
case "$last" in *broken*) echo 'ERROR: [x] 1: Unable to extract data' >&2; exit 1;; esac
case "$last" in *private*) echo 'ERROR: [x] 1: This video is private. Sign in to see it' >&2; exit 1;; esac
length=6; case "$last" in */other) length=60;; esac
sed "s|LINK|$last|; s|\\"duration\\":6|\\"duration\\":$length|" '${work}/answer.json'
`, { mode: 0o755 });
  const f = (id, w, h, more) => ({ format_id: id, ext: 'mp4', protocol: 'https', url: `${base}/media/video.mp4`, vcodec: 'avc1.640028', acodec: 'none', width: w, height: h, filesize: 12_300_000 * h / 720, fps: 30, ...more });
  const info = { title: 'Video of the page', webpage_url: 'LINK', duration: 6 };
  fs.writeFileSync(path.join(work, 'answer.json'), 'XDM\x01' + JSON.stringify({ // the line that XDM asks for, see YTDLP.swift
    info, about: null, picture: null,
    formats: [{ ...f('140', null, null), ext: 'm4a', url: `${base}/media/audio.m4a`, vcodec: 'none', acodec: 'mp4a.40.2', tbr: 128, filesize: 1_234_000 },
      f('134', 640, 360), f('136', 1280, 720), f('299', 1920, 1080, { fps: 60 }), f('303', 1920, 1080, { fps: 60, vcodec: 'vp9', ext: 'webm' })],
  }) + '\n');
  return file;
}
const lookedUp = () => fs.existsSync(path.join(work, 'looked-up')) ? fs.readFileSync(path.join(work, 'looked-up'), 'utf8').trim().split('\n') : [];

const shot = (page, name) => shots && page.screenshot({ path: path.join(shots, name + '.png') });

const arrived = name => until(`file ${name}`, () => { const f = path.join(downloads, name); return fs.existsSync(f) && f; }, 8000);
function probe(file) {
  let log = '';
  try { execFileSync(ffmpeg, ['-hide_banner', '-nostdin', '-i', file], { stdio: 'pipe' }); } catch (e) { log = String(e.stderr); }
  return log;
}

const tests = {
  async 'stream with several qualities'(open) {
    const p = await open('/hls');
    await openMenu(p);
    await find(p, 'row', '1080p');
    assert.deepEqual((await rows(p)).map(r => r.split(' ')[0]), ['1080p', '720p', '360p', 'M4A', 'MP3', '4'], 'the single version is not listed again');
    await find(p, 'title', 'A lesson');
    await shot(p, 'menu-stream');
    await click(p, await find(p, 'row', '720p'));
    await find(p, 'row', 'Added to XDM');
    const file = await arrived('A lesson.mp4'), log = probe(file);
    assert.match(log, /Video: h264/);
    assert.match(log, /Audio: aac/);
    await until('the menu closes', async () => !(await inspect(p)).some(e => e.class === 'panel'));
    const request = seen.findLast(r => r.path.endsWith('/picture/1.m4s'));
    assert.equal(request.headers.referer, p.url()); // requests look like the page made them
    assert.equal(request.headers.cookie, 'session=from-browser');
  },
  async 'playlist that is hidden and works once'(open) {
    const p = await open('/hidden');
    await openMenu(p);
    await click(p, await find(p, 'row', '360p'));
    await find(p, 'row', 'Added to XDM');
    await arrived('Hidden.mp4');
    const request = seen.findLast(r => r.path.endsWith('/picture/1.m4s'));
    assert.deepEqual([request.headers.referer, request.headers.cookie], [p.url(), 'session=from-browser'], 'also without having seen what the page sent');
  },
  async 'cookies of other sites stay out of it'(open) {
    await context.addCookies([['kept', 'Lax'], ['shared', 'None']].map(([name, sameSite]) => ({ name, value: '1', domain: 'localhost', path: '/', sameSite, secure: sameSite === 'None' })));
    const p = await open('/foreign');
    await openMenu(p);
    await click(p, await find(p, 'row', '360p'));
    await arrived('Foreign.mp4');
    const { headers } = seen.findLast(r => r.path.endsWith('/picture/1.m4s'));
    assert.match(headers.host, /^localhost/);
    assert.ok(!/kept/.test(headers.cookie ?? ''), headers.cookie);
  },
  async 'same site or not'() {
    const cases = [['https://www.a.com/x', 'https://cdn.a.com', true], ['https://a.com', 'https://b.com', false], ['https://a.co.uk', 'https://b.co.uk', false],
      ['https://x.a.co.uk', 'https://a.co.uk', true], ['http://10.0.0.1', 'http://127.0.0.1', false], ['http://localhost:1', 'http://localhost:2', true], ['about:blank', 'https://a.com', false]];
    const { isSameSite } = await import('data:text/javascript,' + encodeURIComponent(fs.readFileSync(path.join(root, 'Extension/app.js'), 'utf8')));
    for (const [a, b, expected] of cases) assert.equal(isSameSite(a, b), expected, `${a} ${b}`);
  },
  async 'playlist put together by the page'(open) {
    const p = await open('/built');
    await openMenu(p);
    await click(p, await find(p, 'row', 'MP3'));
    await arrived('Built.mp3');
  },
  async 'playlist named in an answer of the site'(open) {
    for (const [address, name] of [['/told', 'Told'], ['/json', 'Json'], ['/spelled', 'Spelled']]) {
      const p = await open(address);
      await openMenu(p);
      await find(p, 'row', '1080p');
      assert.deepEqual((await rows(p)).map(r => r.split(' ')[0]), ['1080p', '720p', '360p', 'M4A', 'MP3', '4'], 'only the video that plays, and once');
      await click(p, await find(p, 'row', '360p'));
      await arrived(`${name}.mp4`);
      assert.ok(!seen.some(r => /mirror|vtt/.test(r.path)));
    }
  },
  async 'plain video file'(open) {
    const p = await open('/direct');
    await openMenu(p);
    const row = await find(p, 'row', '90p MP4');
    assert.match(row.text, /KB/);
    await click(p, row);
    await find(p, 'row', 'Added to XDM');
    const file = await arrived('Direct.mp4');
    assert.deepEqual(fs.readFileSync(file), fs.readFileSync(path.join(media, 'clip.mp4')));
  },
  async 'one video in several files'(open) {
    const p = await open('/sizes');
    await openMenu(p);
    await find(p, 'row', '1080p');
    const list = await rows(p), titles = (await inspect(p)).filter(e => e.class === 'title');
    assert.deepEqual(list.map(r => r.replace(/ [\d.]+ KB/, '')), ['1080p MP4', '720p MP4', '90p WEBM']); // the one that plays is measured
    assert.equal(titles.length, 1);
    await shot(p, 'menu-files');
    await click(p, await find(p, 'row', '720p'));
    assert.deepEqual(fs.readFileSync(await arrived('Sizes.mp4')), fs.readFileSync(path.join(media, 'clip.mp4')));
  },
  async 'the other qualities of a single file'(open) {
    const p = await open('/one');
    await openMenu(p);
    await find(p, 'row', '360p MP4 · H.264');
    const list = await rows(p);
    assert.match(list[0], /^90p MP4 [\d.]+ KB$/); // what plays comes first, since it is there at once
    assert.deepEqual(list.slice(1, 4).map(r => r.split(' ')[0]), ['1080p60', '720p', '360p']);
    await shot(p, 'menu-more');
    await click(p, await find(p, 'row', '720p'));
    await arrived('Video of the page.mp4');
    // Another video of the same page is not the one that plays.
    const other = await open('/other');
    await openMenu(other);
    await find(other, 'row', '90p MP4');
    await until('the end of the search', async () => { const list = await rows(other); return list.length === 1 && !(await inspect(other)).some(e => e.class === 'spin'); });
  },
  async 'advertisement over the video of a known site'(open) {
    const address = 'https://www.iq.com/play/advertised', ads = 'https://imasdk.googleapis.com';
    const serve = body => r => r.fulfill({ contentType: 'text/html', body: `<!doctype html><body style="margin:0">${body}` });
    await browser.context.route(url => url.origin === ads, serve(video(`src="${base}/media/clip.mp4"`)));
    const p = await open(address, `<iframe src="${ads}/ad.html" width="640" height="360" style="border:0"></iframe>`);
    await sleep(700);
    await p.mouse.move(200, 200);
    await p.mouse.move(230, 220, { steps: 3 });
    await sleep(300);
    await p.mouse.move(235, 222);
    await sleep(300);
    await p.mouse.click(640 - 10 - 56, 10 + 14); // the frame belongs to another site, which `find` cannot look into
    await until('the look at the page', () => lookedUp().at(-1) === address);
    await sleep(500);
    await shot(p, 'menu-ad');
  },
  async 'video below a frame of another site'(open) {
    const ads = 'https://imasdk.googleapis.com';
    await browser.context.route(url => url.origin === ads, r => r.fulfill({ contentType: 'text/html', body: '<!doctype html><p>Advertisement' }));
    const address = 'https://www.iq.com/play/covered', p = await open(address, `${video(`src="${base}/media/clip.mp4"`)}<iframe src="${ads}/ad.html" width="640" height="360" style="border:0;position:absolute;left:0;top:0"></iframe>`);
    await p.mouse.move(800, 500);
    await p.mouse.move(300, 200, { steps: 6 });
    await find(p, 'pill');
    await sleep(1500); // the page does not hear of the pointer any more
    await click(p, await find(p, 'pill'));
    await find(p, 'row', '1080p60');
    assert.equal(lookedUp().at(-1), address);
    await p.mouse.click(800, 500);
    await p.mouse.move(300, 200, { steps: 6 });
    await find(p, 'pill');
    await p.mouse.move(800, 500, { steps: 6 });
    await until('the button hides', async () => !(await middle(p, (await inspect(p)).find(e => e.class === 'pill'))));
  },
  async 'page with strict security rules'(open) {
    const p = await open('/strict');
    await openMenu(p);
    await find(p, 'row', '90p MP4');
    assert.deepEqual(p.errors, []);
  },
  async 'video in an embedded frame'(open) {
    // The second frame has no address of its own, so the page around it counts.
    for (const [address, searched] of [['/frame', '/direct'], ['/written', '/written']]) {
      const p = await open(address);
      await sleep(500);
      await p.mouse.move(200, 200);
      await p.mouse.move(210, 220, { steps: 3 });
      await sleep(150);
      await p.mouse.move(215, 222);
      await click(p, await find(p, 'pill'));
      await find(p, 'row', '90p MP4');
      await click(p, await find(p, 'tab', 'yt-dlp'));
      await find(p, 'row', '1080p');
      assert.ok(lookedUp().includes(base + searched)); // maybe by an earlier test, as answers are kept
      assert.equal(seen.findLast(r => r.path === '/media/clip.mp4' && !r.headers['sec-fetch-mode']).headers.referer, base + searched);
    }
  },
  async 'button goes away and comes back'(open) {
    const p = await open('/direct');
    await openMenu(p);
    await find(p, 'row', '90p MP4');
    await p.mouse.click(900, 500);
    await until('the menu closes', async () => !(await inspect(p)).some(e => e.class === 'panel'));
    await until('the button hides', async () => { const pill = (await inspect(p)).find(e => e.class === 'pill'); return !(await middle(p, pill)); });
    await openMenu(p);
  },
  async 'background script stopped while the menu is open'(open) {
    const p = await open('/direct');
    await openMenu(p);
    await find(p, 'row', '90p MP4');
    await browser.stopBackground();
    await p.bringToFront();
    await click(p, await find(p, 'row', '90p MP4'));
    await until('the list again', async () => /^90p MP4 [\d.]+ KB$/.test((await rows(p))[0]));
    await click(p, await find(p, 'row', '90p MP4'));
    await find(p, 'row', 'Added to XDM');
  },
  async 'YouTube'(open) {
    const p = await open('https://www.youtube.com/watch?v=aqz-KE-bpKQ&t=5s', `
      <ytd-app><div id="movie_player" class="html5-video-player">${video(`src="${base}/media/clip.mp4"`)}<a class="ytp-title-link" href="https://www.youtube.com/watch?v=aqz-KE-bpKQ">t</a></div>
      <a href="/watch?v=OTHERvideo1">next</a></ytd-app>`);
    await openMenu(p);
    await find(p, 'row', '1080p60');
    assert.deepEqual(await rows(p), ['1080p60 MP4 · H.264 + AAC 19.7 MB', '720p MP4 · H.264 + AAC 13.5 MB', '360p MP4 · H.264 + AAC 7.4 MB', 'M4A AAC 1.2 MB', 'MP3 ≈ 143 KB',
      '1 more encoding…', '5 original formats, as the site has them…']);
    await shot(p, 'menu-youtube');
    assert.equal(lookedUp().at(-1), 'https://www.youtube.com/watch?v=aqz-KE-bpKQ');
    await click(p, await find(p, 'row', '1 more encoding'));
    await find(p, 'row', 'VP9');
    await click(p, await find(p, 'row', '5 original formats'));
    const sound = await until('the original sound', async () => (await rows(p)).find(r => r.startsWith('AAC M4A · 128 kbit/s')));
    assert.match(sound, /1.2 MB/);
    await find(p, 'row', 'no sound');
    await shot(p, 'menu-everything');
  },
  async 'photos of a post'(open) {
    // As on Instagram: something that catches clicks lies above the picture, and the link is somewhere else in the post.
    const post = (n, id) => `<article id="p${n}"><header><a href="/someone/">someone</a></header><div style="position:relative;width:640px">${photo()}<div style="position:absolute;inset:0"></div></div>
      <a href="/someone/p/${id}/liked_by/">likes</a><a href="/p/${id}/"><time>1h</time></a></article>`;
    const p = await open('https://www.instagram.com/', post(1, 'AAAAfirst') + post(2, 'BBBBsecond'));
    await openMenu(p, '#p2 img');
    await find(p, 'pill', 'Photos');
    await find(p, 'row', 'All 2 files');
    await shot(p, 'menu-photos');
    assert.deepEqual(galleries().filter(l => l.includes('BBBB')), ['https://www.instagram.com/p/BBBBsecond'], 'asked once, and only after the click');
    assert.ok(!(await inspect(p)).some(e => e.class === 'tab'), 'there is nothing else to choose');
    await click(p, await find(p, 'row', 'one 2'));
    await find(p, 'row', 'Added to XDM');
    assert.deepEqual(fs.readFileSync(await arrived('one 2.mp4')), fs.readFileSync(path.join(media, 'clip.mp4')));
    await until('the menu closes', async () => !(await inspect(p)).some(e => e.class === 'panel'));
    await openMenu(p, '#p1 img');
    await click(p, await find(p, 'row', 'All 2 files'));
    assert.deepEqual(fs.readdirSync(await arrived('Pictures')).sort(), ['1.jpg', '2.jpg']);
    assert.equal(galleries().at(-1), 'https://www.instagram.com/p/AAAAfirst');
  },
  async 'photos only where they can be had'(open) {
    const hasButton = async p => {
      const box = await p.locator('img').boundingBox();
      await p.mouse.move(box.x + 20, box.y + 20);
      await p.mouse.move(box.x + 60, box.y + 60, { steps: 4 });
      await sleep(300);
      return (await inspect(p)).some(e => e.class === 'pill');
    };
    assert.ok(await hasButton(await open('https://danbooru.donmai.us/posts?tags=bonocho', photo())));
    assert.ok(!await hasButton(await open('https://danbooru.donmai.us/posts?tags=bonocho', photo(150, 150))), 'small pictures are left alone');
    assert.ok(!await hasButton(await open('https://shop.example/', photo())), 'gallery-dl does not know this site');
    await background.evaluate(() => chrome.storage.local.set({ photos: false }));
    try { assert.ok(!await hasButton(await open('https://danbooru.donmai.us/posts?tags=bonocho', photo())), 'switched off'); }
    finally { await background.evaluate(() => chrome.storage.local.set({ photos: true })); }
  },
  async 'videos have yt-dlp and nothing else'(open) {
    const p = await open('https://www.instagram.com/reel/Cvideo/', video(`src="${base}/media/clip.mp4"`)), before = galleries().length;
    await openMenu(p);
    await find(p, 'row', '1080p60');
    assert.ok(!(await inspect(p)).some(e => e.class === 'tab'));
    assert.equal(galleries().length, before);
  },
  async 'qualities are there before the click'(open) {
    await background.evaluate(() => chrome.storage.local.set({ ahead: true }));
    try {
      const p = await open('https://www.youtube.com/watch?v=AHEADvideo1', video(`src="${base}/media/clip.mp4"`));
      const box = await p.locator('video').boundingBox();
      await p.mouse.move(box.x + 100, box.y + 100);
      await p.mouse.move(box.x + 140, box.y + 120, { steps: 4 });
      const { left, right } = await find(p, 'pill', 'Download');
      await until('the look-ahead', () => lookedUp().at(-1) === 'https://www.youtube.com/watch?v=AHEADvideo1');
      await sleep(1500);
      const later = await find(p, 'pill');
      assert.deepEqual([later.text.trim(), later.left, later.right], ['Download', left, right], 'the button never changes');
      assert.equal(Math.round(right - left), 112);
      await shot(p, 'button-ready');
      const start = Date.now();
      await openMenu(p);
      await find(p, 'row', '720p');
      console.log(`      the list came ${Date.now() - start} ms after the pointer set out for the button`);
      assert.equal(lookedUp().filter(l => l.includes('AHEADvideo1')).length, 1);
      // The page of a video is enough: no player, no pointer, no click. So is the next one without loading a page.
      const address = id => `https://www.youtube.com/watch?v=${id}`, asked = id => lookedUp().filter(l => l === address(id)).length;
      const opened = await open(address('OPENEDvide1'), video());
      await until('the look at the page', () => asked('OPENEDvide1') === 1);
      await opened.evaluate(() => history.pushState({}, '', '/watch?v=NEXTONEvid1'));
      await until('the look at the next page', () => asked('NEXTONEvid1') === 1);
      await opened.evaluate(src => { document.querySelector('video').src = src; }, `${base}/media/clip.mp4`);
      await sleep(1200);
      await browser.stopBackground();
      await opened.bringToFront();
      const pill = await (async () => { const b = await opened.locator('video').boundingBox(); await opened.mouse.move(b.x + 100, b.y + 100); await opened.mouse.move(b.x + 130, b.y + 110, { steps: 3 }); await sleep(150); await opened.mouse.move(b.x + 135, b.y + 112); return find(opened, 'pill'); })();
      const clicked = Date.now();
      await opened.mouse.click(pill.x, pill.y);
      await find(opened, 'row', '720p');
      const took = Date.now() - clicked;
      console.log(`      the list came ${took} ms after a click`);
      assert.ok(took < 3000, `the list took ${took} ms`); // a slow machine needs a second to start the background script again
      assert.equal(asked('NEXTONEvid1'), 1);
      const start2 = lookedUp().length;
      await open('https://www.youtube.com/', video());
      await sleep(900);
      assert.equal(lookedUp().length, start2, 'a start page is about no video');
      // A video that starts to play is enough; the pointer may still be elsewhere.
      const watch = await open('https://www.youtube.com/watch?v=PLAYSvideo1', video(`muted src="${base}/media/clip.mp4"`));
      await watch.evaluate(() => { document.querySelector('video').play(); });
      await until('the look-ahead', () => lookedUp().at(-1) === 'https://www.youtube.com/watch?v=PLAYSvideo1');
      // On an unknown site only what the page itself loads is looked at.
      const q = await open('/hls'), count = lookedUp().length;
      await sleep(300);
      await q.mouse.move(200, 200);
      await q.mouse.move(240, 220, { steps: 4 });
      await find(q, 'pill');
      await sleep(900);
      assert.equal(lookedUp().length, count);
      await background.evaluate(() => chrome.storage.local.set({ ahead: false }));
      const r = await open('https://www.youtube.com/watch?v=NEVERvideo1', video(`src="${base}/media/clip.mp4"`));
      await r.mouse.move(box.x + 100, box.y + 100);
      await r.mouse.move(box.x + 140, box.y + 120, { steps: 4 });
      await find(r, 'pill');
      await sleep(900);
      assert.equal(lookedUp().length, count, 'not if it is switched off');
    } finally { await background.evaluate(() => chrome.storage.local.set({ ahead: false })); }
  },
  async 'YouTube preview on the home page'(open) {
    const p = await open('https://www.youtube.com/', `<ytd-video-preview><a href="/watch?v=PREVIEWvid1">x</a><div id="inline-preview-player">${video(`src="${base}/media/clip.mp4"`)}</div></ytd-video-preview>`);
    await openMenu(p);
    await find(p, 'row', '1080p60');
    assert.equal(lookedUp().at(-1), 'https://www.youtube.com/watch?v=PREVIEWvid1');
  },
  async 'Instagram feed'(open) {
    const post = (n, id) => `<article><header><a href="/someone/">someone</a></header><div><div id="v${n}">${video(`src="${base}/media/clip.mp4"`)}</div></div>
      <a href="/someone/reel/${id}/liked_by/">likes</a><a href="/someone/reel/${id}/"><time>1h</time></a></article>`;
    const p = await open('https://www.instagram.com/', post(1, 'AAAAfirst') + post(2, 'BBBBsecond'));
    await p.evaluate(() => scrollTo(0, 400));
    await openMenu(p, '#v2 video');
    await find(p, 'row', '1080p60');
    assert.equal(lookedUp().at(-1), 'https://www.instagram.com/reel/BBBBsecond/');
    await shot(p, 'menu-instagram');
  },
  async 'Facebook reel'(open) {
    const p = await open('https://www.facebook.com/reel/1195289147628387', `<div data-video-id="1195289147628387"><div>${video(`src="${base}/media/clip.mp4"`)}</div></div>`);
    await openMenu(p);
    await click(p, await find(p, 'row', '1080p60'));
    assert.equal(lookedUp().at(-1), 'https://www.facebook.com/watch/?v=1195289147628387');
    const log = probe(await arrived('Video of the page.mp4'));
    assert.match(log, /Video: h264/);
    assert.match(log, /Audio: aac/);
  },
  async 'choosing before the list is there'(open) {
    // The background script was asleep and is still busy with its first step, asking for the cookies.
    await background.evaluate(() => {
      const { getAll } = chrome.cookies;
      chrome.cookies.getAll = async query => { chrome.cookies.getAll = getAll; await new Promise(go => { globalThis.wakeUp = go; }); return getAll.call(chrome.cookies, query); };
    });
    const p = await open('https://www.youtube.com/watch?v=QUICKvideo1', video(`src="${base}/media/clip.mp4"`));
    await openMenu(p);
    await click(p, await find(p, 'row', 'MP3'));
    await sleep(300);
    assert.deepEqual(await rows(p), ['Best quality', 'Audio MP3 …'], 'the choice waits');
    await until('the first step', () => background.evaluate(() => globalThis.wakeUp && (wakeUp(), true)));
    await find(p, 'row', 'Added to XDM');
    fs.writeFileSync(path.join(work, 'chosen'), ''); // the list comes only now, however slow this computer is
    await arrived('Video of the page.mp3');
  },
  async 'a choice stays visible when the list arrives'() {
    const p = await context.newPage();
    await p.goto(`chrome-extension://${ID}/popup.html`);
    assert.deepEqual(await p.evaluate(() => {
      const menu = new XDMMenu({ link: 'https://www.youtube.com/watch?v=x' }).view, seen = [];
      const look = () => seen.push([...menu.element.querySelectorAll('.title, .row, .note')].map(e => e.textContent + (e.disabled ? ' (off)' : '')).join(' | '));
      menu.close();
      menu.port = { postMessage() {}, disconnect() {} };
      menu.element.querySelectorAll('.row')[1].click();
      menu.receive({ type: 'found', sources: [{ title: 'Video', rows: [{ label: '1080p' }] }] });
      look();
      menu.receive({ type: 'added', pick: 'mp3' });
      look();
      menu.receive({ type: 'error', pick: 'mp3', message: 'No.' });
      menu.receive({ type: 'found', sources: [{ title: 'Video', rows: [{ label: '1080p' }] }] });
      look();
      return seen;
    }), ['AudioMP3… (off) | Video | 1080p', '✓ Added to XDMMP3 (off) | Video | 1080p', 'No. | Video | 1080p']);
  },
  async 'progress of an installation'() {
    const p = await context.newPage();
    await p.goto(`chrome-extension://${ID}/popup.html`);
    assert.deepEqual(await p.evaluate(async () => {
      const { ask } = await import('./app.js?anew'), heard = [], listeners = {}, sent = [];
      const port = name => ({ addListener: f => { listeners[name] = f; } });
      chrome.runtime.connectNative = () => ({ onMessage: port('message'), onDisconnect: port('end'), postMessage: m => sent.push(m), disconnect() {} });
      const answer = ask('look', { url: 'x' }, 500, p => heard.push(p.fraction)), { id } = sent[0];
      for (const fraction of [0.1, 0.5, 0.9]) { await new Promise(r => setTimeout(r, 300)); listeners.message({ id, ok: true, progress: { name: 'gallery-dl', fraction } }); }
      await new Promise(r => setTimeout(r, 300));
      listeners.message({ id, ok: true, media: 'done' });
      const { media } = await answer, late = await ask('look', {}, 50).catch(error => error.kind);
      const menu = new XDMMenu({ link: 'https://www.youtube.com/watch?v=x' });
      menu.view.receive({ type: 'progress', name: 'gallery-dl', fraction: 0.456 });
      const text = menu.element.querySelector('.note').textContent;
      menu.close();
      return [heard, media, late, sent[0].progress, sent[1].progress, text];
    }), [[0.1, 0.5, 0.9], 'done', 'timeout', true, undefined, 'Installing gallery-dl… 45 %']);
  },
  async 'click in the moment the list arrives'() {
    const p = await context.newPage();
    await p.goto(`chrome-extension://${ID}/popup.html`);
    const picks = (waited, pause) => p.evaluate(([waited, pause]) => {
      const menu = new XDMMenu({ link: 'https://www.youtube.com/watch?v=x' }).view, picked = [];
      menu.close();
      menu.port = { postMessage: message => picked.push(message.pick), disconnect() {} };
      menu.asked -= waited; // instead of waiting, which would take a slow computer longer than planned
      menu.list([{ title: 'Video', rows: [{ label: '1080p' }] }]);
      menu.replaced -= pause;
      menu.element.querySelector('.row').dispatchEvent(new MouseEvent('click', { detail: 1 }));
      return picked;
    }, [waited, pause]);
    assert.deepEqual(await Promise.all([picks(350, 0), picks(350, 450), picks(0, 0)]), [[], [[0, 0]], [[0, 0]]]);
  },
  async 'stream of a site yt-dlp is stuck on'(open) {
    const p = await open('https://www.reddit.com/r/x/comments/broken/', video());
    await p.evaluate(({ base, load }) => {
      new Function(load.replaceAll("'/media", `'${base}/media`))();
      fetch(`${base}/media/fmp4/all.m3u8`).then(r => r.text());
    }, { base, load: fromMemory });
    await sleep(300);
    await openMenu(p);
    await find(p, 'row', '1080p');
    assert.match(lookedUp().at(-1), /broken/);
  },
  /** What yt-dlp asks of PhantomJS for iq.com and pages that set a cookie by script first. In the app `xdm-js` answers. */
  async 'scripts that expect a browser'() {
    const own = path.join(bin, 'phantomjs'), folder = fs.mkdtempSync(path.join(os.tmpdir(), 'phantom-')), file = name => path.join(folder, 'tmp-' + name);
    const program = fs.existsSync(own) ? own : path.join(root, 'Tests/phantom.js');
    const run = (html, code) => {
      fs.writeFileSync(file('html'), html);
      fs.writeFileSync(file('cookies'), '[{"name": "lang", "value": "en", "domain": ".iq.com"}]');
      fs.writeFileSync(file('script'), `var page = require('webpage').create(), fs = require('fs');
        JSON.parse(fs.read("${file('cookies')}", { mode: 'r' })).forEach(function (x) { phantom.addCookie(x); });
        page.settings.userAgent = "Mozilla/5.0 Test";
        page.onLoadStarted = function () { page.evaluate(function () { delete window._phantom; }); };
        var saveAndExit = function () { fs.write("${file('cookies')}", JSON.stringify(phantom.cookies), { mode: 'w' }); phantom.exit(); };
        page.onLoadFinished = function (status) {
          if (page.url === "") page.setContent(fs.read("${file('html')}", { mode: 'r' }), "https://www.iq.com/play/x?y=1");
          else { ${code}; saveAndExit(); }
        };
        page.open("");`);
      return execFileSync(program, ['--ssl-protocol=any', file('script')], { encoding: 'utf8', stdio: 'pipe', timeout: 20_000 }).trim();
    };
    assert.equal(execFileSync(program, ['-v'], { encoding: 'utf8' }).trim(), '2.1.1');
    assert.equal(run('<!DOCTYPE html>', `console.log(page.evaluate(function (n) { return [navigator.userAgent, document.cookie, location.hostname, btoa('ab'), atob('YWI='), n, typeof fs, typeof require, Object.keys(navigator).length].join('|'); }, 7))`),
      'Mozilla/5.0 Test|lang=en|www.iq.com|YWI=|ab|7|undefined|undefined|0');
    run(`<script type="text/javascript">function go() { document.cookie = "KEY=" + 6 * 7 + "; path=/"; document.location.reload(true); }</script><body onload="go()">`, '');
    assert.equal(JSON.parse(fs.readFileSync(file('cookies'), 'utf8')).find(c => c.name === 'KEY').value, '42');
    assert.throws(() => run('', `console.log(page.evaluate(function () { return missing.thing; }))`), /missing/);
    assert.throws(() => run('', `fs.read("/etc/hosts", { mode: 'r' })`.replace('/etc/hosts', fs.existsSync(own) ? '/etc/hosts' : '/nowhere')));
  },
  async 'addresses of videos on many sites'(open) {
    const near = href => `<div><a href="/someone">x</a><div>VIDEO</div><a href="${href}">1h</a></div><div><a href="/other/status/99">y</a></div>`;
    const cases = [
      ['https://www.youtube.com/shorts/abcdefghijk', 'VIDEO', 'https://www.youtube.com/watch?v=abcdefghijk'],
      ['https://www.youtube.com/watch?list=PL1&v=abcdefghij-', 'VIDEO', 'https://www.youtube.com/watch?v=abcdefghij-'],
      ['https://www.youtube-nocookie.com/embed/abcdefghij_?autoplay=1', 'VIDEO', 'https://www.youtube.com/watch?v=abcdefghij_'],
      ['https://www.youtube.com/live/abcdefghijk', 'VIDEO', 'https://www.youtube.com/watch?v=abcdefghijk'],
      ['https://music.youtube.com/watch?v=abcdefghijk', 'VIDEO', 'https://www.youtube.com/watch?v=abcdefghijk'],
      ['https://www.instagram.com/reels/Cabc_1-x/', 'VIDEO', 'https://www.instagram.com/reel/Cabc_1-x/'],
      ['https://www.instagram.com/p/Cabc/?img_index=2', 'VIDEO', 'https://www.instagram.com/p/Cabc/'],
      ['https://www.instagram.com/stories/someone/123/', 'VIDEO', 'https://www.instagram.com/stories/someone/123/'],
      ['https://www.facebook.com/', '<div data-video-id="123"><div>VIDEO</div></div>', 'https://www.facebook.com/watch/?v=123'],
      ['https://www.facebook.com/somepage', near('/somepage/videos/456/'), 'https://www.facebook.com/somepage/videos/456/'],
      ['https://www.facebook.com/share/r/AbC1/', 'VIDEO', 'https://www.facebook.com/share/r/AbC1/'],
      ['https://www.iq.com/play/some-show-episode-1-abc123?lang=en_us', 'VIDEO', 'https://www.iq.com/play/some-show-episode-1-abc123?lang=en_us'],
      ['https://wetv.vip/en/play/abc123/x0012ab-EP1', 'VIDEO', 'https://wetv.vip/en/play/abc123/x0012ab-EP1'],
      ['https://x.com/home', near('/someone/status/42/analytics'), 'https://x.com/someone/status/42'],
      ['https://x.com/someone/status/43/video/1', 'VIDEO', 'https://x.com/someone/status/43/video/1'],
      ['https://www.tiktok.com/foryou', '<div id="xgwrapper-0-7234567"><div>VIDEO</div></div>', 'https://www.tiktok.com/@/video/7234567'],
      ['https://www.tiktok.com/@some.one/video/99', 'VIDEO', 'https://www.tiktok.com/@some.one/video/99'],
      ['https://www.reddit.com/', '<shreddit-post permalink="/r/a/comments/b/c/"><div>VIDEO</div></shreddit-post>', 'https://www.reddit.com/r/a/comments/b/c/'],
      ['https://vimeo.com/76979871', 'VIDEO', 'https://vimeo.com/76979871'],
      ['https://example.com/watch?v=abcdefghijk', 'VIDEO', null],
      ['https://notyoutube.com/watch?v=abcdefghijk', 'VIDEO', null],
    ];
    const p = await open('/nothing');
    await p.addScriptTag({ path: path.join(root, 'Extension/sites.js') }).catch(() => {});
    for (const [here, html, expected] of cases) {
      const got = await p.evaluate(({ here, html }) => {
        document.head.replaceChildren(Object.assign(document.createElement('base'), { href: here }));
        document.body.innerHTML = html.replace('VIDEO', '<video></video>');
        return XDMSites.link(document.querySelector('video'), here);
      }, { here, html });
      assert.equal(got, expected, here);
    }
  },
  async 'addresses of photos on many sites'(open) {
    const own = href => `<a href="${href}">PHOTO</a><a href="/p/other/">other</a>`, near = href => `<div><a href="/someone">x</a><div>PHOTO</div><a href="${href}">1h</a></div>`;
    const cases = [ // what comes out was checked against gallery-dl's own patterns
      ['https://www.instagram.com/someone/', own('/someone/p/Cabc/'), 'https://www.instagram.com/someone/p/Cabc'],
      ['https://www.instagram.com/someone/', '<header>PHOTO</header><a href="/p/A1/">a</a><a href="/p/B2/">b</a>', 'https://www.instagram.com/someone/'],
      ['https://www.instagram.com/p/Cabc/?img_index=2', 'PHOTO', 'https://www.instagram.com/p/Cabc'],
      ['https://www.instagram.com/p/Cabc/', own('/p/Cnext/'), 'https://www.instagram.com/p/Cnext'],
      ['https://www.instagram.com/', 'PHOTO', null],
      ['https://x.com/home', own('/a/status/42/photo/1'), 'https://x.com/a/status/42'],
      ['https://x.com/a/media', 'PHOTO', 'https://x.com/a/media'],
      ['https://www.reddit.com/', near('/r/a/comments/b1/title/'), 'https://www.reddit.com/r/a/comments/b1'],
      ['https://www.facebook.com/someone', own('/photo/?fbid=12&set=a.3'), 'https://www.facebook.com/photo/?fbid=12'],
      ['https://www.facebook.com/photo/?set=a.3&fbid=12', 'PHOTO', 'https://www.facebook.com/photo/?set=a.3&fbid=12'],
      ['https://de.pinterest.com/', own('/pin/77/'), 'https://de.pinterest.com/pin/77'],
      ['https://www.pinterest.co.uk/pin/77/', 'PHOTO', 'https://www.pinterest.co.uk/pin/77'],
      ['https://bsky.app/', near('/profile/a.b/post/3kx'), 'https://bsky.app/profile/a.b/post/3kx'],
      ['https://someone.tumblr.com/', 'PHOTO', 'https://someone.tumblr.com/'],
      ['https://www.deviantart.com/', own('/a/art/Title-123'), 'https://www.deviantart.com/a/art/Title-123'],
      ['https://www.behance.net/gallery/9/a-title?x=1', 'PHOTO', 'https://www.behance.net/gallery/9/a-title'],
      ['https://gelbooru.com/index.php?page=post&s=view&id=3', 'PHOTO', 'https://gelbooru.com/index.php?page=post&s=view&id=3'],
      ['https://notinstagram.com/p/Cabc/', 'PHOTO', null],
      ['https://example.com/', 'PHOTO', null],
    ];
    const p = await open('/nothing');
    for (const name of ['galleries', 'sites']) await p.addScriptTag({ path: path.join(root, `Extension/${name}.js`) });
    for (const [here, html, expected] of cases) {
      assert.equal(await p.evaluate(({ here, html }) => {
        document.head.replaceChildren(Object.assign(document.createElement('base'), { href: here }));
        document.body.innerHTML = html.replace('PHOTO', '<img>');
        return XDMSites.gallery(document.querySelector('img'), here);
      }, { here, html }), expected, here);
    }
  },
  async 'pages do not notice the extension'(open) {
    const p = await open('/hls');
    assert.deepEqual(await p.evaluate(() => [Response.prototype.text, Response.prototype.arrayBuffer, XMLHttpRequest.prototype.open, URL.createObjectURL]
      .map(f => [f.name, f.length, /\[native code\]/.test(Function.prototype.toString.call(f))])), [['text', 0, true], ['arrayBuffer', 0, true], ['open', 2, true], ['createObjectURL', 1, true]]);
    assert.deepEqual(await p.evaluate(() => [...document.documentElement.children].map(e => e.localName)), ['head', 'body']);
  },
  async 'errors are explained'(open) {
    const p = await open('https://www.reddit.com/r/x/comments/private/', video(`src="${base}/media/clip.mp4"`));
    await openMenu(p);
    const note = await find(p, 'error', 'needs a sign-in');
    await shot(p, 'menu-error');
    assert.match(note.text, /Chrome/);
    await find(p, 'row', 'Try again');
  },
  async 'ordinary downloads move to XDM'(open) {
    const p = await open('/files');
    await p.click('#ok');
    const file = await arrived('big file.zip');
    assert.deepEqual(fs.readFileSync(file), big);
    await until('the browser forgets it', async () => (await background.evaluate(() => chrome.downloads.search({}))).length === 0);
  },
  async 'downloads XDM cannot repeat stay in the browser'(open) {
    const p = await open('/files');
    for (const [link, name] of [['#once', 'once.zip'], ['#small', 'small.zip']]) {
      await p.click(link);
      const file = path.join(profile, 'downloads', name);
      await until(name, () => fs.existsSync(file));
      assert.equal(fs.statSync(file).size, link === '#once' ? big.length : 5000);
      assert.ok(!fs.existsSync(path.join(downloads, name)));
    }
  },
  async 'toolbar popup on a page with photos'(open) {
    await open('https://www.instagram.com/someone/', photo());
    const id = await background.evaluate(async () => (await chrome.tabs.query({ url: 'https://www.instagram.com/*' }))[0].id);
    const popup = await context.newPage();
    await popup.setViewportSize({ width: 350, height: 560 });
    await popup.addInitScript(async id => { const { get } = chrome.tabs; chrome.tabs.query = async () => [await get(id)]; }, id);
    await popup.goto(`chrome-extension://${ID}/popup.html`);
    await popup.getByRole('menuitem', { name: 'All 2 files' }).waitFor({ timeout: 8000 }).catch(async () => assert.fail(await popup.locator('body').innerText()));
    assert.equal(galleries().at(-1), 'https://www.instagram.com/someone/');
    assert.deepEqual(await popup.getByRole('tab').allInnerTexts(), ['This page', 'yt-dlp', 'Photos']);
    await shot(popup, 'popup-photos');
    await popup.close();
  },
  async 'toolbar popup'(open) {
    const p = await open('/hls');
    await sleep(500);
    const id = await background.evaluate(async () => (await chrome.tabs.query({ url: 'http://127.0.0.1/hls' }))[0].id);
    const popup = await context.newPage();
    await popup.setViewportSize({ width: 350, height: 520 });
    popup.on('console', m => console.log(`      popup: ${m.text()}`)).on('pageerror', e => console.log(`      popup: ${e}`));
    await popup.addInitScript(async id => { const { get } = chrome.tabs; chrome.tabs.query = async () => [await get(id)]; }, id);
    await popup.goto(`chrome-extension://${ID}/popup.html`);
    await popup.getByRole('menuitem', { name: '1080p' }).waitFor({ timeout: 8000 }).catch(async () => assert.fail(await popup.locator('body').innerText()));
    assert.match(await popup.locator('#status').textContent(), /Ready|running/);
    await shot(popup, 'popup');
    await popup.getByLabel('Show the button on videos').uncheck();
    // The sign-in for this site
    const kept = () => { const file = path.join(home, 'sign-ins.json'); return fs.existsSync(file) ? JSON.parse(fs.readFileSync(file)) : []; };
    await popup.getByLabel('Keep my sign-in for 127.0.0.1 in XDM').check();
    await until('the sign-in', () => kept().length === 1);
    assert.deepEqual([kept()[0].site, kept()[0].isAlways, kept()[0].cookies.map(c => `${c.name}=${c.value}`)], ['127.0.0.1', false, ['session=from-browser']]);
    assert.match(kept()[0].userAgent, /Chrome/);
    if (process.platform !== 'win32') assert.equal(fs.statSync(path.join(home, 'sign-ins.json')).mode & 0o777, 0o600);
    await popup.getByLabel('Use it for every download there').check();
    await until('the other choice', () => kept()[0].isAlways);
    await shot(popup, 'popup-sign-in');
    await popup.getByLabel('Keep my sign-in for 127.0.0.1 in XDM').uncheck();
    await until('nothing is kept', () => kept().length === 0);
    await popup.close();
    await sleep(200);
    await p.mouse.move(100, 100);
    await p.mouse.move(300, 200, { steps: 5 });
    await sleep(400);
    assert.ok(!(await inspect(p)).some(e => e.class === 'pill'), 'switched off');
    await background.evaluate(() => chrome.storage.local.set({ button: true }));
  },
};

let context, browser;
const background = { evaluate: async (...all) => (await browser.background()).evaluate(...all) };
(async () => {
  await new Promise(r => server.listen(0, '127.0.0.1', r));
  base = `http://127.0.0.1:${server.address().port}`;
  for (const folder of [home, downloads]) fs.mkdirSync(folder, { recursive: true });
  if (shots) fs.mkdirSync(shots, { recursive: true });
  const env = { ...process.env, XDM_HOME: home, XDM_YTDLP: fakeYTDLP(), XDM_GALLERYDL: fakeGallery(), XDM_FFMPEG: ffmpeg };
  const app = await startApp({ bin, env, folder: downloads });
  browser = await launch({ profile, bin, env });
  context = browser.context;
  const listen = worker => worker.on('console', m => console.log(`      background: ${m.text()}`));
  listen(await browser.background());
  context.on('serviceworker', listen);
  await background.evaluate(() => chrome.storage.local.set({ ahead: false })); // it has a test of its own
  const open = async (address, html) => {
    const p = await context.newPage();
    p.errors = [];
    p.on('pageerror', e => p.errors.push(String(e)));
    p.on('console', m => m.type() === 'error' && process.env.VERBOSE && console.log(`      page: ${m.text()}`));
    if (html) await p.route(url => url.origin === new URL(address).origin, r => r.fulfill({ contentType: 'text/html', body: `<!doctype html><title>x</title><body style="margin:0;background:#556">${html}` }));
    await p.goto(html ? address : base + address);
    await sleep(300);
    return p;
  };

  let failed = 0;
  const wanted = process.argv[2] ?? '', part = /^(\d+)\/(\d+)$/.exec(wanted);
  for (const [index, [name, test]] of Object.entries(tests).entries()) {
    if (part ? index % part[2] !== part[1] - 1 : !name.includes(wanted)) continue;
    const start = Date.now();
    try {
      await test(open);
      console.log(`ok    ${name} (${Date.now() - start} ms)`);
    } catch (error) {
      failed++;
      console.log(`FAIL  ${name}\n      ${String(error.message).split('\n').slice(0, 14).join('\n      ')}`);
      console.log('      app: ', JSON.stringify(await ask({ type: 'status' }).then(r => r.status.recent, String)), '\n      files:', fs.readdirSync(downloads).join(', '));
      const p = context.pages().at(-1);
      if (p) console.log('      menu:', JSON.stringify((await inspect(p).catch(() => [])).filter(e => /row|note|title/.test(e.class)).map(e => e.text)).slice(0, 600));
    }
    for (const p of context.pages().slice(1)) await p.close();
  }
  await browser.close();
  app.kill();
  await sleep(500);
  server.close();
  fs.rmSync(work, { recursive: true, force: true, maxRetries: 3 });
  console.log(failed ? `${failed} failed` : 'All passed');
  process.exit(failed ? 1 : 0);
})().catch(error => { console.error(error); process.exit(1); });
