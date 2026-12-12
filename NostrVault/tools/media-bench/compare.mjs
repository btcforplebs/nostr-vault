// Median of several runs per scenario+phase, and before/after side by side.
//   node compare.mjs before:<dir>,<dir>,... [after:<dir>,<dir>,...]
// Runs with an ANR/relaunch mark are listed but still counted; drop them by leaving them out.
import fs from 'node:fs'; import path from 'node:path';
const groups = process.argv.slice(2).map(a => { const [name, list] = a.split(':'); return { name, dirs: list.split(',') }; });
const med = a => { const v = a.filter(x => x != null).sort((x, y) => x - y); return v.length ? v[Math.floor((v.length - 1) / 2)] : null; };
const load = d => JSON.parse(fs.readFileSync(path.join(d, 'summary.json'), 'utf8'));
const rows = new Map();
for (const g of groups) for (const d of g.dirs) {
  const s = load(d);
  const odd = s.marks.filter(m => /:(anr|relaunch)$/.test(m.name)).map(m => m.name);
  if (odd.length) console.error(`${d}: ${odd.join(', ')}`);
  for (const [sc, phases] of Object.entries(s.res)) {
    // "screen" = what the scenario is about: feed = launch + scroll (Feed is the start tab);
    // the others = open + scroll (their launch phase is the Feed loading again before navigating).
    const own = phases.filter(p => sc === 'feed' || p.phase !== 'launch');
    const sum = k => own.reduce((a, p) => a + p.bytes[k], 0);
    const screen = { phase: 'SCREEN', bytes: { photo: sum('photo'), avatar: sum('avatar'), video: sum('video') },
      mediaBytes: sum('photo') + sum('avatar') + sum('video'),
      // Time-to-media of the first screen: from launch (feed) or the tap that opens it (others).
      firstMediaByteMs: own[0]?.firstMediaByteMs ?? null, lastMediaByteMs: own[0]?.lastMediaByteMs ?? null };
    for (const p of [...phases, screen]) {
      const k = `${sc} | ${p.phase}`; if (!rows.has(k)) rows.set(k, {});
      const r = rows.get(k); (r[g.name] ??= []).push(p);
    }
  }
}
const f = (n, d = 2) => n == null ? '-' : (n / 1e6).toFixed(d);
const rng = a => { const v = a.filter(x => x != null); return v.length ? `${f(Math.min(...v), 1)}–${f(Math.max(...v), 1)}` : '-'; };
const s = n => n == null ? '-' : (n / 1000).toFixed(1);
let head = '| scenario | phase |', sep = '|---|---|';
for (const g of groups) { head += ` ${g.name} media MB (range) | photo | avatar | video | first media byte s | media done s |`; sep += '---|---|---|---|---|---|'; }
console.log(head + '\n' + sep);
for (const [k, r] of rows) {
  let line = `| ${k} |`;
  for (const g of groups) {
    const ps = r[g.name] || [];
    line += ` ${f(med(ps.map(p => p.mediaBytes)))} (${rng(ps.map(p => p.mediaBytes))}) | ${f(med(ps.map(p => p.bytes.photo)))} | ${f(med(ps.map(p => p.bytes.avatar)))} | ${f(med(ps.map(p => p.bytes.video)))} | ${s(med(ps.map(p => p.firstMediaByteMs)))} | ${s(med(ps.map(p => p.lastMediaByteMs)))} |`;
  }
  console.log(line);
}
console.log(`\nmedian of: ${groups.map(g => `${g.name} n=${g.dirs.length}`).join(', ')}`);
