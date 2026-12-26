// Signs fixture.json fresh (created_at = now - age) and loads it:
//   profiles, relay lists, follow list, all notes -> stand-in public relay (nak serve) ws://127.0.0.1:10547
//   own notes again                                -> phone relay ws://127.0.0.1:<fwd> (Profile tab reads them)
//   group (create, members, messages)              -> local relay29 ws://127.0.0.1:2929
// The app reaches 10547/2929 through `adb reverse`; its config lists 10547 as its only feed/inbox/dm/blastr relay.
// Usage: node seed.mjs <fixture.json> <phoneRelayFwdPort> [relay29Port] [standInPort]
import fs from 'node:fs'; import WebSocket from 'ws';
import { finalizeEvent } from 'nostr-tools';
const fx = JSON.parse(fs.readFileSync(process.argv[2], 'utf8'));
const fwd = +process.argv[3] || 13355, r29 = +process.argv[4] || 2929, pub = +process.argv[5] || 10547;
const nowArg = process.argv.indexOf('--now');
const now = nowArg > 0 ? +process.argv[nowArg + 1] : Math.floor(Date.now() / 1000); // same --now = same ids across calls
const sk = who => Uint8Array.from(Buffer.from(fx.keys[who].sk, 'hex'));
const pk = who => fx.keys[who].pk;
const imeta = m => ['imeta', `url ${m.url}`, `m ${m.m}`, `size ${m.size}`, ...(m.dim ? [`dim ${m.dim}`] : [])];
const ev = (who, kind, content, tags, at = now) => finalizeEvent({ kind, content, tags, created_at: at }, sk(who));
const noteEv = (n, kind = 1, extra = []) =>
  ev(n.author, kind, [n.text, ...n.media.map(m => m.url)].join('\n'), [...extra, ...n.media.map(imeta)], now - n.ageMin * 60);
async function push(url, events) {
  const ws = new WebSocket(url); await new Promise((ok, no) => { ws.once('open', ok); ws.once('error', no); });
  const pending = new Map(); let ok = 0, bad = [];
  ws.on('message', m => { const x = JSON.parse(m); if (x[0] === 'OK' && pending.has(x[1])) { x[2] ? ok++ : bad.push(x[3]); pending.get(x[1])(); pending.delete(x[1]); } });
  for (const e of events) { await new Promise(res => { pending.set(e.id, res); ws.send(JSON.stringify(['EVENT', e])); setTimeout(res, 4000); }); }
  ws.close(); return { url, sent: events.length, ok, bad: [...new Set(bad)].slice(0, 3) };
}
const prof = fx.profiles.map(p => ev(p.who, 0, JSON.stringify({ name: p.name, display_name: p.name, picture: p.picture, ...(p.banner ? { banner: p.banner } : {}) }), []));
const k3 = ev('B', 3, '', fx.follows.map(f => ['p', pk(f)]));
const own = fx.own.map(n => noteEv(n));
const feed = fx.feed.map(n => noteEv(n));
const g = fx.group, h = ['h', g.id];
const members = [...new Set(fx.groupMsgs.map(m => m.author))];
const gEvents = [
  ev(members[0], 9007, '', [h], now - 5),
  ev(members[0], 9002, '', [h, ['name', g.name], ['public'], ['open']], now - 4),
  ...members.slice(1).map(m => ev(members[0], 9000, '', [h, ['p', pk(m), 'member']], now - 3)),
  ...fx.groupMsgs.map(n => noteEv(n, 9, [h])),
];
const lists = Object.keys(fx.keys).map(who => ev(who, 10002, '', [['r', `ws://127.0.0.1:${pub}`]]));
const only = process.argv.includes('--only-remote') ? 'remote' : process.argv.includes('--only-phone') ? 'phone' : 'all';
const res = [];
if (only !== 'phone') res.push(await push(`ws://127.0.0.1:${pub}`, [...prof, ...lists, k3, ...own, ...feed]));
if (only !== 'remote') res.push(await push(`ws://127.0.0.1:${fwd}`, [prof[0], k3, ...own]));
if (only !== 'phone') res.push(await push(`ws://127.0.0.1:${r29}`, gEvents));
console.log(JSON.stringify(res));
