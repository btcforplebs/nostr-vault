// Nostr Vault on the web. Haven (haven.wasm) and the FIPS relay code are imported from ../web-relay, not copied:
// build web-relay's wasm first (../web-relay/tools/build-haven-wasm.sh) and `npm ci` there for the @fips packages.
import { execSync } from "node:child_process"
import { precompress } from "../web-relay/vite.config.js"
import { preloadHaven, appModules } from "./nv-preload.js"
import { readFileSync } from "node:fs"
import { loaderCsp, LOADER_FILE, nappletOriginFile } from "./src/napplet/csp.js"
import { nappletParentHost } from "./src/napplet/origin.js"
import { vaultCsp, hostHeaders, HEADERS_FILE } from "./src/security/headers.js"

// The commit About shows: NV_COMMIT from the site build (website/Dockerfile, set by deploy.sh; the image has no .git),
// else this checkout's own, else none.
const commit = process.env.NV_COMMIT || (() => {
  try { return execSync("git rev-parse --short=12 HEAD", { stdio: ["ignore", "pipe", "ignore"] }).toString().trim() } catch { return "" }
})()

// NV_BOX=1: the build NV for Linux serves at its own root, its vault the box on the same origin (src/box/mode.js).
const box = process.env.NV_BOX === "1"
// The desktop layout's napplets (plan step 11, src/napplet/flag.js): off in every build, the site's and NV for Linux's
// (Logen 2026-12-10: napplets dropped for now, revisited later; the box build since 2026-11-20). The code stays.
// NV_DESK_NAPPLETS=1 turns them on for a test build only; nothing in the UI does.
// NV_RANK_FIXTURES=1: a test build that lets a headless check hand the globe a rank copy (src/net/rank-copy-store.js).
// Off in every real build, where that code is left out.
const rankFixtures = process.env.NV_RANK_FIXTURES === "1"
const deskNapplets = process.env.NV_DESK_NAPPLETS === "1"

// The napplet loader gets its own CSP in dev, as nginx sends it on the site (src/napplet/csp.js): the shell's
// script-src 'self' would stop every napplet's inline script.
const nappletLoaderCsp = () => ({
  name: "nv-napplet-loader-csp",
  configureServer(server) {
    server.middlewares.use((req, res, next) => {
      const pathname = new URL(req.url, "http://x").pathname
      // A napplet's own origin (n-<id>.localhost, src/napplet/origin.js): its loader and service worker, nothing else.
      const parentHost = nappletParentHost(req.headers.host)
      if (parentHost) {
        const hit = nappletOriginFile(pathname, { host: req.headers.host, vaultHosts: vaultHostsFor(parentHost) })
        if (!hit) { res.statusCode = 404; return res.end() }
        for (const [k, v] of Object.entries(hit.headers)) res.setHeader(k, v)
        res.setHeader("Content-Type", hit.type)
        return res.end(readFileSync(new URL(`./public/${hit.file}`, import.meta.url)))
      }
      if (pathname.endsWith(`/${LOADER_FILE}`)) res.setHeader("Content-Security-Policy", loaderCsp())
      next()
    })
  },
})

// The vault's CSP from its one source (src/security/headers.js): index.html's <meta> (%NV_CSP%), and in a build the
// nv-headers.json that haven-go box.WebApp and server.mjs send as headers. Dev leaves Trusted Types out: vite's error
// overlay writes innerHTML.
const vaultHeaders = ({ box }) => {
  const nappletHost = process.env.NV_NAPPLET_HOST || ""
  let dev = false
  return {
    name: "nv-security-headers",
    configResolved: c => { dev = c.command === "serve" },
    transformIndexHtml: {
      order: "pre",
      handler(html) {
        if (!html.includes("%NV_CSP%")) throw new Error("nv-security-headers: index.html has no %NV_CSP% <meta>")
        return html.replace("%NV_CSP%", vaultCsp({ box, nappletHost, meta: true, trusted: !dev }))
      },
    },
    generateBundle() {
      this.emitFile({ type: "asset", fileName: HEADERS_FILE, source: JSON.stringify(hostHeaders({ box, nappletHost }), null, 2) + "\n" })
    },
  }
}

// The vault origins that may frame a napplet origin's loader: its parent host, and on this machine 127.0.0.1 too.
export const vaultHostsFor = (parentHost) => parentHost.startsWith("localhost") ? [parentHost, parentHost.replace(/^localhost/, "127.0.0.1")] : [parentHost]

export default {
  base: box ? "/" : "/vault/",
  build: { outDir: "dist", emptyOutDir: true, target: "es2022" },
  esbuild: { jsx: "automatic", jsxImportSource: "preact" },
  resolve: { dedupe: ["nostr-tools", "preact"] },
  define: { __NV_COMMIT__: JSON.stringify(commit), __NV_BOX__: JSON.stringify(box), __NV_DESK_NAPPLETS__: JSON.stringify(deskNapplets), __NV_RANK_FIXTURES__: JSON.stringify(rankFixtures), __NV_NAPPLET_HOST__: JSON.stringify(process.env.NV_NAPPLET_HOST || "") },
  server: { fs: { allow: [".."] } },
  plugins: [precompress(), nappletLoaderCsp(), vaultHeaders({ box }), appModules({ box }), ...(box ? [] : [preloadHaven()])], // haven.wasm's preload: index.html, for someone signed in
}
