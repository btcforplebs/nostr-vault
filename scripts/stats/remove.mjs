// Takes keys that turned out not to be people out of the past days of stats-history.jsonl, after they were added to
// EXCLUDED_PREFIXES (count.mjs). `history.mjs --rebuild` only redoes the days before the first scan; the scanned days
// after it are totals without keys, so this subtracts each key from the days it was counted, and nothing else.
//
//   node remove.mjs --posters FILE --log stats.log --history stats-history.jsonl [--write] KEY8=FROM..TO …
//
// --posters is a posters.json saved while the keys were still counted. KEY8 is a key's first 8 characters, FROM and TO
// the first and last day whose line counted it: a key is counted from the first scan that found it, which can be days
// after its first note, so check that day's jump in "posting users" in stats.log first. Without --write it only prints
// the lines it would change. removed.json (next to the history, local, gitignored) stops a key being taken out twice.
import { readFile, writeFile, rename } from "node:fs/promises"
import { dirname, join } from "node:path"
import { fileURLToPath } from "node:url"
import { COUNTED_KINDS, SINCE, isExcluded, mainPlatform, nvPlatform, postersFromJson } from "./count.mjs"
import { queryRelays, closeAll } from "./nostr.mjs"
import { RELAYS } from "./run.mjs"

const DAY = 86400
const unix = iso => Math.floor(Date.parse(iso) / 1000)

/** Day -> { now, end } of the last scan that day that wrote totals, from stats.log's "scan start" / "scan exit 0" lines. */
export function scanTimes(log) {
  const days = new Map()
  let start = null
  for (const line of String(log).split("\n")) {
    const m = line.match(/^(\d{4}-\d{2}-\d{2}T[\d:]+Z) scan (start|exit 0$)/)
    if (!m) continue
    if (m[2] === "start") start = m[1]
    else if (start) { days.set(start.slice(0, 10), { now: unix(start), end: unix(m[1]) }); start = null }
  }
  return days
}

/** What one key added to a day's line: its platform then, and whether it was active then. `notes` is [{ at, platform }]. */
export function shareOf(notes, { now, end }) {
  const known = notes.filter(n => n.at <= end)
  if (!known.length) return null
  const counts = {}
  for (const n of known) counts[n.platform] = (counts[n.platform] ?? 0) + 1
  const last = Math.max(...known.map(n => n.at))
  return { platform: mainPlatform({ notes: counts }), active7: last > now - 7 * DAY, active30: last > now - 30 * DAY }
}

/** The history lines with each removal ({ key, from, to, notes }) subtracted. Throws rather than guess. */
export function removeFromLines(lines, removals, scans) {
  const out = lines.map(l => ({ ...l, by_platform: { ...l.by_platform } }))
  for (const { key, from, to, notes } of removals) {
    let days = 0
    for (const line of out) {
      if (line.date < from || line.date > to) continue
      if (line.reconstructed) throw new Error(`${line.date} is a rebuilt day: use history.mjs --rebuild`)
      const scan = scans.get(line.date)
      const share = scan && shareOf(notes, scan)
      if (!share) throw new Error(`${key} could not have been counted on ${line.date}`)
      line.posting_users--
      if (share.platform in line.by_platform) line.by_platform[share.platform]--
      if (share.active7) line.active_7d--
      if (share.active30) line.active_30d--
      if ([line.posting_users, line.active_7d, line.active_30d, ...Object.values(line.by_platform)].some(n => n < 0)) throw new Error(`${line.date} would go below zero`)
      days++
    }
    if (!days) throw new Error(`${key}: no line from ${from} to ${to}`)
  }
  return out
}

/** The key's tagged notes from the relays; throws when they don't add up to its saved record. */
async function notesOf(key, rec, q) {
  const { events } = await q(RELAYS, { kinds: COUNTED_KINDS, authors: [key], since: unix(`${SINCE}T00:00:00Z`) }, { keep: ev => !!nvPlatform(ev) })
  const notes = [...new Map(events.map(ev => [ev.id, { at: ev.created_at, platform: nvPlatform(ev) }])).values()]
  const saved = Object.values(rec.notes).reduce((a, b) => a + b, 0)
  if (notes.length < saved) throw new Error(`${key.slice(0, 8)}: relays have ${notes.length} of its ${saved} notes`)
  return notes
}

export async function main(argv, { q = queryRelays } = {}) {
  const args = { write: false, keys: [] }
  for (let i = 0; i < argv.length; i++) {
    const key = argv[i].match(/^([0-9a-f]{8})=(\d{4}-\d{2}-\d{2})\.\.(\d{4}-\d{2}-\d{2})$/)
    if (key) args.keys.push({ prefix: key[1], from: key[2], to: key[3] })
    else if (argv[i] === "--write") args.write = true
    else if (["--posters", "--log", "--history"].includes(argv[i])) args[argv[i].slice(2)] = argv[++i]
    else throw new Error(`unknown argument ${argv[i]}`)
  }
  if (!args.posters || !args.log || !args.history || !args.keys.length) throw new Error("needs --posters, --log, --history and KEY8=FROM..TO")
  const posters = postersFromJson(JSON.parse(await readFile(args.posters, "utf8")))
  const removedFile = join(dirname(args.history), "removed.json")
  let removed = {}
  try { removed = JSON.parse(await readFile(removedFile, "utf8")) } catch (e) { if (e.code !== "ENOENT") throw e }

  const removals = []
  for (const { prefix, from, to } of args.keys) {
    const found = [...posters.keys()].filter(k => k.startsWith(prefix))
    if (found.length !== 1) throw new Error(`${prefix}: ${found.length} keys in the saved posters`)
    if (!isExcluded(found[0])) throw new Error(`${prefix} is still counted: add it to EXCLUDED_PREFIXES first`)
    if (removed[prefix] || removals.some(r => r.key === prefix)) throw new Error(`${prefix} was already taken out`)
    removals.push({ key: prefix, from, to, notes: await notesOf(found[0], posters.get(found[0]), q) })
    removed[prefix] = `${from}..${to}`
  }
  const text = await readFile(args.history, "utf8")
  const lines = text.split("\n").filter(Boolean).map(l => JSON.parse(l))
  const after = removeFromLines(lines, removals, scanTimes(await readFile(args.log, "utf8")))
  const short = l => `${l.posting_users} posting, 7 d ${l.active_7d}, 30 d ${l.active_30d}, ${Object.entries(l.by_platform).map(([p, n]) => `${p} ${n}`).join(" ")}`
  after.forEach((l, i) => { if (short(l) !== short(lines[i])) console.log(`${l.date}: ${short(lines[i])}\n         -> ${short(l)}`) })
  if (!args.write) return console.log("nothing written (add --write)")
  for (const [file, body] of [[removedFile, JSON.stringify(removed) + "\n"], [args.history, after.map(l => JSON.stringify(l) + "\n").join("")]]) {
    await writeFile(file + ".tmp", body)
    await rename(file + ".tmp", file)
  }
  console.log(`wrote ${args.history}`)
}

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  main(process.argv.slice(2)).then(() => { closeAll(); process.exit(0) }, e => { console.error(`remove: ${e.message}`); closeAll(); process.exit(1) })
}
