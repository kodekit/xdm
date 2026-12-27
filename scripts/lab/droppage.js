// An ordinary page that says what it notices of a drag.
require('http').createServer((q, r) => {
  if (q.url !== '/') { console.log(`   page: ${decodeURIComponent(q.url.slice(1))}`); return r.writeHead(204).end(); }
  r.writeHead(200, { 'content-type': 'text/html' }).end(`<!doctype html><title>Drop here</title><body style="font: 40px sans-serif; height: 90vh; background: #cde"><p id="p">waiting</p><script>
    const say = t => { p.textContent = t; fetch('/' + encodeURIComponent(t)); }; let n = 0;
    addEventListener('dragenter', e => { e.preventDefault(); say('the page noticed'); });
    addEventListener('dragover', e => { e.preventDefault(); n++; });
    addEventListener('drop', e => { e.preventDefault(); say('dropped: ' + [...e.dataTransfer.files].map(f => f.name).join(', ')); fetch('/' + n + ' times over it, types ' + [...e.dataTransfer.types].join(' ')); });
  </script>`);
}).listen(8098, '127.0.0.1');
