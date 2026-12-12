// NV Android media baseline runner. Rerun the same way after the media engine lands.
//   node run.mjs --label before [--net wifi|cell] [--data-saver] [--scenarios feed,profile,media,group] [--out DIR]
// Needs (see README in the plan doc): emulator started with -http-proxy http://127.0.0.1:8877,
// proxy.mjs logging to --proxy-log, the debug app installed, nak + relay29 binaries,
// nostr-tools + ws resolvable (run from a dir with node_modules, or set NODE_PATH).
import fs from 'node:fs'; import path from 'node:path'; import { execFileSync, spawn } from 'node:child_process';
import WebSocket from 'ws';
const here = path.dirname(new URL(import.meta.url).pathname);
const arg = (k, d) => { const i = process.argv.indexOf('--' + k); return i < 0 ? d : (process.argv[i + 1]?.startsWith('--') || process.argv[i + 1] === undefined ? true : process.argv[i + 1]); };
const serial = arg('serial', 'emulator-5580'), label = arg('label', 'run'), dataSaver = !!arg('data-saver', false);
const net = arg('net', 'wifi'); // wifi = unmetered AndroidWifi; cell = Wi-Fi off, metered emulated LTE
const proxyLog = arg('proxy-log', '/private/tmp/tao-me-run/proxy.jsonl');
const relay29 = arg('relay29', '/private/tmp/tao-me-run/relay29'), nak = arg('nak', 'nak');
const scenarios = String(arg('scenarios', 'feed,profile,media,group')).split(',');
const fixture = arg('fixture', path.join(here, 'fixture.json'));
const fx = JSON.parse(fs.readFileSync(fixture, 'utf8'));
const PKG = 'com.nostrvault.app';
const stamp = new Date().toISOString().replace(/[:.]/g, '-').slice(0, 19);
const out = arg('out', path.join(here, 'runs', `${label}-${stamp}`)); fs.mkdirSync(out, { recursive: true });
const sleep = ms => new Promise(r => setTimeout(r, ms));
const adb = (...a) => execFileSync('adb', ['-s', serial, ...a], { encoding: 'utf8', maxBuffer: 64 << 20 });
const sh = cmd => adb('shell', cmd);
const runAs = cmd => sh(`run-as ${PKG} sh -c '${cmd}'`);
const marks = []; const mark = (name, extra = {}) => { const m = { t: Date.now(), name, ...extra }; marks.push(m); console.log(new Date(m.t).toISOString(), name); };
const tap = (x, y) => sh(`input tap ${x} ${y}`);
const swipeUp = () => sh('input swipe 540 1750 540 750 350');
const swipeDown = () => sh('input swipe 540 700 540 1700 350');
const shot = name => fs.writeFileSync(path.join(out, `${name}.png`), execFileSync('adb', ['-s', serial, 'exec-out', 'screencap', '-p'], { maxBuffer: 64 << 20 }));
// Layout of the 1080x2400 / 420 dpi AVD (tao_media): bottom tabs and the fixture rows.
const UI = { feedTab: [158, 2230], messagesTab: [348, 2230], profileTab: [540, 2230], groupRow: [540, 770], profileMediaTab: [418, 1157] };

function killPort(port) { try { const pids = execFileSync('lsof', ['-nP', '-tiTCP:' + port, '-sTCP:LISTEN'], { encoding: 'utf8' }).trim(); if (pids) execFileSync('kill', pids.split('\n')); } catch {} }
async function waitWs(url, ms = 60000) { const end = Date.now() + ms; while (Date.now() < end) { const ok = await new Promise(r => { const w = new WebSocket(url); w.once('open', () => { w.close(); r(true); }); w.once('error', () => r(false)); }); if (ok) return true; await sleep(1000); } return false; }
const seedNow = String(Math.floor(Date.now() / 1000));
function seed(...a) { return execFileSync('node', [path.join(here, 'seed.mjs'), fixture, ...a, '--now', seedNow], { encoding: 'utf8', env: process.env }); }

async function setup() {
  mark('setup');
  killPort(10547); killPort(2929); await sleep(500);
  spawn(nak, ['serve', '--port', '10547'], { detached: true, stdio: 'ignore' }).unref();
  spawn(relay29, [], { detached: true, stdio: 'ignore', cwd: path.dirname(relay29) }).unref();
  await waitWs('ws://127.0.0.1:10547'); await waitWs('ws://127.0.0.1:2929');
  adb('reverse', 'tcp:10547', 'tcp:10547'); adb('reverse', 'tcp:2929', 'tcp:2929'); adb('forward', 'tcp:13355', 'tcp:3355');
  if (net === 'cell') sh('svc wifi disable'); else { sh('svc wifi enable'); await sleep(3000); sh('cmd wifi connect-network AndroidWifi open'); }
  await sleep(8000);
  sh(`cmd netpolicy set restrict-background ${dataSaver}`);
  sh(`am force-stop ${PKG}`);
  // Same starting state every run: fixture account, fixture relays, no feed cache, no media cache.
  const cfg = JSON.parse(runAs('cat files/nostrvault_config.json'));
  const R = ['ws://127.0.0.1:10547'];
  Object.assign(cfg, { ownerNpub: fx.browseNpub, hasCompletedSetup: true, setupMode: 'browse', hasCompletedInitialImport: true, feedRelays: R, inboxRelays: R, dmRelays: R, blastrRelays: R });
  const hex = fx.keys.B.pk, q = s => s.replace(/"/g, '&quot;');
  const tut = ['fill-your-vault.' + hex, 'feeds', 'wot', 'vault', 'wallet-connect', 'pocket-relay', 'import-tour'].map(k => `<string name="tutorial.${k}">skipped@1</string>`).join('');
  const files = {
    'files/nostrvault_config.json': JSON.stringify(cfg, null, 1),
    'shared_prefs/groups.xml': `<?xml version='1.0' encoding='utf-8' standalone='yes' ?><map><string name="groups.list.v1.${hex}">${q(JSON.stringify({ joinTags: [['group', fx.group.id, fx.group.relay, fx.group.name]] }))}</string></map>`,
    'shared_prefs/tutorials.xml': `<?xml version='1.0' encoding='utf-8' standalone='yes' ?><map>${tut}</map>`,
    'shared_prefs/nv_messages_tabs.xml': `<?xml version='1.0' encoding='utf-8' standalone='yes' ?><map><string name="tab">GROUPS</string></map>`,
  };
  for (const [dst, body] of Object.entries(files)) { const tmp = path.join(out, '.push'); fs.writeFileSync(tmp, body); adb('push', tmp, '/data/local/tmp/nvme.push'); runAs(`cat /data/local/tmp/nvme.push > ${dst}`); fs.unlinkSync(tmp); }
  runAs('rm -rf files/relay_data files/nostrvault_data files/feed_snapshot_* files/following_snapshots_* cache/* ; touch files/groups_test_relay');
  console.log(seed('13355', '2929', '10547', '--only-remote'));
  sh(`monkey -p ${PKG} -c android.intent.category.LAUNCHER 1`);
  if (!(await waitWs('ws://127.0.0.1:13355', 90000))) throw new Error('phone relay did not come up');
  await sleep(3000);
  console.log(seed('13355', '2929', '10547', '--only-phone'));
  await sleep(40000); // feed sync from the stand-in relay into the phone's feed cache
  sh(`am force-stop ${PKG}`);
  mark('setup-done');
}

const focus = () => { try { return sh('dumpsys window | grep mCurrentFocus'); } catch { return ''; } };
// Waits ms while keeping the app in front: a cold-start ANR dialog ("isn't responding") gets Wait,
// and an app that died is launched again. Both are marked, so a run with them is visible in summary.json.
async function holdApp(name, ms) {
  const end = Date.now() + ms;
  while (Date.now() < end) {
    const f = focus();
    if (/Not Responding|isn't responding|Application Error/i.test(f)) { mark(`${name}:anr`); tap(320, 1330); }
    else if (!f.includes(PKG) && Date.now() - marks.at(-1).t > 5000) { mark(`${name}:relaunch`); sh(`monkey -p ${PKG} -c android.intent.category.LAUNCHER 1`); }
    await sleep(2500);
  }
}
async function cold(name) {
  sh(`am force-stop ${PKG}`); runAs('rm -rf cache/*'); await sleep(1500);
  mark(`${name}:launch`); sh(`monkey -p ${PKG} -c android.intent.category.LAUNCHER 1`);
  await holdApp(name, 40000);
}
const S = {
  async feed() {
    await cold('feed'); shot('feed-open');
    mark('feed:scroll'); for (let i = 0; i < 12; i++) { swipeUp(); await sleep(1500); }
    await sleep(10000); shot('feed-scrolled'); mark('feed:end');
  },
  async profile() {
    await cold('profile');
    mark('profile:open'); tap(...UI.profileTab); await sleep(15000); shot('profile-open');
    mark('profile:scroll'); for (let i = 0; i < 6; i++) { swipeUp(); await sleep(1500); }
    await sleep(8000); shot('profile-scrolled'); mark('profile:end');
  },
  async media() {
    await cold('media');
    tap(...UI.profileTab); await sleep(3000);
    mark('media:open'); tap(...UI.profileMediaTab); await sleep(15000); shot('media-open');
    mark('media:scroll'); for (let i = 0; i < 4; i++) { swipeUp(); await sleep(1500); }
    await sleep(8000); shot('media-scrolled'); mark('media:end');
  },
  async group() {
    await cold('group');
    tap(...UI.messagesTab); await sleep(8000);
    mark('group:open'); tap(...UI.groupRow); await sleep(25000); shot('group-open');
    mark('group:scroll'); for (let i = 0; i < 4; i++) { swipeDown(); await sleep(1500); }
    await sleep(15000); shot('group-scrolled'); mark('group:end');
  },
};

// ---- analysis: proxy tunnels -> per-phase bytes by class, first/last media byte ----
function hostSets() {
  const h = u => new URL(u).hostname;
  const photo = new Set(), avatar = new Set(['wsrv.nl']), video = new Set();
  for (const n of [...fx.feed, ...fx.own, ...fx.groupMsgs]) for (const m of n.media) (m.m.startsWith('video') ? video : photo).add(h(m.url));
  for (const p of fx.profiles) { avatar.add(h(p.picture)); if (p.banner) photo.add(h(p.banner)); }
  return { photo, avatar, video };
}
function analyse(log = proxyLog, dir = out) {
  const sets = hostSets();
  // Exact fixture host first, then its CDN by base domain (blossom.primal.net -> r2a.primal.net, download.samplelib.com -> samplelib.com).
  const base = h => h.split('.').slice(-2).join('.');
  const cls = host => { const n = String(host).replace(/:\d+$/, ''); for (const k of ['video', 'photo', 'avatar']) if (sets[k].has(n)) return k;
    for (const k of ['video', 'photo', 'avatar']) for (const f of sets[k]) if (base(f) === base(n) && k !== 'avatar') return k; return 'other'; };
  const lines = fs.readFileSync(log, 'utf8').trim().split('\n').map(l => { try { return JSON.parse(l); } catch { return null; } }).filter(Boolean);
  const hostOf = new Map(); for (const l of lines) if (l.ev === 'open') hostOf.set(l.id, l.host);
  const t0 = marks[0].t; if (log === proxyLog) fs.writeFileSync(path.join(dir, 'proxy.jsonl'), lines.filter(l => l.t >= t0).map(l => JSON.stringify(l)).join('\n') + '\n');
  const res = {};
  for (const s of scenarios) {
    const ms = marks.filter(m => m.name.startsWith(s + ':') && !/:(anr|relaunch)$/.test(m.name));
    const phases = [];
    for (let i = 0; i < ms.length - 1; i++) phases.push({ phase: ms[i].name.split(':')[1], from: ms[i].t, to: ms[i + 1].t });
    res[s] = phases.map(p => {
      const by = { photo: 0, avatar: 0, video: 0, other: 0 }, hosts = {}; let first = null, last = null, opens = { photo: 0, avatar: 0, video: 0, other: 0 };
      for (const l of lines) {
        if (l.t < p.from || l.t >= p.to) continue;
        if (l.ev === 'open') opens[cls(l.host)]++;
        if (l.ev !== 'down') continue;
        const host = hostOf.get(l.id) || '?', c = cls(host);
        by[c] += l.n; hosts[host] = (hosts[host] || 0) + l.n;
        if (c !== 'other') { if (first === null) first = l.t - p.from; last = l.t - p.from; }
      }
      return { ...p, ms: p.to - p.from, bytes: by, mediaBytes: by.photo + by.avatar + by.video, firstMediaByteMs: first, lastMediaByteMs: last, tunnelsOpened: opens,
        topHosts: Object.entries(hosts).sort((a, b) => b[1] - a[1]).slice(0, 8) };
    });
  }
  return res;
}
const MB = n => (n / 1e6).toFixed(2);
function report(res, meta, dir = out) {
  let md = `# NV Android media run: ${meta.label}\n\n${JSON.stringify(meta)}\n\n| scenario | phase | window s | media MB | photo MB | avatar MB | video MB | other MB | first media byte ms | last media byte ms |\n|---|---|---|---|---|---|---|---|---|---|\n`;
  for (const [s, ph] of Object.entries(res)) for (const p of ph) md += `| ${s} | ${p.phase} | ${(p.ms / 1000).toFixed(0)} | ${MB(p.mediaBytes)} | ${MB(p.bytes.photo)} | ${MB(p.bytes.avatar)} | ${MB(p.bytes.video)} | ${MB(p.bytes.other)} | ${p.firstMediaByteMs ?? '-'} | ${p.lastMediaByteMs ?? '-'} |\n`;
  const odd = (marks.length ? marks : []).filter(m => /:(anr|relaunch)$/.test(m.name)).map(m => m.name);
  if (odd.length) md += `\nApp hiccups during the run (taps may have missed): ${odd.join(', ')}\n`;
  fs.writeFileSync(path.join(dir, 'summary.md'), md); console.log(md);
}

if (arg('reanalyse', false)) { // node run.mjs --reanalyse <runDir>: recompute summary from a saved run
  const dir = arg('reanalyse'); const saved = JSON.parse(fs.readFileSync(path.join(dir, 'summary.json'), 'utf8'));
  marks.push(...saved.marks); const res = analyse(path.join(dir, 'proxy.jsonl'), dir);
  fs.writeFileSync(path.join(dir, 'summary.json'), JSON.stringify({ ...saved, res }, null, 1)); report(res, saved.meta, dir); process.exit(0);
}
const meta = { label, dataSaver, net, serial, at: new Date().toISOString(),
  app: adb('shell', `dumpsys package ${PKG} | grep -E "versionName|versionCode" | head -2`).trim().replace(/\s+/g, ' '),
  avd: adb('shell', 'getprop ro.build.version.release').trim() + ' / ' + adb('shell', 'wm size').trim() };
await setup();
for (const s of scenarios) await S[s]();
sh('cmd netpolicy set restrict-background false');
const res = analyse();
fs.writeFileSync(path.join(out, 'summary.json'), JSON.stringify({ meta, marks, res }, null, 1));
report(res, meta);
console.log('out:', out);
