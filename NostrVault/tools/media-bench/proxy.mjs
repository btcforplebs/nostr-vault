// Counting CONNECT proxy for the Android emulator (-http-proxy 127.0.0.1:PORT).
// Logs one JSONL line per tunnel open/close plus 100 ms download buckets, with the
// TLS SNI read from the client's first packet, so bytes can be split by host.
// Usage: node proxy.mjs <port> <log.jsonl>
import net from 'node:net';
import fs from 'node:fs';
const port = +process.argv[2] || 8877;
const out = fs.createWriteStream(process.argv[3] || 'proxy.jsonl', { flags: 'a' });
const log = o => out.write(JSON.stringify(o) + '\n');
let nextId = 1;
function sni(buf) {
  try {
    if (buf[0] !== 0x16) return null;
    let p = 5 + 4 + 2 + 32; // record hdr, hs hdr, version, random
    p += 1 + buf[p];                        // session id
    p += 2 + buf.readUInt16BE(p);           // cipher suites
    p += 1 + buf[p];                        // compression
    const end = p + 2 + buf.readUInt16BE(p); p += 2;
    while (p + 4 <= end) {
      const type = buf.readUInt16BE(p), len = buf.readUInt16BE(p + 2); p += 4;
      if (type === 0) { const n = buf.readUInt16BE(p + 3); return buf.slice(p + 5, p + 5 + n).toString(); }
      p += len;
    }
  } catch {}
  return null;
}
net.createServer(c => {
  c.once('data', head => {
    const m = /^CONNECT ([^ :]+):(\d+)/.exec(head.toString('latin1'));
    if (!m) { c.destroy(); return; }
    const id = nextId++, dst = m[1], dport = +m[2];
    const s = net.connect(dport, dst, () => {
      c.write('HTTP/1.1 200 Connection established\r\n\r\n');
      let up = 0, down = 0, host = null, bucket = 0, bt = 0;
      const flush = () => { if (bucket) { log({ t: bt, id, ev: 'down', n: bucket }); bucket = 0; } };
      c.on('data', d => {
        if (host === null) { host = sni(d) || `${dst}:${dport}`; log({ t: Date.now(), id, ev: 'open', host, dst, dport }); }
        up += d.length; s.write(d);
      });
      s.on('data', d => {
        const now = Date.now();
        if (bucket && now - bt >= 100) flush();
        if (!bucket) bt = now;
        bucket += d.length; down += d.length; c.write(d);
      });
      let closed = false; const done = () => { if (closed) return; closed = true; flush(); log({ t: Date.now(), id, ev: 'close', host: host || `${dst}:${dport}`, up, down }); s.destroy(); c.destroy(); };
      s.on('close', done); c.on('close', done); s.on('error', () => {}); c.on('error', () => {});
    });
    s.on('error', () => c.destroy());
  });
  c.on('error', () => {});
}).listen(port, '127.0.0.1', () => console.log('proxy on', port));
