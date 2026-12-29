// Every link's href, checked once for all (W3, RESEARCH NV_XSS_CHECK_2026_12_10). Preact, unlike React, doesn't warn
// about a javascript: href, and a link from a note, feed or profile that skipped its http(s) check would still run
// on a page without the CSP. This hook sees each element before it is drawn and drops an href (or an <iframe>/<embed>
// src, or a form action) whose scheme can run script or draw a page of its own: javascript:, vbscript:, data:.
// Everything else passes as it is: https, #/ routes, nostr:, lightning:, mailto:, blob: and relative paths.
// It also drops any .fips address (net/mesh-host.js) a link would open or a picture, video or sound would load by
// itself: the browser would send the name, and the npub in it, to DNS. The page's own address is left alone.
// Imported first by boot.jsx, so it is in place before anything draws. Test: test/security-sinks.test.mjs.
import { meshHost } from "../net/mesh-host.js"
import { options } from "preact"

// The scheme as a browser reads it: leading spaces and control characters, and tabs and newlines anywhere, ignored.
const scheme = (v) => {
  const s = String(v).replace(/^[\u0000-\u0020]+/, "").replace(/[\t\n\r]/g, "")
  const m = /^([a-z][a-z0-9+.-]*):/i.exec(s)
  return m ? m[1].toLowerCase() : ""
}
const BAD = new Set(["javascript", "vbscript", "data"])
/** True when `v` is a URL an href may not carry. */
export const unsafeUrl = (v) => v != null && typeof v !== "boolean" && BAD.has(scheme(v))

const URL_PROPS = { a: ["href"], area: ["href"], iframe: ["src"], embed: ["src"], object: ["data"], form: ["action"], button: ["formAction", "formaction"], base: ["href"] }

const LOADS = ["src", "poster"]
const MESH_PROPS = { a: ["href"], area: ["href"], img: LOADS, video: LOADS, audio: LOADS, source: LOADS, iframe: LOADS }
const awayMesh = (v) => {
  if (typeof v !== "string" || !/\.fips/i.test(v) || !meshHost(v)) return false
  try { return new URL(v).host !== globalThis.location?.host } catch { return true }
}

/** Drops a vnode's .fips addresses (exported for the test). Returns the props it dropped. */
export function scrubMesh(vnode) {
  const keys = typeof vnode?.type === "string" && MESH_PROPS[vnode.type]
  if (!keys || !vnode.props) return []
  const dropped = keys.filter(k => awayMesh(vnode.props[k]))
  for (const k of dropped) vnode.props[k] = undefined
  return dropped
}

/** Drops a vnode's script-running URLs (exported for the test). Returns the props it dropped. */
export function scrubVnode(vnode) {
  const keys = typeof vnode?.type === "string" && URL_PROPS[vnode.type]
  if (!keys || !vnode.props) return []
  const dropped = []
  for (const k of keys) {
    if (!unsafeUrl(vnode.props[k])) continue
    dropped.push(k)
    vnode.props[k] = undefined
  }
  if (dropped.length) console.warn("nv: dropped an unsafe link", vnode.type, dropped.join(","))
  return dropped
}

const prev = options.vnode
options.vnode = (vnode) => {
  scrubVnode(vnode)
  scrubMesh(vnode)
  if (prev) prev(vnode)
}
