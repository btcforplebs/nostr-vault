// The vault's security headers, in one place. Every host of the built app sends these:
//  - nostrvault.app: website/nginx.conf. nginx can't read this file, so test/security-headers.test.mjs checks that
//    its /vault/ and loader lines are these exact strings.
//  - the box and NV for Linux: haven-go box.WebApp reads the nv-headers.json that the build writes from
//    hostHeaders() (vite.config.js). havend won't serve a web app that is missing the file.
//  - any other host: index.html carries the same policy as a <meta> (vite.config.js fills %NV_CSP%). A <meta> can't
//    carry frame-ancestors, so the headers still matter for that one.
//  - server.mjs (local) reads the same nv-headers.json.
// Why the policy says what it says: website/nginx.conf (Tron's web Vault review), RESEARCH NV_XSS_CHECK_2026_12_10.
import { loaderCsp, LOADER_FILE, nappletOriginHeaders, NAPPLET_SELF, NAPPLET_VAULT } from "../napplet/csp.js"

/** The two Trusted Types policies the vault creates (trusted-types.js). No other name may be made. */
export const TT_NAPPLET = "nv-napplet"
export const TT_SW = "nv-sw"
/** Only TrustedHTML / TrustedScriptURL reach a script or HTML sink (innerHTML, srcdoc, a worker's URL). */
export const TRUSTED_TYPES = `require-trusted-types-for 'script'; trusted-types ${TT_NAPPLET} ${TT_SW}`

/**
 * The web app's Content-Security-Policy.
 * `box`: the box and NV for Linux build. That page is plain http on the home network, and it may open relays and
 * media there (ws://, http://), which the site, an https page, never may. Scripts follow the same rules on both.
 * `meta`: for index.html's <meta>, which leaves out frame-ancestors (the browser ignores it there).
 * `trusted`: Trusted Types on. Off only for vite dev, whose error overlay writes innerHTML.
 * `nappletHost`: the build's NV_NAPPLET_HOST, where each napplet gets its own origin (src/napplet/origin.js), so the
 * app may frame https://*.<host>. `http://*.localhost:*` is always there for the app opened at localhost or 127.0.0.1,
 * whose napplets run on n-<id>.localhost on its port. A page that isn't on localhost never makes such a frame
 * (nappletOrigin is null there), and the source stays a loopback name, so it reaches only this machine.
 */
export function vaultCsp({ box = false, meta = false, trusted = true, nappletHost = "" } = {}) {
  const http = box ? " http:" : ""
  return [
    "default-src 'self'",
    "script-src 'self' 'wasm-unsafe-eval'",
    "style-src 'self' 'unsafe-inline'",
    `img-src 'self' https: data: blob:${http}`,
    `media-src 'self' https: blob:${http}`,
    `connect-src 'self' https: wss: http://*.onion${box ? " http: ws:" : ""}`,
    `frame-src 'self' http://*.localhost:*${nappletHost ? ` https://*.${nappletHost}` : ""}`,
    "worker-src 'self'",
    "object-src 'none'",
    "base-uri 'none'",
    "form-action 'self'",
    ...(meta ? [] : ["frame-ancestors 'self'"]),
    ...(trusted ? [TRUSTED_TYPES] : []),
  ].join("; ")
}

/** The file the build writes next to index.html for hosts that serve dist/ as it is (haven-go box.WebApp). */
export const HEADERS_FILE = "nv-headers.json"

/** Headers for every response of the web app, and a file's own on top (the napplet loader's own policy).
 *  `napplet`: for a request on a napplet origin (Host n-<id>.localhost:PORT, src/napplet/origin.js), which gets only
 *  these two files and only their headers, as server.mjs sends them. {{self}} and {{vault}} are the request's own
 *  origin and the vault origins that may frame it; havend fills them in (haven-go box/web_headers.go). */
export const hostHeaders = ({ box = false, nappletHost = "", base = box ? "/" : "/vault/" } = {}) => ({
  headers: {
    "Content-Security-Policy": vaultCsp({ box, nappletHost }),
    "X-Frame-Options": "SAMEORIGIN",
    "X-Content-Type-Options": "nosniff",
    "Referrer-Policy": "no-referrer",
  },
  files: { [LOADER_FILE]: { "Content-Security-Policy": loaderCsp() } },
  napplet: { base, files: nappletOriginHeaders({ self: NAPPLET_SELF, vault: NAPPLET_VAULT, base }) },
})
