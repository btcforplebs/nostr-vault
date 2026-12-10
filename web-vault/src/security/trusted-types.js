// The vault's two Trusted Types policies (headers.js TRUSTED_TYPES). With the CSP's require-trusted-types-for, a
// plain string handed to an HTML or script-URL sink throws, so these are the only ways in:
//  - nv-napplet: the napplet frame's srcdoc, and only what buildSrcdoc makes (the napplet behind its own CSP <meta>).
//  - nv-sw: the service worker's URL, only this app's own sw.js.
// A browser without Trusted Types gets the plain string, as before.
import { buildSrcdoc } from "../napplet/srcdoc.js"
import { TT_NAPPLET, TT_SW } from "./headers.js"

const tt = globalThis.trustedTypes
const napplet = tt?.createPolicy(TT_NAPPLET, { createHTML: (_, html, bootstrap, csp, extra) => buildSrcdoc(html, bootstrap, csp, extra) })

/** `url` resolved against the page, if it is this app's own sw.js; else null. */
export function ownServiceWorker(url, base = globalThis.location?.href) {
  try {
    const u = new URL(url, base)
    return u.origin === new URL(base).origin && /\/sw\.js$/.test(u.pathname) && !u.search && !u.hash ? u.href : null
  } catch { return null }
}
const sw = tt?.createPolicy(TT_SW, {
  createScriptURL: (url) => {
    const ok = ownServiceWorker(url)
    if (!ok) throw new TypeError(`${TT_SW}: not this app's service worker: ${url}`)
    return ok
  },
})

/** The napplet frame's srcdoc (buildSrcdoc's arguments), as TrustedHTML where the browser has it. */
export const nappletSrcdoc = (html, bootstrap, csp, extra = "") =>
  napplet ? napplet.createHTML("", html, bootstrap, csp, extra) : buildSrcdoc(html, bootstrap, csp, extra)

/** The app's service worker URL for navigator.serviceWorker.register. */
export function serviceWorkerUrl(url) {
  if (sw) return sw.createScriptURL(url)
  const ok = ownServiceWorker(url)
  if (!ok) throw new TypeError(`not this app's service worker: ${url}`)
  return url
}
