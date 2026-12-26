// An HTTP/2 server on which every connection gets 5 MB/s, and which counts the connections.
const http2 = require('http2'), fs = require('fs');
const folder = process.argv[2], total = 40_000_000, rate = 5_000_000, chunk = Buffer.alloc(50_000, 'xdm.');
let connections = 0, protocols = new Set(), requests = 0;
const server = http2.createSecureServer({ key: fs.readFileSync(folder + '/k.pem'), cert: fs.readFileSync(folder + '/c.pem'), allowHTTP1: true });
server.on('secureConnection', () => connections++).on('sessionError', () => {});
const next = new WeakMap(); // when a connection may send again
server.on('request', (req, res) => {
  if (req.url === '/count') { res.end(`${connections - 1} connections, ${requests} requests, ${[...protocols]}\n`); connections = requests = 0; protocols.clear(); return; }
  requests++; protocols.add('HTTP/' + req.httpVersion);
  const m = /bytes=(\d+)-(\d*)/.exec(req.headers.range ?? ''), from = m ? +m[1] : 0, to = m && m[2] ? Math.min(+m[2], total - 1) : total - 1;
  res.writeHead(m ? 206 : 200, { 'content-type': 'application/octet-stream', 'accept-ranges': 'bytes', etag: '"1"', 'content-length': to - from + 1, ...m ? { 'content-range': `bytes ${from}-${to}/${total}` } : {} });
  let left = to - from + 1;
  const socket = req.stream?.session?.socket ?? req.socket;
  const step = () => {
    if (res.destroyed || res.stream?.destroyed || !left) return left || res.end();
    const n = Math.min(left, chunk.length), at = Math.max(Date.now(), next.get(socket) ?? 0);
    next.set(socket, at + n / rate * 1000);
    setTimeout(() => { if (res.destroyed || res.stream?.destroyed) return; left -= n; res.write(chunk.subarray(0, n)) ? step() : res.once('drain', step); }, at - Date.now());
  };
  step();
});
server.on('stream', s => s.on('error', () => {}));
server.listen(8443);
