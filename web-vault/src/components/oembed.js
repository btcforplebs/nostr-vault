// Link previews for the few video sites whose oEmbed answers a browser (CORS open), so a YouTube or Vimeo link shows
// its thumbnail and title instead of the bare domain (RESEARCH/NV_LINK_PREVIEWS_2026_12_07.md). Only the providers in
// PROVIDERS are asked; each one's CORS was checked before it was added (2026-12-07: youtube.com/oembed echoes the
// Origin, vimeo.com/api/oembed.json sends "*"). No cookies and no referrer go with the ask.
import { cappedJson } from "../net/capped-body.js"

const ID11 = /^[A-Za-z0-9_-]{11}$/
const YT_HOSTS = new Set(["youtube.com", "www.youtube.com", "m.youtube.com", "music.youtube.com", "youtube-nocookie.com", "www.youtube-nocookie.com"])

const parse = url => { try { const u = new URL(String(url ?? "").trim()); return u.protocol === "https:" ? u : null } catch { return null } }

/** A YouTube link's video: { id, short } or null. Hosts: youtube.com (www., m., music.), youtu.be, youtube-nocookie.com.
 *  Paths: watch?v=, /shorts/, /live/, /embed/, youtu.be/<id>. The ID is 11 characters of [A-Za-z0-9_-]. */
export function youTubeVideo(url) {
  const u = parse(url)
  if (!u) return null
  const host = u.hostname.toLowerCase(), seg = u.pathname.split("/").filter(Boolean)
  let id = null, short = false
  if (host === "youtu.be") id = seg[0]
  else if (YT_HOSTS.has(host)) {
    if (seg[0] === "watch") id = u.searchParams.get("v")
    else if (["shorts", "live", "embed"].includes(seg[0])) { id = seg[1]; short = seg[0] === "shorts" }
  }
  return id && ID11.test(id) ? { id, short } : null
}

/** The thumbnail, built from the ID with no lookup: mqdefault is 320×180, a true 16:9 with no black bars. */
export const youTubeThumb = id => `https://i.ytimg.com/vi/${id}/mqdefault.jpg`

/** A Vimeo video's numeric ID (vimeo.com/<id>, vimeo.com/channels/x/<id>, player.vimeo.com/video/<id>), or null. */
export function vimeoVideo(url) {
  const u = parse(url)
  if (!u) return null
  const host = u.hostname.toLowerCase()
  if (!["vimeo.com", "www.vimeo.com", "player.vimeo.com"].includes(host)) return null
  const id = u.pathname.split("/").filter(Boolean).find(s => /^\d{6,12}$/.test(s))
  return id ? { id } : null
}

const MAX_TEXT = 300
const text = s => { const t = typeof s === "string" ? s.replace(/\s+/g, " ").trim() : ""; return t ? t.slice(0, MAX_TEXT) : null }
const httpsImage = s => { const u = parse(s); return u ? u.href : null }

/** The allowlist. `match` -> a key or null; `ask` -> the oEmbed URL; `fallback` -> the card when the ask fails. */
export const PROVIDERS = [
  {
    name: "YouTube",
    match: youTubeVideo,
    ask: v => `https://www.youtube.com/oembed?url=${encodeURIComponent(`https://www.youtube.com/watch?v=${v.id}`)}&format=json`,
    card: (v, o) => ({
      title: text(o?.title) ?? "YouTube",
      description: text(o?.author_name),
      image: youTubeThumb(v.id),
      siteName: v.short ? "YouTube Shorts" : "YouTube",
      video: true,
    }),
  },
  {
    name: "Vimeo",
    match: vimeoVideo,
    ask: v => `https://vimeo.com/api/oembed.json?url=${encodeURIComponent(`https://vimeo.com/${v.id}`)}`,
    card: (v, o) => o?.title ? { title: text(o.title), description: text(o.author_name), image: httpsImage(o.thumbnail_url), siteName: "Vimeo", video: true } : null,
  },
]

/** The allowlisted provider for a link, with what it matched, or null. */
export function oembedFor(url) {
  for (const p of PROVIDERS) { const v = p.match(url); if (v) return { provider: p, v } }
  return null
}

/** The card for an allowlisted link, from its oEmbed JSON; the provider's fallback when the ask fails. Never throws. */
export async function fetchOEmbed(url, { fetch: get = globalThis.fetch, signal } = {}) {
  const hit = oembedFor(url)
  if (!hit) return null
  const { provider, v } = hit
  let o = null
  try {
    const res = await get(provider.ask(v), { mode: "cors", credentials: "omit", referrerPolicy: "no-referrer", signal, headers: { Accept: "application/json" } })
    if (res.ok) o = await cappedJson(res) // at most 64 KB: a card needs a title and a thumbnail
  } catch { /* the fallback card */ }
  return provider.card(v, o && typeof o === "object" ? o : null)
}
