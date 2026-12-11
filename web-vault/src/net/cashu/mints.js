// The mints the built-in wallet's set-up offers (W3; RESEARCH/NV_WALLET_MINT_ONBOARDING_2026_12_11.md Option B, Logen
// 2026-11-25: "no single default, show a list with trust, let the user pick"). Twin of the iPhone's
// Services/Cashu/MintRecommendations.swift (A3 #3531) and Android's service/cashu/MintRecommendations.kt (D3).
// - Trust: how many people you follow recommend the mint (NIP-87 kind 38000 with k 38172, the mint's URL in a u tag).
// - A small vetted list carries a "Suggested" badge, so someone who follows nobody who recommends mints still has one.
// Nothing is ever pre-picked. Pure, for the tests.

export const RECOMMENDATION_KIND = 38000
export const CASHU_MINT_KIND = 38172

/** Coinos is left out: its info lists no mint or melt methods. */
export const SUGGESTED = ["https://mint.minibits.cash/Bitcoin", "https://mint.macadamia.cash", "https://mint.cubabitcoin.org"]
/** Known names for the suggested mints, until the mint's own info answers. */
export const SUGGESTED_NAMES = {
  "https://mint.minibits.cash/Bitcoin": "Minibits mint",
  "https://mint.macadamia.cash": "macadamia Mint",
  "https://mint.cubabitcoin.org": "Mint Cuba Bitcoin",
}

const LOOPBACK = new Set(["127.0.0.1", "localhost", "[::1]", "::1"])

/** The engine's NormalizeMintURL (haven-go/wallet/client.go): https only (http for loopback), no user, query or
 *  fragment, host lower-cased, no trailing slash. null when it isn't a mint URL. */
export function normalizeMint(raw) {
  let text = String(raw ?? "").trim()
  if (!text) return null
  if (!text.includes("://")) text = "https://" + text
  let u
  try { u = new URL(text) } catch { return null }
  const scheme = u.protocol.replace(":", "").toLowerCase()
  const host = u.hostname.toLowerCase()
  if (!host || u.username || u.password || u.search || u.hash || text.includes("?") || text.includes("#")) return null
  if (scheme !== "https" && !(scheme === "http" && LOOPBACK.has(host))) return null
  let out = `${scheme}://${u.host.toLowerCase()}${u.pathname}`
  while (out.endsWith("/")) out = out.slice(0, -1)
  return out
}

/** "mint.example.com/path" for a mint without a known name. */
export const displayHost = url => String(url).replace(/^https?:\/\//, "")

/** Per normalized mint URL, how many distinct `follows` recommend it. Only recommendations of Cashu mints count
 *  (k 38172), only from people you follow, and one person counts once per mint however many events or u tags. */
export function recommendCounts(events, follows) {
  const followed = new Set([...follows].map(f => String(f).toLowerCase()))
  const who = new Map()
  for (const ev of events ?? []) {
    const author = String(ev?.pubkey ?? "").toLowerCase()
    if (!followed.has(author)) continue
    const tags = ev.tags ?? []
    if (!tags.some(t => t.length >= 2 && t[0] === "k" && t[1] === String(CASHU_MINT_KIND))) continue
    for (const t of tags) {
      if (t.length < 2 || t[0] !== "u") continue
      const url = normalizeMint(t[1])
      if (!url) continue
      if (!who.has(url)) who.set(url, new Set())
      who.get(url).add(author)
    }
  }
  return Object.fromEntries([...who].map(([url, set]) => [url, set.size]))
}

/** "N people you follow recommend it", or null when nobody does. */
export const trustLine = n => n <= 0 ? null : n === 1 ? "1 person you follow recommends it" : `${n} people you follow recommend it`

/** The list the set-up shows: recommended mints by count (most first), then the suggested ones nobody you follow
 *  recommends, in their order here. `names` fills in names a mint's info gave. */
export function mintRows(counts = {}, names = {}, limit = 8) {
  const recommended = Object.entries(counts).filter(([, n]) => n > 0)
    .sort(([a, x], [b, y]) => y - x || (a < b ? -1 : a > b ? 1 : 0)).map(([url]) => url).slice(0, limit)
  const urls = [...recommended, ...SUGGESTED.filter(u => !recommended.includes(u))]
  return urls.map(url => ({
    url, name: names[url] ?? SUGGESTED_NAMES[url] ?? displayHost(url),
    recommenders: counts[url] ?? 0, suggested: SUGGESTED.includes(url),
  }))
}

/** Whether Create may run: at least one mint chosen (never a wallet with no mint). */
export const canCreate = chosen => (chosen?.size ?? chosen?.length ?? 0) > 0
