// A page with a video and an ordinary download, for trying the extension by hand.
const http = require('http'), fs = require('fs'), path = require('path'), crypto = require('crypto');
const clip = fs.readFileSync(path.join(__dirname, '../../Tests/XDMCoreTests/Fixtures/media/clip.mp4')), big = crypto.randomBytes(30_000_000);
fs.writeFileSync(path.join(process.argv[2], 'big.sum'), crypto.createHash('sha256').update(big).digest('hex'));
let id = 0;
http.createServer((q, r) => { // the middle of the link is at 100, 447
  const body = { '/clip.mp4': clip, '/big.zip': big }[q.url];
  console.log(q.method, q.url, q.headers.range ?? '', (q.headers['user-agent'] ?? '').slice(0, 30));
  if (!body) return r.writeHead(200, { 'content-type': 'text/html' }).end(`<!doctype html><title>A holiday film</title><body style="font: 20px sans-serif; margin: 30px"><video aria-label="the film" src="/clip.mp4" width="640" height="360" loop muted autoplay></video><a href="/big.zip" style="position: absolute; left: 30px; top: 420px; padding: 10px; font-size: 30px">the archive</a>`);
  const range = /bytes=(\d+)-(\d*)/.exec(q.headers.range ?? ''), a = Number(range?.[1] ?? 0), b = Math.min(Number(range?.[2] || body.length - 1), body.length - 1);
  r.writeHead(range ? 206 : 200, { 'content-type': q.url === '/big.zip' ? 'application/zip' : 'video/mp4', 'content-length': b - a + 1, 'accept-ranges': 'bytes', etag: '"1"', ...range ? { 'content-range': `bytes ${a}-${b}/${body.length}` } : {} });
  r.end(q.method === 'HEAD' ? undefined : body.subarray(a, b + 1));
}).listen(8099, '127.0.0.1');
