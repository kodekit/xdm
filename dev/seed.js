// Temporary: a list and a slow server for pictures of the window.
const http = require('http'), fs = require('fs'), path = require('path'), crypto = require('crypto');
const home = process.argv[2], dl = process.argv[3]; fs.mkdirSync(home, { recursive: true }); fs.mkdirSync(dl, { recursive: true });
const files = { 'ubuntu-24.04.3-desktop-amd64.iso': [158e6, 0.35e6], 'Holiday.Film.2026.4K.mkv': [223e6, 0.3e6], 'WebDev_Toolkit.zip': [61e6, 0.12e6] };
http.createServer((q, r) => {
  const name = decodeURIComponent(q.url.slice(1));
  if (name === 'page') { r.setHeader('Content-Type', 'text/html'); return r.end('<a href="/a/manual.pdf">m</a><a href="/a/tool-1.2.dmg">t</a><a href="/a/source.tar.gz">s</a><img src="/a/logo.png"><a href="/a/talk.mp4">v</a>'); }
  const f = files[name]; if (!f) { r.statusCode = 404; return r.end(); }
  const m = /bytes=(\d+)-(\d*)/.exec(q.headers.range || ''), from = m ? +m[1] : 0, to = m && m[2] ? +m[2] : f[0] - 1;
  r.writeHead(m ? 206 : 200, { 'Content-Type': 'application/octet-stream', 'Accept-Ranges': 'bytes', ETag: '"1"', 'Content-Length': to - from + 1, ...(m ? { 'Content-Range': `bytes ${from}-${to}/${f[0]}` } : {}) });
  let at = from; const t = setInterval(() => { const n = Math.min(to + 1 - at, f[1] * (0.7 + Math.random() * 0.6) / 5); if (n <= 0) { clearInterval(t); return r.end(); } r.write(Buffer.alloc(Math.ceil(n))); at += Math.ceil(n); }, 200);
  r.on('close', () => clearInterval(t));
}).listen(8099);
const now = Date.now() / 1000 - 978307200, id = () => crypto.randomUUID().toUpperCase(), night = id();
let n = 0;
const item = (name, state, more = {}) => ({ id: id(), url: 'http://127.0.0.1:8099/' + encodeURIComponent(name), source: { file: {} }, title: name, folder: 'file://' + dl + '/', state, received: 0, isLive: false, added: now - 600 * ++n, context: CONTEXT, ...more });
const CONTEXT = JSON.parse(process.env.CONTEXT || '{"headers":{},"jar":{"cookies":[]}}');
const done = (name, bytes, more = {}) => { fs.writeFileSync(path.join(dl, name), 'x'); return item(name, 'completed', { total: bytes, received: bytes, finished: now - 500 * n, file: 'file://' + path.join(dl, encodeURIComponent(name)), ...more }); };
const media = kind => ({ media: { _0: { kind } } });
const list = [
  ...Object.keys(files).map(f => item(f, 'queued')), item('nightly-backup.tar', 'queued', { queue: night, total: 912e6 }), item('lecture-07.mp4', 'paused', { total: 412e6, received: 171e6 }),
  done('wordpress-6.9.1.zip', 33.9e6), item('file.zip', 'failed', { error: 'The file was not found on the server (404).', errorKind: 'http' }), done('field-recording.flac', 800e3), done('Invoice-2026-11.pdf', 420e3),
  done('Spring - Blender Open Movie.mp4', 110e6, { source: media('video'), tool: 'yt-dlp' }), done('sunset_01.jpg', 2.4e6, { source: media('file'), tool: 'gallery-dl' }), done('Proxmox-VE-9.2.iso', 1.4e9),
];
if (process.env.EMPTY !== '1') fs.writeFileSync(path.join(home, 'downloads.json'), JSON.stringify(list));
const main = '00000000-0000-0000-0000-000000000001';
fs.writeFileSync(path.join(home, 'settings.json'), JSON.stringify({ folder: 'file://' + dl + '/', queues: [{ id: main, name: 'Main queue', maximumActive: 0, schedule: { isOn: true, start: 0, stop: 0, days: [1, 2, 3, 4, 5, 6, 7] } }, { id: night, name: 'Night', maximumActive: 2, schedule: { isOn: true, start: 180, stop: 181, days: [1] } }] }));
