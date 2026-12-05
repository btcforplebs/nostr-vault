// A visitor who isn't signed in loaded the whole signed-in app before Welcome could draw: 36 JS files, 547 KB gzipped,
// 2.9 s on slow 4G (NU9, bug+perf board 12-05). boot.jsx now loads main.jsx only for someone signed in; a guest gets
// Welcome alone first. These tests read the source graph (static imports) the way the bundler splits it.
import test from "node:test"
import assert from "node:assert/strict"
import vm from "node:vm"
import fs from "node:fs"
import path from "node:path"
import { fileURLToPath } from "node:url"
import { appFiles, appModules, bootScript, APP_REL } from "../nv-preload.js"

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..")
const read = f => fs.readFileSync(path.join(root, f), "utf8")

/** Every file reached from `entry` by static imports (import() is a chunk of its own and is not followed). */
function staticGraph(entry) {
  const seen = new Set()
  const visit = f => {
    if (seen.has(f) || !fs.existsSync(f)) return
    seen.add(f)
    const src = fs.readFileSync(f, "utf8")
    for (const m of src.matchAll(/^\s*import\s+(?:[^"'();]*?\s+from\s+)?["'](\.[^"']+)["']/gm)) {
      const r = path.resolve(path.dirname(f), m[1])
      for (const c of [r, `${r}.js`, `${r}.jsx`]) if (fs.existsSync(c) && fs.statSync(c).isFile()) { visit(c); break }
    }
  }
  visit(path.join(root, entry))
  return [...seen].map(f => path.relative(root, f))
}

test("index.html starts boot.jsx, which imports the app only by import()", () => {
  assert.match(read("index.html"), /<script type="module" src="\.\/boot\.jsx"><\/script>/)
  const boot = read("boot.jsx")
  assert.doesNotMatch(boot, /^import [^\n]*main\.jsx/m, "never a static import of the app")
  assert.match(boot, /if \(loadSession\(\) \|\| BOX\) app\(\)\.then\(m => m\.start\(\)\)/)
  assert.match(read("main.jsx"), /\nexport function start\(signedIn = null\) \{/)
})

test("what Welcome needs reaches neither the app, the relay pool nor the signature check", () => {
  const graph = [...staticGraph("boot.jsx"), ...staticGraph("src/guest/guest-boot.jsx")]
  for (const f of ["main.jsx", "src/net/pool.js", "src/guest/GuestApp.jsx", "src/screens/WelcomeBrowse.jsx", "src/net/search.js", "src/components/PersonRow.jsx"])
    assert.ok(!graph.includes(f), `${f} is in Welcome's boot graph`)
  assert.ok(graph.includes("src/screens/WelcomeScreen.jsx"), "the walk itself works")
  // The check can fail: the app's own graph does reach the pool.
  assert.ok(staticGraph("main.jsx").includes("src/net/pool.js"))
})

test("a sign-in on the guest screens hands main.jsx the signer it made", () => {
  const guest = read("src/guest/guest-boot.jsx")
  assert.match(guest, /const onSignedIn = signedIn => app\(\)\.then\(m => \{ render\(null, el\); m\.start\(signedIn\) \}\)/)
  const main = read("main.jsx")
  assert.match(main, /handed && handed\.session\.pubkey === session\?\.pubkey \? handed\.signer : null/)
  assert.match(main, /saveSession\(signedIn\.session\)/)
})

const chunk = (fileName, more = {}) => ({ type: "chunk", fileName, ...more })
const BUNDLE = {
  "assets/boot-1.js": chunk("assets/boot-1.js", { facadeModuleId: "/w/boot.jsx", imports: ["assets/rt-1.js"] }),
  "assets/main-1.js": chunk("assets/main-1.js", { facadeModuleId: "/w/main.jsx", imports: ["assets/rt-1.js", "assets/feed-1.js"], viteMetadata: { importedCss: new Set(["assets/main-1.css"]) } }),
  "assets/feed-1.js": chunk("assets/feed-1.js", { imports: ["assets/rt-1.js"] }),
  "assets/rt-1.js": chunk("assets/rt-1.js"),
  "assets/vault-1.js": chunk("assets/vault-1.js", { facadeModuleId: "/w/src/screens/VaultScreen.jsx", isDynamicEntry: true }),
}

test("the app's files are main.jsx's chunk and what it imports statically, never a lazy screen", () => {
  assert.deepEqual(appFiles(BUNDLE, "/vault/"), ["/vault/assets/main-1.js", "/vault/assets/rt-1.js", "/vault/assets/feed-1.js", "/vault/assets/main-1.css"])
  assert.throws(() => appFiles({}, "/vault/"), /no main\.jsx chunk/)
})

test("a box build always opens the app: real preload links; the site build leaves them to the boot script", () => {
  const box = appModules({ box: true }), site = appModules()
  box.configResolved({ base: "/" }); site.configResolved({ base: "/vault/" })
  const tags = box.transformIndexHtml.handler("", { bundle: BUNDLE })
  assert.deepEqual(tags.filter(t => t.attrs.rel === "modulepreload").map(t => t.attrs.href), ["/assets/main-1.js", "/assets/rt-1.js", "/assets/feed-1.js"])
  assert.deepEqual(site.transformIndexHtml.handler("", { bundle: BUNDLE }), [])
})

/** Runs the boot script against a page holding `hrefs` as nv-app links. -> the modulepreload links it added */
function preloads(stored, hrefs) {
  const added = []
  const links = hrefs.map(h => ({ href: `https://nostrvault.app${h}`, getAttribute: () => h }))
  const document = {
    baseURI: "https://nostrvault.app/vault/",
    querySelectorAll: sel => (sel === `link[rel="${APP_REL}"]` ? links : []),
    createElement: () => ({}),
    head: { appendChild: l => added.push(l) },
  }
  const localStorage = { getItem: k => (k in stored ? stored[k] : null) }
  vm.runInNewContext(bootScript("/vault/assets/haven-1.wasm"), { localStorage, window: {}, fetch: () => Promise.resolve({ ok: true }), URL, document })
  return added
}

test("signed in, the boot script preloads the app's scripts (not its sheets); a guest preloads nothing", () => {
  const hrefs = ["/vault/assets/main-1.js", "/vault/assets/rt-1.js", "/vault/assets/main-1.css"]
  const signed = preloads({ "nv-session": JSON.stringify({ pubkey: "a".repeat(64), method: "readonly" }) }, hrefs)
  assert.deepEqual(signed.map(l => [l.rel, l.href, l.crossOrigin]), [
    ["modulepreload", "https://nostrvault.app/vault/assets/main-1.js", ""],
    ["modulepreload", "https://nostrvault.app/vault/assets/rt-1.js", ""],
  ])
  assert.deepEqual(preloads({}, hrefs), [])
})

test("the offline shell still holds the app: sw.js keeps every src/href index.html names, nv-app links included", () => {
  const sw = read("public/sw.js")
  assert.match(sw, /for \(const \[, , v\] of html\.matchAll\(\/\\s\(src\|href\)=\["'\]\(\[\^"'\]\+\)\["'\]\/g\)\)/)
})
