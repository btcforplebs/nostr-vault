// An outside (third-party) napplet could draw a fake PIN or key box inside its frame (audit 2026-12-18, host.js). The
// shell puts its own strip above every outside frame, as the frame's sibling (so the napplet can't cover or restyle
// it), and takes it away with the frame. Our own napplets get no strip. And no napplet of ours ever asks for a secret:
// the key, its password and sign-in stay on the vault's own screens.
import test from "node:test"
import assert from "node:assert/strict"
import fs from "node:fs"
import path from "node:path"
import { registerHooks } from "node:module"

// host.js pulls in vite's ?raw imports (the shim prelude): empty strings here.
registerHooks({ resolve: (spec, ctx, next) => spec.endsWith("?raw") ? { url: "data:text/javascript,export default ''", shortCircuit: true } : next(spec, ctx) })

// The least DOM mountNapplet touches: elements with attributes and remove(), a container, window listeners.
function fakeDom() {
  const el = (tag) => {
    const e = { tag, attrs: {}, parent: null, textContent: "", className: "", setAttribute(k, v) { e.attrs[k] = String(v) },
      addEventListener() {}, remove() { if (e.parent) e.parent.children.splice(e.parent.children.indexOf(e), 1); e.parent = null } }
    return e
  }
  const container = { children: [], appendChild(c) { c.parent = container; container.children.push(c); return c } }
  globalThis.document = { createElement: el, baseURI: "https://nostrvault.app/vault/" }
  globalThis.window = { addEventListener() {}, removeEventListener() {} }
  return container
}

const { mountNapplet, OUTSIDE_STRIP } = await import("../src/napplet/host.js")
const { openNapplet } = await import("../src/napplet/runtime.js")
const HTML = "<!doctype html><html><head></head><body>hi</body></html>"
const LOADER = "https://nostrvault.app/vault/napplet-frame.html"

test("the strip's words", () => {
  assert.equal(OUTSIDE_STRIP, "Third-party app, not Nostr Vault. Never enter your PIN or key here.")
})

test("an outside napplet: the shell's strip sits above its frame, outside it, and goes with it", async () => {
  const container = fakeDom()
  const m = await mountNapplet({ html: HTML, dTag: "x", domains: ["shell"], handlers: {}, container, loader: LOADER, origin: "https://abc.napplet.example", outside: true })
  assert.deepEqual(container.children.map(c => c.tag), ["div", "iframe"])
  const [strip, frame] = container.children
  assert.equal(strip.textContent, OUTSIDE_STRIP)
  assert.equal(strip.className, "napplet-outside")
  assert.equal(strip.attrs.role, "note")
  assert.equal(frame, m.frame)
  m.close()
  assert.deepEqual(container.children, [])
})

test("our own napplet: no strip", async () => {
  const container = fakeDom()
  const m = await mountNapplet({ html: HTML, dTag: "x", domains: ["shell"], handlers: {}, container })
  assert.deepEqual(container.children.map(c => c.tag), ["iframe"])
  m.close()
})

test("openNapplet: outside gets the strip, first-party doesn't", async () => {
  const deps = () => ({ bus: { forget() {} } })
  const grants = new Map()
  let container = fakeDom()
  const out = await openNapplet({ html: HTML, name: "x", container, grants, consent: async ({ domains }) => ({ domains }), makeDeps: deps, loader: LOADER, origin: "https://abc.napplet.example" })
  assert.equal(container.children[0].textContent, OUTSIDE_STRIP)
  out.mounted.close()
  container = fakeDom()
  const ours = await openNapplet({ html: HTML, name: "x", firstParty: true, container, grants, makeDeps: deps, loader: LOADER, origin: "https://abc.napplet.example" })
  assert.deepEqual(container.children.map(c => c.tag), ["iframe"])
  ours.mounted.close()
})

test("no napplet of ours asks for a password, PIN or secret key; those stay on the vault's own screens", () => {
  const dir = new URL("../napplets/", import.meta.url).pathname
  for (const name of fs.readdirSync(dir)) {
    const f = path.join(dir, name, "index.html")
    if (!fs.existsSync(f)) continue
    const s = fs.readFileSync(f, "utf8")
    assert.doesNotMatch(s, /type\s*=\s*["']?password|["']password["']|\bnsec1|ncryptsec|\bPIN\b/i, `${name}/index.html`)
  }
  for (const f of fs.readdirSync(new URL("../src/napplet/", import.meta.url).pathname).filter(f => /\.jsx?$/.test(f))) {
    const s = fs.readFileSync(new URL(`../src/napplet/${f}`, import.meta.url), "utf8")
    assert.doesNotMatch(s, /RevealKey|LockedKeySignIn|KeyCard|type="password"/, f)
  }
})
