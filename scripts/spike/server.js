// h2 server that counts TCP connections, and a plain server that streams as fast as the client reads.
const http2=require('http2'),http=require('http'),fs=require('fs');let conns=0;
const s=http2.createSecureServer({key:fs.readFileSync(process.argv[2]+'/k.pem'),cert:fs.readFileSync(process.argv[2]+'/c.pem'),allowHTTP1:true});
s.on('secureConnection',()=>conns++);const chunk=Buffer.alloc(1e6,7);
s.on('request',(q,r)=>{if(q.url==='/count'){r.end(String(conns));conns=0;return}setTimeout(()=>{r.writeHead(206,{'content-range':'bytes 0-999999/100000000','content-length':1e6});r.end(chunk)},300)});
s.listen(8443);let sent=0;
http.createServer((q,r)=>{if(q.url==='/sent'){r.end(String(Math.round(sent/1e6)));sent=0;return}r.writeHead(200,{'content-length':2e9});const f=()=>{while(!r.destroyed){sent+=65536;if(!r.write(Buffer.alloc(65536)))return r.once('drain',f)}};f()}).listen(8081);
