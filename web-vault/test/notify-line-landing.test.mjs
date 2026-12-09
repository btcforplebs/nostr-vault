// A click on a Vault line's notification lands on that line in Vault › Vault (Apple #3215, Android #3332), not on the
// note: the address it carries, what reads it back, and the worker passing it through untouched.
import { test } from "node:test"
import assert from "node:assert/strict"
import { readFileSync } from "node:fs"
import { showNotice, listenNoticeClicks, lineLanding, lineFocus, LINE_WAIT_MS } from "../src/net/notify-show.js"
import { lineNotice, noticesFor, lineHref } from "../src/net/notify-watch.js"
import { vaultAnswer } from "../src/napplet/reader-vault.js"
import { withParam, deskRedirect } from "../src/desktop/routes.js"
import { activityRows } from "../src/net/vault-lists.js"
import { setDeskLayout } from "../src/napplet/flag.js"

const hex = c => c.repeat(64)
const ME = hex("a"), ANN = hex("b"), BOB = hex("c"), NOTE = hex("1")
const mine = [{ id: NOTE, pubkey: ME, kind: 1, created_at: 100, tags: [], content: "my note" }]
const reply = { id: hex("2"), pubkey: ANN, kind: 1, created_at: 200, tags: [["e", NOTE], ["p", ME]], content: "nice" }
const like = { id: hex("3"), pubkey: ANN, kind: 7, created_at: 210, tags: [["e", NOTE], ["p", ME]], content: "+" }
const like2 = { id: hex("4"), pubkey: BOB, kind: 7, created_at: 220, tags: [["e", NOTE], ["p", ME]], content: "+" }
const repost = { id: hex("5"), pubkey: BOB, kind: 6, created_at: 230, tags: [["e", NOTE], ["p", ME]], content: "" }

test("a Vault line's notice lands on its line, with the old route to fall back to", () => {
  assert.equal(lineLanding({ tag: `nv:${reply.id}`, href: `#/thread/${reply.id}` }), `#/vault/activity?line=${reply.id}&then=%23%2Fthread%2F${reply.id}`)
  for (const kind of ["like", "repost", "zap"]) {
    const to = lineLanding({ tag: `nv:${kind}:${NOTE}`, href: `#/thread/${NOTE}` })
    assert.deepEqual(lineFocus(to), { line: `${kind}:${NOTE}`, then: `#/thread/${NOTE}` })
  }
  // A zap with no note of yours: its own line, the sender's profile as the fallback.
  assert.deepEqual(lineFocus(lineLanding({ tag: `nv:${hex("9")}`, href: `#/profile/${ANN}` })), { line: hex("9"), then: `#/profile/${ANN}` })
})

test("DMs, groups, follows, summaries and napplet notices keep their own routes", () => {
  for (const n of [
    { tag: `nv:dm:${hex("7")}`, href: `#/dm/${ANN}` }, { tag: "nv:dm-summary", href: "#/messages" },
    { tag: `nv:group:${hex("7")}`, href: "#/group/x" }, { tag: "nv:group-summary", href: "#/messages" },
    { tag: "nv:follow-19999", href: `#/profile/${ANN}` }, { tag: "nv:summary", href: "#/vault/activity" },
    { tag: "napplet-1234", href: undefined }, { tag: `nv:evil:${NOTE}`, href: "#/feed" }, { href: "#/feed" },
  ]) assert.equal(lineLanding(n), n.href, n.tag)
})

test("only a Vault line address is read back, and only an app route is fallen back to", () => {
  assert.equal(lineFocus("#/vault/activity"), null)
  assert.equal(lineFocus("#/vault/notes?line=" + NOTE), null)
  assert.equal(lineFocus("#/vault/activity?line=nope"), null)
  assert.equal(lineFocus(`#/vault/activity?line=${NOTE}%22%5D`), null, "nothing but an id reaches the page's selector")
  assert.deepEqual(lineFocus(`#/vault/activity?line=${NOTE}&then=${encodeURIComponent("https://evil.example/")}`), { line: NOTE, then: "" })
  assert.deepEqual(lineFocus(`#/vault/activity?line=${NOTE}&then=${encodeURIComponent(`#/vault/activity?line=${NOTE}`)}`), { line: NOTE, then: "" }, "no loop")
  assert.equal(LINE_WAIT_MS, 4000)
})

test("every line the Vault list builds can be found again from its notification", () => {
  const rows = activityRows([reply, like, like2, repost], ME, { mine })
  assert.deepEqual(rows.map(r => r.kind).sort(), ["like", "reply", "repost"])
  for (const row of rows) {
    const f = lineFocus(lineLanding(lineNotice(row)))
    assert.equal(f?.line, row.id, row.kind)
    assert.equal(rows.filter(r => r.id === f.line).length, 1)
    assert.equal(f.then, `#/thread/${row.openId}`)
  }
  // The many-at-once summary has no one line: the Vault list, as before.
  const { notices } = noticesFor(Array.from({ length: 9 }, (_, i) => ({ ...rows.find(r => r.kind === "reply"), id: hex(String(i)), created_at: 300 + i })), { mark: 0, now: 999 })
  assert.equal(notices.length, 1); assert.equal(lineLanding(notices[0]), "#/vault/activity")
})

function fakeWorker() {
  const shown = [], ls = new Set()
  const sw = {
    controller: { postMessage: m => { if (m === "nv-notify-ping") queueMicrotask(() => { for (const l of ls) l({ data: { type: "nv-notify-ready" } }) }) } },
    addEventListener: (t, f) => ls.add(f), removeEventListener: (t, f) => ls.delete(f),
    getRegistration: async () => ({ showNotification: async (title, o) => shown.push({ title, ...o }) }),
    emit: data => { for (const l of ls) l({ data }) },
  }
  return { sw, shown }
}
const n = { title: "Ann replied to your note", body: "nice", tag: `nv:${reply.id}`, href: `#/thread/${reply.id}` }
const LAND = `#/vault/activity?line=${reply.id}&then=%23%2Fthread%2F${reply.id}`

test("the shown notification carries the line, through the worker and from the page", async () => {
  const { sw, shown } = fakeWorker()
  assert.equal(await showNotice(n, { sw, N: function () { throw new Error("must not be used") } }), "worker")
  assert.deepEqual(shown[0].data, { href: LAND }); assert.equal(shown[0].tag, n.tag)
  const loc = globalThis.location, made = []
  globalThis.location = { hash: "#/feed" }
  const N = function (title, o) { made.push(this); this.data = o.data }
  assert.equal(await showNotice(n, { sw: null, N }), "page")
  assert.deepEqual(made[0].data, { href: LAND })
  made[0].onclick()
  assert.equal(globalThis.location.hash, LAND)
  globalThis.location = loc
})

test("the desktop layout lands on the line too: the notice carries it, and the Reader is told which line", async () => {
  setDeskLayout(true, true)
  try {
    const { sw, shown } = fakeWorker()
    await showNotice(n, { sw, N: function () {} })
    assert.deepEqual(shown[0].data, { href: LAND })
  } finally { setDeskLayout(false) }
  const rows = activityRows([reply, like, like2, repost], ME, { mine })
  const h = { profileOf: () => null, verbOf: () => "did", whoOf: () => "Ann", hrefOf: lineHref, formatSats: String, now: 999 }
  const v = { mode: "activity", filter: "", items: rows, shown: 2, trusted: () => false, unreadSince: 0, fresh: new Set(), notes: new Map(), me: ME }
  const idle = vaultAnswer(v, h).data
  assert.equal(idle.lit, ""); assert.ok(idle.rows.every(r => r.unread))
  const hit = rows[1].id
  const d = vaultAnswer({ ...v, lit: hit, landed: new Set([hit]) }, h).data
  assert.equal(d.lit, hit)
  assert.deepEqual(d.rows.map(r => r.unread), [true, false], "only the landed line loses its dot")
  // Not among the rows drawn, or another page: nothing for the Reader to look for.
  assert.equal(vaultAnswer({ ...v, lit: rows[2].id }, h).data.lit, "")
  assert.equal(vaultAnswer({ ...v, mode: "likes", items: [], lit: hit }, h).data.lit, "")
})

test("the Reader's Vault source runs the same landing, and the Reader scrolls to the line and outlines it", () => {
  const read = f => readFileSync(new URL(`../${f}`, import.meta.url), "utf8")
  const src = read("src/napplet/ReaderVaultSource.jsx")
  assert.match(src, /const focus = useLineFocus\(\{ \.\.\.v, /)
  assert.match(src, /pipe\.put\(\{ \.\.\.v, lit: focus\.lit, landed: focus\.landed, /)
  assert.match(src, /\}, \[focus\.lit, /, "a landing is a change the Reader hears of")
  const html = read("napplets/reader/index.html")
  assert.match(html, /a\.dataset\.line = r\.id/)
  assert.match(html, /hit\.classList\.add\("landed"\); if \(d\.lit !== vlit\) hit\.scrollIntoView\(\{ block: "center" \}\)/)
  assert.match(html, /article\.landed \{ outline: 2px solid var\(--accent\)/)
  // The list a note opens beside doesn't keep the line: opening one must not land again.
  assert.match(read("main.jsx"), /lastList = \["sheet", "line", "then"\]\.reduce\(\(h, k\) => withParam\(h, k, null\), location\.hash\)/)
  assert.equal(["sheet", "line", "then"].reduce((h, k) => withParam(h, k, null), LAND), "#/vault/activity")
  assert.equal(deskRedirect(`#/thread/${NOTE}`, "#/vault/activity"), `#/vault/activity?note=${NOTE}`)
  assert.equal(deskRedirect(LAND, "#/feed"), null, "the landing address is the Vault list's own on a wide window")
})

test("the worker's click message opens the line's address in the page", () => {
  const { sw } = fakeWorker()
  const loc = globalThis.location
  globalThis.location = { hash: "#/feed" }
  const stop = listenNoticeClicks(sw)
  sw.emit({ type: "nv-open", href: LAND })
  assert.equal(globalThis.location.hash, LAND)
  stop(); globalThis.location = loc
})

test("sw.js: the line's address reaches an open tab whole, and opens the app there when none is left", async () => {
  const src = readFileSync(new URL("../public/sw.js", import.meta.url), "utf8")
  const handlers = {}, posted = [], opened = []
  let tabs = [{ url: "https://nostrvault.app/vault/#/feed", focus: async () => {}, postMessage: m => posted.push(m) }]
  const self = { addEventListener: (t, f) => { handlers[t] = f }, clients: { matchAll: async () => tabs, openWindow: async u => opened.push(u) }, registration: {} }
  new Function("self", "location", "caches", src)(self, new URL("https://nostrvault.app/vault/sw.js"), {})
  const click = async href => { let p; handlers.notificationclick({ notification: { data: { href }, close() {} }, waitUntil: x => { p = x } }); await p }
  await click(LAND)
  assert.deepEqual(posted, [{ type: "nv-open", href: LAND }])
  tabs = []
  await click(LAND)
  assert.equal(opened.length, 1)
  assert.deepEqual(lineFocus(new URL(opened[0]).hash), { line: reply.id, then: `#/thread/${reply.id}` })
})

test("VaultScreen: the landing is read, searched for LINE_WAIT_MS, outlined, and the row alone loses its dot", () => {
  const src = ["VaultScreen.jsx", "useVaultLineFocus.js"].map(f => readFileSync(new URL(`../src/screens/${f}`, import.meta.url), "utf8")).join("\n")
  assert.match(src, /const focus = useLineFocus\(\{ mode, items, loaded, shown, pick, reveal, setSearching, show: id => \{/)
  assert.match(src, /lineFocus\(location\.hash\)/)
  assert.match(src, /setTimeout\(\(\) => \{ setWant\(null\); openHref\(want\.then\) \}, LINE_WAIT_MS\)/)
  assert.match(src, /unread=\{r\.created_at > unreadSince && !focus\.landed\.has\(r\.id\)\} lit=\{r\.id === focus\.lit\}/)
})
