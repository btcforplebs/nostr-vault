import { test } from "node:test"
import assert from "node:assert/strict"
import { mkdtemp, readFile, writeFile, rm } from "node:fs/promises"
import { tmpdir } from "node:os"
import { join } from "node:path"
import { scanTimes, shareOf, removeFromLines, main } from "../remove.mjs"

const t = iso => Date.parse(iso) / 1000
const LOG = `2026-12-07T00:10:00Z scan start (abc)
2026-12-07T00:30:00Z scan exit 0
2026-12-14T00:10:00Z scan start (abc)
2026-12-14T00:30:00Z scan exit 0
2026-12-15T00:10:00Z scan start (abc)
2026-12-15T00:20:00Z scan exit 143
2026-12-15T12:00:00Z scan start (abc)
2026-12-15T12:30:00Z scan exit 0
`
const line = date => ({ date, posting_users: 10, by_platform: { Android: 6, iPhone: 4 }, active_7d: 5, active_30d: 8, github_downloads: 1 })
const notes = [{ at: t("2026-12-07T00:11:00Z"), platform: "Android" }]

test("scanTimes takes each day's last scan that wrote totals", () => {
  const s = scanTimes(LOG)
  assert.deepEqual([...s.keys()], ["2026-12-07", "2026-12-14", "2026-12-15"])
  assert.equal(s.get("2026-12-15").now, t("2026-12-15T12:00:00Z"))
})

test("shareOf uses only the notes that scan could have seen", () => {
  const two = [...notes, { at: t("2026-12-14T06:00:00Z"), platform: "iPhone" }, { at: t("2026-12-14T07:00:00Z"), platform: "iPhone" }]
  const s = scanTimes(LOG)
  assert.deepEqual(shareOf(two, s.get("2026-12-14")), { platform: "Android", active7: true, active30: true })
  assert.equal(shareOf(two, s.get("2026-12-15")).platform, "iPhone")
  assert.equal(shareOf([{ at: t("2026-12-08T00:00:00Z"), platform: "Web" }], s.get("2026-12-07")), null)
})

test("removeFromLines changes only the days asked for, and active_7d only while the key was active", () => {
  const lines = ["2026-12-07", "2026-12-14", "2026-12-15"].map(line)
  const out = removeFromLines(lines, [{ key: "k", from: "2026-12-14", to: "2026-12-15", notes }], scanTimes(LOG))
  assert.deepEqual(out[0], line("2026-12-07"))
  assert.deepEqual(out[1], { ...line("2026-12-14"), posting_users: 9, by_platform: { Android: 5, iPhone: 4 }, active_7d: 4, active_30d: 7 })
  assert.deepEqual(out[2], { ...line("2026-12-15"), posting_users: 9, by_platform: { Android: 5, iPhone: 4 }, active_30d: 7 })
  assert.deepEqual(lines[1], line("2026-12-14"), "the input is untouched")
})

test("removeFromLines refuses a rebuilt day, a day before the key's first note, and a range with no line", () => {
  const go = (lines, from, to, n = notes) => () => removeFromLines(lines, [{ key: "k", from, to, notes: n }], scanTimes(LOG))
  assert.throws(go([{ ...line("2026-12-07"), reconstructed: true }], "2026-12-07", "2026-12-07"), /rebuilt/)
  assert.throws(go([line("2026-12-07")], "2026-12-07", "2026-12-07", [{ at: t("2026-12-09T00:00:00Z"), platform: "Web" }]), /could not have been counted/)
  assert.throws(go([line("2026-12-07")], "2026-12-08", "2026-12-09"), /no line/)
})

test("main: dry run writes nothing, --write does, a second run and a key still counted are refused", async context => {
  const dir = await mkdtemp(join(tmpdir(), "nv-remove-"))
  context.after(() => rm(dir, { recursive: true, force: true }))
  const f = n => join(dir, n)
  const ours = "5d453d60" + "0".repeat(56)
  const person = "a".repeat(64)
  const rec = { first: notes[0].at, last: notes[0].at, notes: { Android: 1 } }
  await writeFile(f("posters.json"), JSON.stringify({ [ours]: rec, [person]: rec }))
  await writeFile(f("stats.log"), LOG)
  const before = JSON.stringify(line("2026-12-07")) + "\n"
  await writeFile(f("h.jsonl"), before)
  const ev = { id: "1", pubkey: ours, kind: 1, created_at: notes[0].at, tags: [["client", "Nostr Vault on Android"]], content: "x" }
  const q = async () => ({ events: [ev, ev] })
  const base = ["--posters", f("posters.json"), "--log", f("stats.log"), "--history", f("h.jsonl")]
  const print = console.log
  console.log = () => {}
  try {
    await main([...base, "5d453d60=2026-12-07..2026-12-07"], { q })
    assert.equal(await readFile(f("h.jsonl"), "utf8"), before)
    await assert.rejects(main([...base, "--write", "5d453d60=2026-12-07..2026-12-07"], { q: async () => ({ events: [] }) }), /0 of its 1 notes/)
    await main([...base, "--write", "5d453d60=2026-12-07..2026-12-07"], { q })
    assert.equal(JSON.parse(await readFile(f("h.jsonl"), "utf8")).posting_users, 9)
    await assert.rejects(main([...base, "--write", "5d453d60=2026-12-07..2026-12-07"], { q }), /already/)
    await assert.rejects(main([...base, "aaaaaaaa=2026-12-07..2026-12-07"], { q }), /still counted/)
  } finally { console.log = print }
})
