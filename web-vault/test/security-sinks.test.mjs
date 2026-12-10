// W3 (RESEARCH NV_XSS_CHECK_2026_12_10): no new raw HTML or script sink in the vault's own code, and no link that
// can run script. Trusted Types (src/security/trusted-types.js) stops one at run time in Chrome; this stops it at
// review time for every browser, and the href guard (src/security/href-guard.js) drops a javascript: link anywhere.
import { test } from "node:test"
import assert from "node:assert/strict"
import fs from "node:fs"
import path from "node:path"
import { h } from "preact"
import { unsafeUrl, scrubVnode } from "../src/security/href-guard.js"
import { ownServiceWorker } from "../src/security/trusted-types.js"

// A link's href once preact's options.vnode hooks have run (importing href-guard.js installed its own).
const renderVnodeHref = (vnode) => vnode.props.href

const root = new URL("..", import.meta.url).pathname
// The vault's own page code. Not napplets/ (each runs in its own sandboxed frame) or src/napplet/spike/ (dev only).
const SKIP = new Set(["napplets", "spike", "node_modules", "dist"])
function files(dir, out = []) {
  for (const e of fs.readdirSync(dir, { withFileTypes: true })) {
    if (SKIP.has(e.name)) continue
    const p = path.join(dir, e.name)
    if (e.isDirectory()) files(p, out)
    else if (/\.(jsx?|mjs)$/.test(e.name)) out.push(p)
  }
  return out
}
const sources = [...files(path.join(root, "src")), path.join(root, "main.jsx"), path.join(root, "boot.jsx")]
// Comments may name a sink; code may not. Strings stay (a sink can't hide in one).
const code = (text) => text.replace(/\/\*[\s\S]*?\*\//g, "").replace(/(^|[^:"'`\\])\/\/.*$/gm, "$1")

const SINKS = [
  [/\.innerHTML\s*=|\.outerHTML\s*=/, "innerHTML/outerHTML"],
  [/insertAdjacentHTML|createContextualFragment/, "insertAdjacentHTML"],
  [/dangerouslySetInnerHTML/, "dangerouslySetInnerHTML"],
  [/document\.write(ln)?\s*\(/, "document.write"],
  [/\beval\s*\(|new\s+Function\s*\(/, "eval / new Function"],
  [/set(Timeout|Interval)\s*\(\s*["'`]/, "string timer"],
  [/setAttribute\(\s*["'](srcdoc|on\w+)["']/i, "setAttribute(srcdoc/on*)"],
]
// The one place each guarded sink may be written, through its Trusted Types policy.
const ALLOWED = [
  [/\.srcdoc\s*=/, "src/napplet/host.js", /\.srcdoc = nappletSrcdoc\(/],
  [/serviceWorker\.register\s*\(/, "main.jsx", /serviceWorker\.register\(serviceWorkerUrl\(/],
  [/new\s+(Shared)?Worker\s*\(/, null, null],
]

test("no raw HTML or script sink in the vault's code", () => {
  const hits = []
  for (const f of sources) {
    const rel = path.relative(root, f)
    const lines = code(fs.readFileSync(f, "utf8")).split("\n")
    lines.forEach((line, i) => {
      for (const [re, what] of SINKS) if (re.test(line)) hits.push(`${rel}:${i + 1} ${what}`)
      for (const [re, only, form] of ALLOWED) {
        if (!re.test(line)) continue
        if (rel !== only || !form.test(line)) hits.push(`${rel}:${i + 1} ${re.source} outside its Trusted Types policy`)
      }
    })
  }
  assert.deepEqual(hits, [], "add a sink only through src/security/trusted-types.js, and list it here")
})

test("the href guard is the first thing boot.jsx loads", () => {
  const boot = code(fs.readFileSync(path.join(root, "boot.jsx"), "utf8"))
  const first = boot.split("\n").find(l => l.startsWith("import "))
  assert.equal(first, 'import "./src/security/href-guard.js"')
})

test("a javascript:, vbscript: or data: link is dropped, however it is spelled", () => {
  for (const bad of ["javascript:alert(1)", "JavaScript:alert(1)", " javascript:x", "\u0000javascript:x", "java\tscript:x", "jav\nascript:x", "vbscript:x", "data:text/html,<b>x</b>"]) {
    assert.ok(unsafeUrl(bad), JSON.stringify(bad))
    assert.equal(renderVnodeHref(h("a", { href: bad }, "x")), undefined, JSON.stringify(bad))
  }
  for (const ok of ["https://a.example/x", "http://a.example", "#/profile/abc", "/vault/", "nostr:npub1x", "lightning:lnbc1", "mailto:a@b.c", "blob:https://x/1", "./sw.js", ""]) {
    assert.equal(unsafeUrl(ok), false, ok)
    assert.equal(renderVnodeHref(h("a", { href: ok }, "x")), ok, ok)
  }
  // Other URL-carrying props, and elements that aren't links keep theirs.
  assert.deepEqual(scrubVnode({ type: "iframe", props: { src: "javascript:x" } }), ["src"])
  assert.deepEqual(scrubVnode({ type: "form", props: { action: "javascript:x" } }), ["action"])
  assert.deepEqual(scrubVnode({ type: "img", props: { src: "data:image/png;base64,AA" } }), [])
})

test("nv-sw takes only this app's own sw.js", () => {
  const base = "https://nostrvault.app/vault/#/feed"
  assert.equal(ownServiceWorker("./sw.js", base), "https://nostrvault.app/vault/sw.js")
  for (const bad of ["https://evil.example/sw.js", "./sw.js?x=1", "./napplet-sw.js.x", "data:text/javascript,1", "javascript:1", "./evil.js"]) assert.equal(ownServiceWorker(bad, base), null, bad)
})
