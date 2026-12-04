// The public group page, nostrvault.app/g/<naddr | host'id>[?code=]: what Share group and Share invite link to (one-tap
// join, RESEARCH/NV_ONE_TAP_JOIN_2026_12_04.md §2). Drawn on the server like the profile page, so it opens signed out
// and unfurls in chats. It runs no script. Its buttons: "Open in Nostr Vault" (nostrvault://group?ref=…, the apps
// open the group's preview), "Open on the web" (/vault/#/group/<key>, the same preview in the web app), and the site.
// Opening the page joins nothing: Join is a tap on the preview.
//
// The name, photo and about come from the group relay's kind 39000, and only when the link's naddr names the relay's
// key and the event is signed by it. A `host'id` link (no key known) shows the group's id and the buttons, nothing
// read from the relay as fact.
// This file is the pure half; loadGroup is the read.
import { decode } from "nostr-tools/nip19"
import { verifyEvent } from "nostr-tools/pure"
import { canonicalId, groupInfo, parseGroupRef } from "../src/net/group-ref.js"
import { groupAppLink, groupPageHash, groupShareUrl } from "../src/net/group-link.js"
import { SITE, esc, httpsUrl, page } from "./page.js"
import { safeRelay } from "./fetch.js"

const HEX64 = /^[0-9a-f]{64}$/
const ABOUT_LIMIT = 600
const MAX_CODE = 64

/** The group a /g/ address names. `raw`: the path part, still percent-encoded; `code` from ?code=.
 *  -> { ref, relayPk, code, relay (safe to dial, or null) } | null. The relay rules are the apps' (no mesh, no
 *  loopback, wss only) plus the server's own (no IP literals or local names: it dials it). */
export function parseGroupTarget(raw, code = "") {
  let token
  try { token = decodeURIComponent(String(raw ?? "")) } catch { return null }
  token = token.trim().replace(/^nostr:/i, "")
  const r = parseGroupRef(token)
  if (!r.ref) return null
  let relayPk = ""
  if (/^naddr1/i.test(token)) { try { const pk = decode(token.toLowerCase()).data.pubkey; if (HEX64.test(pk)) relayPk = pk } catch {} }
  const c = String(code ?? "").trim()
  return { ref: r.ref, relayPk, code: /^[A-Za-z0-9_-]{1,64}$/.test(c) && c.length <= MAX_CODE ? c : "", relay: safeRelay(r.ref.relay) }
}

/** The 39000 the page believes: this group's, signed by the key the link names. -> fields or null. */
export function groupFields(ev, target) {
  if (!ev || !target.relayPk || ev.pubkey !== target.relayPk || !verifyEvent(ev)) return null
  const info = groupInfo(ev, target.ref)
  if (!info) return null
  const about = info.about.trim()
  return {
    name: info.name, picture: httpsUrl(info.picture), isClosed: info.isClosed, isPrivate: info.isPrivate,
    about: about.length > ABOUT_LIMIT ? `${about.slice(0, ABOUT_LIMIT - 1).trimEnd()}…` : about,
  }
}

/** -> the newest believable 39000, or null. `query(relays, filter, opts)` is the service's page read. */
export async function loadGroup(target, query) {
  if (!target.relay || !target.relayPk) return null
  const evs = await query([target.relay], { kinds: [39000], authors: [target.relayPk], "#d": [target.ref.id], limit: 3 }, { maxWait: 2500 })
  return evs.filter(ev => groupFields(ev, target)).sort((a, b) => b.created_at - a.created_at)[0] ?? null
}

/** The whole page. `metadata`: the 39000 loadGroup found, or null (the page still works: its buttons open the group). */
export function renderGroup({ target, metadata }) {
  const f = groupFields(metadata, target)
  const name = f?.name ?? target.ref.id
  const url = groupShareUrl(target.ref, target.relayPk, target.code)
  const flags = f ? [f.isClosed ? "Closed group" : "Open group", f.isPrivate ? "Private" : ""].filter(Boolean).join(" · ") : ""
  const meta = {
    title: `${name} · a group on Nostr`,
    description: f?.about || `Join ${name} in Nostr Vault.`,
    image: f?.picture ?? `${SITE}/assets/og-image.jpg`,
    imageIsMedia: false,
    url, type: "website",
  }
  const face = f?.picture
    ? `<img class="av" src="${esc(f.picture)}" alt="" width="96" height="96" referrerpolicy="no-referrer">`
    : `<span class="av av-none" aria-hidden="true">${esc([...name][0]?.toUpperCase() ?? "#")}</span>`
  const body = `
<article class="post group">
  <div class="who">
    ${face}
    <h1>${esc(name)}</h1>
    ${flags ? `<p class="flags">${esc(flags)}</p>` : ""}
    <p class="gid">${esc(canonicalId(target.ref))}</p>
  </div>
  ${f?.about ? `<p class="about">${esc(f.about)}</p>` : ""}
  ${target.code ? `<p class="code">Invite code: <strong>${esc(target.code)}</strong></p>` : ""}
</article>
<div class="join">
  <p><strong>Join ${esc(name)}.</strong> Open it in Nostr Vault: you'll see the group first and join with one tap.</p>
  <div class="open">
    <a class="btn primary" href="${esc(groupAppLink(target.ref, target.relayPk, target.code))}">Open in Nostr Vault</a>
    <a class="btn" href="/vault/${esc(groupPageHash(target.ref, target.code))}">Open on the web</a>
    <a class="btn" href="/">Get Nostr Vault</a>
  </div>
</div>`
  return page({ meta, body, css: CSS, noindex: !!target.code })
}

/** The page for an address that isn't a group. */
export function renderGroupMissing({ code }) {
  const body = `
<article class="post missing">
  <h1>That isn't a group link</h1>
  <p>A group link ends in naddr1… or the group's host'id.</p>
</article>
<div class="open"><a class="btn primary" href="/">Get Nostr Vault</a></div>`
  return page({
    meta: { title: "Group not found · Nostr Vault", description: "A group on Nostr, shared from Nostr Vault.", image: `${SITE}/assets/og-image.jpg`, url: `${SITE}/g/${encodeURIComponent(code)}`, type: "website" },
    body, noindex: true,
  })
}

const CSS = `
.group{padding:0;overflow:hidden}
.who{display:flex;flex-direction:column;align-items:center;text-align:center;padding:20px 20px 0}
.who .av{width:96px;height:96px;border-radius:24px;font-size:38px}
.who h1{font-size:24px;line-height:1.2;letter-spacing:-.01em;margin:12px 0 2px;overflow-wrap:anywhere}
.flags{color:var(--dim);font-size:14px}
.gid{color:var(--dim);font:12px/1.4 ui-monospace,Menlo,monospace;margin-top:6px;overflow-wrap:anywhere;user-select:all}
.about{white-space:pre-wrap;overflow-wrap:anywhere;padding:14px 20px 0;text-align:center;font-size:16px}
.code{text-align:center;padding:14px 20px 0;font-size:16px}
.code strong{font-family:ui-monospace,Menlo,monospace;user-select:all}
.group>:last-child{padding-bottom:20px}
`
