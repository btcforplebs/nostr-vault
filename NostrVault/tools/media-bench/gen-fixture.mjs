// Builds fixture.json once: throwaway keys + a fixed content plan (who posts what,
// which public media link, at what age). run.mjs signs it fresh each run so the
// notes are always recent. Media links are real public Blossom/nostr.build files
// (content-addressed, read with HEAD on 2026-12-12) plus samplelib test MP4s.
// Usage: node gen-fixture.mjs  (needs nostr-tools; run from a dir with node_modules)
import fs from 'node:fs'; import path from 'node:path';
import { generateSecretKey, getPublicKey, nip19 } from 'nostr-tools';
const bytesToHex = b => Buffer.from(b).toString('hex');
const dir = path.dirname(new URL(import.meta.url).pathname);
const read = f => fs.readFileSync(path.join(dir, f), 'utf8').trim().split('\n').map(l => l.split(' '));
const photos = read('pool_photos.txt').map(([url, size, m, dim]) => ({ url, size: +size, m, dim: dim === '-' ? null : dim }));
const avatars = read('pool_avatars.txt').map(([url, size, m]) => ({ url, size: +size, m }));
const videos = read('pool_videos.txt').map(([url, size, m]) => ({ url, size: +size, m, dim: '1920x1080' }));
let seed = 20261212; const rnd = () => (seed = (seed * 1103515245 + 12345) % 2147483648) / 2147483648;
const key = () => { const sk = generateSecretKey(); return { sk: bytesToHex(sk), pk: getPublicKey(sk) }; };
const B = key(); const F = Array.from({ length: 30 }, key);
let pi = 0; const nextPhoto = () => photos[(pi++ * 7) % photos.length]; // stride 7: each photo reused ~2x across the fixture
const note = (author, ageMin, text, media) => ({ author, ageMin, text, media });
const profiles = [{ who: 'B', name: 'Media Bench', picture: avatars[0].url, banner: photos.reduce((a, b) => (b.size > a.size ? b : a)).url }]
  .concat(F.map((_, i) => ({ who: `F${i}`, name: `Bench ${i + 1}`, picture: avatars[(i + 1) % avatars.length].url })));
const feed = [];
const videoAt = { 3: videos[0], 15: videos[1], 40: videos[2], 90: videos[3] };
for (let n = 0; n < 600; n++) {
  const who = `F${n % 30}`; const age = 5 + n * 7;
  if (videoAt[n]) { feed.push(note(who, age, `clip ${n}`, [videoAt[n]])); continue; }
  const r = rnd();
  feed.push(note(who, age, `note ${n}`, r < 0.4 ? [nextPhoto()] : r < 0.45 ? [nextPhoto(), nextPhoto(), nextPhoto()] : []));
}
const own = [];
for (let n = 0; n < 40; n++) {
  if (n === 4 || n === 25) { own.push(note('B', 3 + n * 11, `my clip ${n}`, [videos[n === 4 ? 1 : 3]])); continue; }
  own.push(note('B', 3 + n * 11, `my note ${n}`, rnd() < 0.7 ? [nextPhoto()] : []));
}
const group = [];
for (let n = 0; n < 30; n++) {
  const who = `F${n % 5}`; const age = 2 + (29 - n) * 3; // n=29 newest
  const media = n === 27 ? [videos[3]] : n === 20 ? [videos[1]] : [8, 12, 16, 22, 25, 28].includes(n) ? [nextPhoto()] : [];
  group.push(note(who, age, `group msg ${n}`, media));
}
const keys = { B, ...Object.fromEntries(F.map((k, i) => [`F${i}`, k])) };
const out = { created: '2026-12-12', group: { id: 'nvmedia', name: 'NV media bench', relay: 'ws://127.0.0.1:2929' },
  browseNpub: nip19.npubEncode(B.pk), keys, profiles, follows: F.map((_, i) => `F${i}`), feed, own, groupMsgs: group };
fs.writeFileSync(path.join(dir, 'fixture.json'), JSON.stringify(out, null, 1));
const sum = a => a.flatMap(x => x.media).reduce((s, m) => s + m.size, 0);
console.log('browse', out.browseNpub, 'feed media MB', (sum(feed) / 1e6).toFixed(1), 'own', (sum(own) / 1e6).toFixed(1), 'group', (sum(group) / 1e6).toFixed(1));
