// The Vault Dashboard in box mode (One Vault W1) over a mock box: the box's status card, the folded Box screen
// sections (box/BoxFold.jsx), In your vault's numbers, Advanced and the box log; unknowns read "—", Move vault to… and
// Update say what the box answered. Rendered through Vite's SSR loader into a small fake DOM. Nothing is sent anywhere.
import test from "node:test"
import assert from "node:assert/strict"
import { fileURLToPath } from "node:url"
import { createServer } from "vite"
import { h, render } from "preact"
import { generateSecretKey, finalizeEvent } from "nostr-tools/pure"

// Just enough DOM for preact to render into and for the test to read text back.
class Node {
  constructor(nodeType, localName) { this.nodeType = nodeType; this.localName = localName; this.childNodes = []; this.parentNode = null; this.style = {}; this.attributes = {} }
  get firstChild() { return this.childNodes[0] ?? null }
  get nextSibling() { const s = this.parentNode?.childNodes; return s ? s[s.indexOf(this) + 1] ?? null : null }
  insertBefore(n, ref) {
    n.parentNode?.removeChild(n)
    const i = ref ? this.childNodes.indexOf(ref) : -1
    i < 0 ? this.childNodes.push(n) : this.childNodes.splice(i, 0, n)
    n.parentNode = this
    return n
  }
  appendChild(n) { return this.insertBefore(n, null) }
  removeChild(n) { this.childNodes.splice(this.childNodes.indexOf(n), 1); n.parentNode = null; return n }
  remove() { this.parentNode?.removeChild(this) }
  setAttribute(k, v) { this.attributes[k] = String(v) }
  removeAttribute(k) { delete this.attributes[k] }
  addEventListener(type, fn) { (this.on ??= {})[type] = fn } // kept, so a test can click
  removeEventListener() {}
  get textContent() { return this.nodeType === 3 ? this.data : this.childNodes.map(c => c.textContent).join("") }
  set textContent(v) { this.childNodes = []; if (v) this.appendChild(document.createTextNode(v)) }
}
globalThis.document = {
  createElement: name => new Node(1, name),
  createElementNS: (_, name) => new Node(1, name),
  createTextNode: data => Object.assign(new Node(3, "#text"), { data: String(data) }),
}

globalThis.confirm = () => true
const root = fileURLToPath(new URL("..", import.meta.url))
const vite = await createServer({ root, configFile: false, logLevel: "silent", appType: "custom", server: { middlewareMode: true, hmr: false, ws: false }, oxc: { jsx: { runtime: "automatic", importSource: "preact" } } })
const { useBoxDashboard, boxStorage } = await vite.ssrLoadModule("/src/box/useBoxDashboard.js")
const { BoxStatusDetails, BoxTrustRanking, BoxDevices, BoxStorage, BoxPublic, BoxUpdate } = await vite.ssrLoadModule("/src/box/BoxFold.jsx")
const { BoxLogView } = await vite.ssrLoadModule("/src/box/BoxLogView.jsx")
const { boxActivityItems, lineLevel } = await vite.ssrLoadModule("/src/box/box-activity.js")
const { boxDashboardRedirect } = await vite.ssrLoadModule("/src/box/mode.js")
const { StatusCard } = await vite.ssrLoadModule("/src/components/dashboard/StatusCard.jsx")
const { AdvancedSection } = await vite.ssrLoadModule("/src/components/dashboard/AdvancedSection.jsx")
const { boxApi } = await vite.ssrLoadModule("/src/box/api.js")
const { mockBox } = await vite.ssrLoadModule("/src/box/mock.js")
test.after(() => vite.close())

const sk = generateSecretKey()
const signer = { signEvent: async t => finalizeEvent(t, sk) }
const tick = (ms = 0) => new Promise(r => setTimeout(r, ms))
const all = (n, out = []) => { if (n.nodeType === 1) out.push(n); n.childNodes.forEach(c => all(c, out)); return out }
// preact's listener reads the event's type and runs on the element.
const fire = (n, name, extra = {}) => {
  // This DOM has no onclick property, so preact listens under "Click" rather than "click".
  const type = Object.keys(n.on ?? {}).find(k => k.toLowerCase() === name)
  if (!type) throw new Error(`no ${name} listener on ${n.localName}`)
  return n.on[type].call(n, { type, currentTarget: n, target: n, preventDefault() {}, stopPropagation() {}, ...extra })
}
const button = (el, label) => all(el).find(n => n.localName === "button" && n.textContent === label)


// The dashboard's box-mode pieces, as VaultDashboard.jsx places them, without the browser vault's sections.
function BoxDashboard({ api }) {
  const box = useBoxDashboard({ signer }, { on: true, api })
  const { usage, media } = boxStorage(box.data.contents)
  return h("div", null,
    h(StatusCard, { box: { status: box.data.status, connections: box.data.connections } }),
    h(BoxStatusDetails, { box }), h(BoxTrustRanking, { box }), h(BoxDevices, { box }),
    h("p", null, `usage ${usage ?? "?"} media ${media?.count ?? "?"}`),
    h(BoxStorage, { box }), h(BoxPublic, { ctx: { signer }, box }),
    h(AdvancedSection, { box: box.data.status?.value ?? null }, h(BoxUpdate, { box })),
    h(BoxLogView, { state: box.data.logs }))
}

const mounted = new Set()
// Unmounted after each test even when it failed, so the box poll's timer never keeps node running.
test.afterEach(() => { for (const el of mounted) render(null, el); mounted.clear() })

async function mount(fetchImpl = mockBox()) {
  const el = document.createElement("div")
  mounted.add(el)
  render(h(BoxDashboard, { api: boxApi({ signer, base: "http://box.test/api/box", fetchImpl }) }), el)
  for (let i = 0; i < 50 && /Asking (the|your) box/.test(el.textContent); i++) await tick(5)
  return el
}

test("status, storage, Your devices and Update all show from the box", async () => {
  const el = await mount()
  const t = el.textContent
  for (const s of ["Status", "Storage", "Vault Mesh", "Update"]) assert.ok(t.includes(s), s)
  assert.match(t, /Your box is running/)
  assert.match(t, /Up 3d 4h · version 1\.0\.0 · 2 connections/)
  assert.ok(!/Closing the tab stops it/.test(t), "no browser-tab wording on a box")
  assert.match(t, /usage 16600000000 media 4210/, "In your vault reads the box's split and media")
  assert.match(t, /blossom: upload failed: disk full/, "the box's own log")
  assert.match(t, /for 3d 4h/)
  assert.match(t, /Version 1\.0\.0/)
  // The box's trust ranking (GET vault-status), with each device by its own name, else its type.
  assert.match(t, /Trust ranking/)
  assert.match(t, /Ranking your web/)
  assert.match(t, /Ring 3 · 411 of 1,980 lists · 37 read this run/)
  assert.match(t, /30,640 people ranked/)
  assert.match(t, /1,840 distant connections at your bar \(55\)/)
  assert.match(t, /LogePhone/)
  assert.match(t, /Took it 3 h ago/)
  assert.match(t, /18\.4 GB of 512 GB/)
  assert.match(t, /\/data/)
  // Your devices is one link to the page (#/devices), counting the box's devices; the list, Remove and Add a device are there.
  const link = all(el).find(n => n.localName === "a" && n.attributes.href === "#/devices")
  assert.ok(link, "a link to Your devices")
  assert.match(link.textContent, /\d+ devices?|Add a device/)
  assert.ok(!button(el, "Remove") && !button(el, "Add a device"), "no device controls on the dashboard")
  assert.doesNotMatch(link.textContent, /\bmesh\b|Approved/i)
  assert.ok(button(el, "Move vault to…"))
  render(null, el)
})

test("Move vault to…: asks for a folder, sends it, says what the box answered", async () => {
  const el = await mount()
  fire(button(el, "Move vault to…"), "click"); await tick()
  const input = all(el).find(n => n.localName === "input"), form = all(el).find(n => n.localName === "form")
  fire(input, "input", { currentTarget: { value: "/mnt/disk/nostr-vault" } }); await tick()
  fire(form, "submit"); await tick(30)
  assert.match(el.textContent, /Moving your vault to \/mnt\/disk\/nostr-vault/)
  render(null, el)
})

// Taps Check for update and waits for the box's answer (the screen asks every 1.5 s while it's checking).
async function checkUpdate(el) {
  fire(button(el, "Check for update"), "click"); await tick(30)
  assert.match(el.textContent, /Checking…/)
  for (let i = 0; i < 100 && /Checking…/.test(el.textContent); i++) await tick(50)
}
const newer = { state: "available", tag: "v1.2.0-linux", page: "https://github.com/btcforplebs/nostr-vault/releases/tag/v1.2.0-linux", version: "1.2.0+77", notes: "Two fixes\n- one", system: "deb", file: "nostr-vault_1.2.0+77_arm64.deb", size: 34e6, command: "curl … && sudo apt install ./nostr-vault_1.2.0+77_arm64.deb" }

test("Update: a newer signed release shows its version, what's new and the command; nothing is asked before the tap", async () => {
  const asked = [], box = mockBox({ update: newer })
  const el = await mount((url, init) => { asked.push(`${init.method} ${new URL(url).pathname}`); return box(url, init) })
  await tick(30)
  assert.ok(!asked.includes("GET /api/box/update/check"), "opening the screen starts no check")
  await checkUpdate(el)
  const t = el.textContent
  assert.match(t, /New versionVersion 1\.2\.0\+77/)
  assert.match(t, /What's newTwo fixes\n- one/)
  assert.equal(all(el).find(n => n.localName === "pre").textContent, newer.command)
  assert.match(t, /the package matches \(34\.0 MB\)/)
  assert.ok(button(el, "Copy command"))
  assert.ok(!asked.includes("POST /api/box/update"), "and installs nothing")
  assert.ok(!/Update started/.test(t))
  render(null, el)
})

test("Update: without good proof there are words and never a command", async () => {
  for (const [state, words] of [["current", /You have the newest version/], ["unsigned", /can't check that it's ours, so it gives no command/], ["badSignature", /Don't install version 1\.2\.0\. Its signature isn't ours/],
    ["badFile", /Don't install version 1\.2\.0\. The package on the release page isn't the one we signed/], ["noPackage", /doesn't know which package this system takes/], ["unreachable", /GitHub didn't answer/]]) {
    const el = await mount(mockBox({ update: { ...newer, state } }))
    await checkUpdate(el)
    assert.match(el.textContent, words, state)
    assert.ok(!all(el).some(n => n.localName === "pre") && !button(el, "Copy command"), `${state}: no command`)
    assert.ok(button(el, "Check for update"), `${state}: can ask again`)
    render(null, el)
  }
})

test("Update: in Docker it says it can't check, with no button, version or command", async () => {
  const el = await mount(mockBox({ update: { ...newer, state: "docker", system: "docker" } }))
  for (let i = 0; i < 100 && !/in Docker/.test(el.textContent); i++) await tick(20) // the answer to opening the screen
  assert.match(el.textContent, /Nostr Vault can't check for updates in Docker yet\./)
  assert.ok(!/New version|1\.2\.0/.test(el.textContent), el.textContent)
  assert.ok(!button(el, "Check for update") && !button(el, "Copy command") && !all(el).some(n => n.localName === "pre"))
  render(null, el)
})

test("Update: a link on the answer that isn't our release page is not used", async () => {
  const el = await mount(mockBox({ update: { ...newer, state: "unsigned", page: "https://evil.example/x" } }))
  await checkUpdate(el)
  assert.equal(all(el).find(n => n.localName === "a" && n.textContent === "Release page").attributes.href, "https://github.com/btcforplebs/nostr-vault/releases")
  render(null, el)
})

test("a refused part says why and the others still show; missing numbers read —", async () => {
  const box = mockBox()
  const fetchImpl = async (url, init) => url.endsWith("/devices") ? new Response("{}", { status: 403 })
    : url.endsWith("/status") ? new Response(JSON.stringify({ version: "1.0.0" }), { status: 200 }) : box(url, init)
  const el = await mount(fetchImpl)
  assert.match(el.textContent, /Only the box's owner can do this/)
  assert.match(el.textContent, /Running/)
  assert.match(el.textContent, /— of —/)
  assert.ok(!/ 0 B/.test(el.textContent), "unknown is never 0")
  assert.match(el.textContent, /\/data/, "storage still shows")
  render(null, el)
})

for (const [store, words] of [["startos", "the StartOS Marketplace"], ["umbrel", "the Umbrel App Store"]]) {
  test(`a box ${store} installed: Move is hidden, Update names ${words}`, async () => {
    const el = await mount(mockBox({ store }))
    assert.ok(!button(el, "Move vault to…"), "no Move on a store box")
    assert.match(el.textContent, /app store manages its disk/)
    assert.ok(!button(el, "Check for update"), "no update button: the store updates it")
    assert.ok(el.textContent.includes(`Updates come from ${words}: update Nostr Vault there.`), el.textContent)
    render(null, el)
  })
}

test("an update answered managed names the store, even when status had no update_via", async () => {
  const box = mockBox({ store: "umbrel" })
  const fetchImpl = async (url, init) => url.endsWith("/status") ? new Response(JSON.stringify({ version: "1.0.0" }), { status: 200 }) : box(url, init)
  const el = await mount(fetchImpl)
  await tick(30)
  assert.match(el.textContent, /Updates come from the Umbrel App Store: update Nostr Vault there\./)
  assert.ok(!button(el, "Check for update"))
  render(null, el)
})

test("a box that doesn't answer says so on the card; a refused log says why and the rest still shows", async () => {
  const box = mockBox()
  const el = await mount(async (url, init) => url.endsWith("/status") ? new Response("{}", { status: 500 })
    : url.includes("/logs") ? new Response("{}", { status: 403 }) : box(url, init))
  assert.match(el.textContent, /Your box isn't answering/)
  assert.match(el.textContent, /Only the box's owner can do this/)
  assert.match(el.textContent, /usage 16600000000/)
  render(null, el)
})

test("box log lines become activity items: problems and heads-ups by their words, keys and paths redacted", () => {
  assert.equal(lineLevel("blossom: upload failed: disk full"), "problem")
  assert.equal(lineLevel("import: retrying relay.example in 30s"), "headsUp")
  assert.equal(lineLevel("box: engine started (pid 41)"), "good")
  const [it] = boxActivityItems([{ seq: 1, at: 1700000000, source: "engine", text: `saved ${"ab".repeat(32)} to /data/vault/blossom` }])
  assert.equal(it.at, 1700000000000)
  assert.equal(it.text, "saved [id] to [path]")
  assert.deepEqual(boxActivityItems(undefined), [])
  // As a real box logs (seen live): Go's date prefix and the engine's colour codes come off, not into "[path]".
  const [real] = boxActivityItems([{ seq: 2, at: 1, source: "engine", text: "2026/11/21 21:07:30 \u001b[32mINFO ✅ WoT initialized\u001b[0m" }])
  assert.equal(real.text, "INFO ✅ WoT initialized")
  assert.equal(boxActivityItems([{ seq: 3, at: 1, source: "engine", text: "\u001b[0m\t" }]).length, 0, "a colour-only line is left out")
})

test("on a box, #/box opens the Vault Dashboard; #/relay is Your devices everywhere; other addresses stay", () => {
  for (const h of ["#/box", "#/box/"]) assert.equal(boxDashboardRedirect(h), "#/vault?sheet=dashboard", h)
  for (const h of ["#/vault", "#/feed", "", "#/relayx", "#/settings/relays", "#/relay", "#/devices"]) assert.equal(boxDashboardRedirect(h), null, h)
})

test("Advanced in box mode: the box's uptime and version, and it runs on the box, not in this tab", () => {
  const sec = AdvancedSection({ box: { uptime: 3 * 86400 + 4 * 3600, version: "1.0.0" } })
  const lines = [sec.props.children].flat(3).filter(Boolean).flatMap(v => [v.props.children].flat(3)).filter(v => v?.props?.title).map(v => `${v.props.title}: ${v.props.value}`)
  assert.deepEqual(lines, ["Running for: 3d 4h", "Version: 1.0.0", "Runs on: Your box"])
  const unknown = AdvancedSection({ box: null })
  const vals = [unknown.props.children].flat(3).filter(Boolean).flatMap(v => [v.props.children].flat(3)).filter(v => v?.props?.title).map(v => v.props.value)
  assert.deepEqual(vals, ["—", "—", "Your box"], "unknown reads —")
})

test("a move shows how far it is, then how it ended; Move vault to… is away meanwhile", async () => {
  const move = { from: "/data/vault", to: "/mnt/ssd/nostr-vault", phase: "copying", copiedBytes: 3.1e9, totalBytes: 12e9, startedAt: 1 }
  const el = await mount(mockBox({ more: { move } }))
  assert.match(el.textContent, /Copying your vault to \/mnt\/ssd\/nostr-vault/)
  assert.match(el.textContent, /3\.1 GB of 12\.0 GB/)
  assert.ok(!button(el, "Move vault to…"))
  const now = Math.floor(Date.now() / 1000)
  const bad = await mount(mockBox({ more: { move: { ...move, phase: "failed", error: "The drive with /mnt/ssd/nostr-vault filled up. Your vault is still in /data/vault.", finishedAt: now } } }))
  assert.match(bad.textContent, /The move didn't work\. The drive with \/mnt\/ssd\/nostr-vault filled up\. Your vault is still in \/data\/vault\./)
  assert.ok(button(bad, "Move vault to…"), "it can be tried again")
  const done = await mount(mockBox({ more: { move: { ...move, phase: "done", finishedAt: now } } }))
  assert.match(done.textContent, /Your vault moved to \/mnt\/ssd\/nostr-vault\./)
  const old = await mount(mockBox({ more: { move: { ...move, phase: "done", finishedAt: now - 2 * 86400 } } }))
  assert.doesNotMatch(old.textContent, /Your vault moved/)
})

test("a red bar says what it means; one that isn't red says nothing", async () => {
  assert.doesNotMatch((await mount()).textContent, /almost full/)
  const el = await mount(mockBox({ more: { disk: { used: 95, total: 100 } } }))
  assert.match(el.textContent, /This drive is almost full\. When it's full, your vault stops working\./)
  assert.doesNotMatch(el.textContent, /memory is almost full/)
})

test("the Flatpak has no Move, and says why without naming a store", async () => {
  const el = await mount(mockBox({ flatpak: true }))
  assert.ok(!button(el, "Move vault to…"))
  assert.match(el.textContent, /it stays in the folder its app gave it/)
  assert.doesNotMatch(el.textContent, /app store/)
})
