// index.html's haven.wasm early download, built by vite.config.js (preloadHaven). The wasm is ~6.6 MB gzipped and the app's
// own script only asks for it once it has loaded and run: 285 ms into a cold start, against 45 ms when index.html
// preloaded it with a plain link (NV_HEALTH_F_WEB). Only someone signed in needs it: a guest (src/guest, a shared
// post) must not download 6.6 MB for nothing, and the app's CSP (website/nginx.conf, script-src 'self') runs no inline
// script. So the check is this short script of its own, run before the app's script: the wasm starts once it has
// arrived, one round trip later than a link written into index.html itself would have started it. It is a fetch()
// whose response loadHaven takes, not a preload link: Safari's engine downloaded a preloaded wasm twice (bootScript).
import { createHash } from "node:crypto"
import { SESSION_KEY } from "./src/session.js"

const PUBKEY = /^[0-9a-f]{64}$/
/** index.html's links to the app's own files (appModules): a rel no browser acts on, so nothing is fetched for them. */
export const APP_REL = "nv-app"

/**
 * The check as a script: starts `wasm` (this build's hashed URL) downloading if a session this browser can use is
 * saved, decided exactly as session.js loadSession does. Test: test/nv-preload.test.mjs runs it against loadSession.
 * It fetches the wasm itself and leaves the response for loadHaven (web-relay haven.js wasmResponse) at
 * `__nvHavenWasm`, rather than adding a <link rel=preload>: Safari's engine never hands a preload to the later
 * fetch(), so it downloaded the wasm twice (+4.7 MB on a first load, Tidy's audit 11-20 W5). A fetch is reused the
 * same way by every engine, and starts as early as the link did.
 */
export function bootScript(wasm) {
  return `;(function () {
  try {
    var s = JSON.parse(localStorage.getItem(${JSON.stringify(SESSION_KEY)}) || "null")
    if (!s || !(/${PUBKEY.source}/).test(s.pubkey)) return
    // The absolute URL loadHaven compares against; a failed fetch leaves null, and loadHaven fetches again.
    var u = new URL(${JSON.stringify(wasm)}, document.baseURI).href
    window.__nvHavenWasm = { href: u, res: fetch(u, { credentials: "same-origin" }).catch(function () { return null }) }
    // The app's own scripts (appModules), all at once, as index.html's preload links fetched them before boot.jsx made
    // the app a chunk of its own (NU9): a guest fetches none of them.
    var links = document.querySelectorAll(${JSON.stringify(`link[rel="${APP_REL}"]`)})
    for (var i = 0; i < links.length; i++) {
      if (!/\.js$/.test(links[i].getAttribute("href"))) continue
      var l = document.createElement("link")
      l.rel = "modulepreload"; l.crossOrigin = ""; l.href = links[i].href
      document.head.appendChild(l)
    }
  } catch (e) {}
})()
`
}

/**
 * The build links index.html to the preload script (apply: build; the box build has no haven.wasm of its own).
 * The script's name is the hash of its own source, so a changed check is a new file name rather than a stale one in a
 * cache. Test: test/nv-preload.test.mjs.
 */
export function preloadHaven() {
  let base
  return {
    name: "preload-haven",
    apply: "build",
    configResolved: c => { base = c.base },
    transformIndexHtml: {
      order: "post",
      handler(html, { bundle }) {
        const file = Object.keys(bundle ?? {}).find(f => /(^|\/)haven-[\w-]+\.wasm$/.test(f))
        if (!file) throw new Error("preload-haven: no haven-*.wasm in the build")
        const source = bootScript(base + file)
        const name = `assets/nv-preload-${createHash("sha256").update(source).digest("base64url").slice(0, 8)}.js`
        this.emitFile({ type: "asset", fileName: name, source })
        // First in head, after the app's file links it reads (appFiles), and not deferred: it runs as soon as it is
        // in hand, alongside theme-boot.js, so the app's preloads start one round trip in rather than once the page and
        // its stylesheets are done (a deferred one started them at 525 ms on slow 4G against 174 ms for the boot script,
        // NU9). It is a few hundred bytes, fetched in parallel with theme-boot.js, which already holds the parser.
        return [...appLinks(appFiles(bundle, base)), { tag: "script", attrs: { src: base + name }, injectTo: "head-prepend" }]
      },
    },
  }
}

/** main.jsx's chunk and every chunk it imports statically, and their sheets, as `base`-rooted URLs, from a build's
 *  `bundle`. -> [url] (scripts first) */
export function appFiles(bundle, base) {
  const chunks = Object.values(bundle ?? {}).filter(c => c.type === "chunk")
  const main = chunks.find(c => /(^|[\\/])main\.jsx$/.test(c.facadeModuleId ?? ""))
  if (!main) throw new Error("app-modules: no main.jsx chunk in the build")
  const by = new Map(chunks.map(c => [c.fileName, c])), js = new Set(), css = new Set()
  const walk = name => {
    if (js.has(name)) return
    js.add(name)
    const c = by.get(name)
    for (const f of c?.viteMetadata?.importedCss ?? []) css.add(f)
    for (const i of c?.imports ?? []) walk(i)
  }
  walk(main.fileName)
  return [...js, ...css].map(f => base + f)
}

/** index.html's `<link rel="nv-app">` tags for `files` (appModules). */
export const appLinks = files => files.map(href => ({ tag: "link", attrs: { rel: APP_REL, href }, injectTo: "head-prepend" }))

/**
 * boot.jsx imports main.jsx (the signed-in app) only for someone signed in (NU9), so its files are no longer
 * index.html's preload links. preloadHaven writes them there as `<link rel="nv-app">` instead: no browser fetches them, the
 * boot script above preloads them for someone signed in, and sw.js (precache, prune: every src/href index.html
 * names) keeps them for an offline start. A box build always opens the app: real preload links there. Test:
 * test/boot-split.test.mjs.
 */
export function appModules({ box = false } = {}) {
  let base
  return {
    name: "app-modules",
    apply: "build",
    configResolved: c => { base = c.base },
    transformIndexHtml: {
      order: "post",
      handler(html, { bundle }) {
        // Not a box: preloadHaven writes the links, ahead of the boot script that reads them.
        if (!box) return []
        return appFiles(bundle, base).map(href => href.endsWith(".js")
          ? { tag: "link", attrs: { rel: "modulepreload", crossorigin: true, href }, injectTo: "head" }
          : { tag: "link", attrs: { rel: APP_REL, href }, injectTo: "head" })
      },
    },
  }
}
