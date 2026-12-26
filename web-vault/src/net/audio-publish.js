// "Publish audio" for podcast episodes and songs (RESEARCH/NV_AUDIO_HOSTING_F4_2026_12_05.md §1a, step P1-W), and the
// events that point at it (§1b-§1d). Twin of iPhone/Mac AudioPublishService.swift + AudioPublishPlan.swift,
// PodcastEventBuilder.swift and MusicTrackBuilder.swift.
//
// Upload: hash the file, upload it once (BUD-02 `PUT /upload`, BUD-06 pre-check) to the first public server in the
// owner's 10063 that takes it, then ask every other server to `PUT /mirror` it (BUD-04) from that link, falling back to
// `PUT /upload` from the file where a server doesn't mirror. One 24242 authorisation, signed by the owner (servers bill
// and whitelist by owner; Blossom links are content-addressed, so a show's events can point at them). The event may go
// out once one public server has the file: each link is asked for after the 200, as a photo's is (upload-loads.js), and a
// server that hasn't got it is a failed row. upload.js stops at the first server; this goes to all of them.
//
// Signing on the web: the web can sign "Publish as me" shows only (owner-signed 10154/54, Apple #3132). A show with its
// own key keeps that key on the phone, backed up to the owner's Vault /private, and the web has no route to another
// Vault's /private: the in-page Haven never runs the vault copy (haven-go copyv2_*.go are !(js && wasm)) and the mesh
// door never serves /private (haven-go mesh_door_relays.go). So a show-key show publishes from the phone or a box
// (SHOW_KEY_ELSEWHERE), and the web holds no show keys (Tron S5: K-W skipped).
import { uniq } from "./pool.js"
import { checkSigned } from "./sync.js"
import { withLimit } from "./time-limit.js"
import { fileMissing } from "./upload-loads.js"
import { authHeader, precheck, refusal, serverUrl, sha256Hex, uploadAuthTemplate } from "./upload.js"
import { KIND } from "../readers/podcasts/podcast-discovery-index.js"
import { OWNER_LIST_KINDS } from "../readers/podcasts/podcast-host-claims.js"
import { podcastKind, podcastValue, showId, episodeId } from "../readers/podcasts/podcast-id.js"
import { zapSplitTags } from "../readers/zap-splits.js"

/** What the web says where a show with its own key would publish (Tron S5). */
export const SHOW_KEY_ELSEWHERE = "This show has its own key, which stays on your phone. Publish its episodes from the phone or a box."

/** The show is the account itself ("Publish as me", ShowPublishFlow.isAsMe): the only kind of show the web signs for.
 *  As on Apple, an as-me show sends its 10154 only; the owner's own kind 0, 10002 and 10063 are never rewritten. */
export const isAsMe = (show, owner) => !!owner && String(show ?? "").toLowerCase() === String(owner).toLowerCase()

/** What the web says before publishing an episode of `show`: null when it can sign it, else SHOW_KEY_ELSEWHERE. */
export const webPublishBlock = (show, owner) => (isAsMe(show, owner) ? null : SHOW_KEY_ELSEWHERE)

/** The Vault keeps blobs up to this size (haven-go/blob_spool.go). */
export const VAULT_CAP = 256 * 1024 * 1024

export const SONG_KIND = 36787

const MIME = { mp3: "audio/mpeg", m4a: "audio/mp4", mp4: "audio/mp4", aac: "audio/mp4", ogg: "audio/ogg", oga: "audio/ogg",
  opus: "audio/opus", wav: "audio/wav", flac: "audio/flac" }

/** The audio MIME type for a file name, or null when it isn't one we publish (AudioPublishPlan.mime). */
export function audioMime(name) {
  const ext = String(name ?? "").split(".").pop().toLowerCase()
  return MIME[ext] ?? null
}

/** A host anyone on the internet can reach: not loopback, LAN, link-local, CGNAT (Tailscale), .local, .fips or the
 *  like (AudioPublishPlan.isPublicHost). */
export function isPublicHost(host) {
  const h = String(host ?? "").toLowerCase()
  if (!h || h === "localhost" || h.includes(":") || h.startsWith("[")) return false
  if ([".local", ".fips", ".lan", ".internal", ".home.arpa", ".localhost", ".onion"].some(s => h.endsWith(s))) return false
  const ip = h.split(".")
  if (ip.length === 4 && ip.every(p => /^\d+$/.test(p))) {
    const [a, b] = ip.map(Number)
    if (a === 10 || a === 127 || a === 0 || (a === 169 && b === 254) || (a === 192 && b === 168)) return false
    if ((a === 172 && b >= 16 && b <= 31) || (a === 100 && b >= 64 && b <= 127)) return false
    return true
  }
  return h.includes(".")
}

/** Servers to publish to, in the owner's order, once each: https with a public host. Mesh (`fipsmesh://`), LAN and
 *  loopback entries never go in an event (§1a step 3). */
export function publicServers(servers) {
  return uniq((servers ?? []).map(serverUrl).filter(u => {
    try { const x = new URL(u); return x.protocol === "https:" && isPublicHost(x.hostname) } catch { return false }
  }))
}

/** Why the Vault can't keep a copy, or null (§1a step 6). */
export const vaultSkip = size => (size > VAULT_CAP ? "Over 256 MB: your Vault can't keep it. It goes to your public servers only." : null)

/** One row per server: { state: "waiting" | "sending" | "done" | "failed", url?, reason? }. */
export const rowSymbol = row => (row?.state === "done" ? "✅" : row?.state === "failed" ? "❌" : "⏳")

/** The event may go out once one public server has the file. */
export const canPublish = rows => Object.values(rows ?? {}).some(r => r?.state === "done")

/** The finished links in server order: the event's `audio` / `fallback` list. */
export const hostedUrls = (order, rows) => (order ?? []).map(s => rows?.[s]).filter(r => r?.state === "done").map(r => r.url)

// How long one server gets, so a stalled one becomes a failed row and the servers that have the file are enough. An
// upload is from here (counted at 50 kB/s), a mirror from server to server (at 1 MB/s).
export const uploadLimit = size => 120_000 + size / 50
export const mirrorLimit = size => 60_000 + size / 1000
const PRECHECK_MS = 15_000

// A `PUT /mirror` answer that means "this server doesn't mirror": the file goes up again from here instead.
const NO_MIRROR = new Set([404, 405, 501])

const LATE = "No answer in time"
const hostOf = url => { try { return new URL(url).host } catch { return url } }

/** A BUD-02 blob descriptor's link when it names our hash and is a public https link, else the reason it isn't. */
async function hosted(res, sha256, size) {
  if (!res?.ok) return { reason: refusal(res, size) }
  const d = await res.json().catch(() => null)
  if (d?.sha256 !== sha256) return { reason: d?.sha256 ? "sent back a different file" : "didn't confirm the file's hash" }
  const url = typeof d?.url === "string" ? serverUrl(d.url) : null
  if (!url || !publicServers([new URL(url).origin]).length) return { reason: "no public link in its answer" }
  return { url }
}

/** Seconds of audio in `file`, or null: the browser's own reading of its metadata. */
export function audioDuration(file, { timeoutMs = 10_000 } = {}) {
  if (typeof globalThis.Audio !== "function" || typeof URL.createObjectURL !== "function") return Promise.resolve(null)
  return new Promise(resolve => {
    const a = new Audio(), src = URL.createObjectURL(file)
    const done = v => { clearTimeout(t); URL.revokeObjectURL(src); a.removeAttribute("src"); resolve(v) }
    const t = setTimeout(() => done(null), timeoutMs)
    a.preload = "metadata"
    a.onloadedmetadata = () => done(Number.isFinite(a.duration) && a.duration > 0 ? Math.round(a.duration) : null)
    a.onerror = () => done(null)
    a.src = src
  })
}

/**
 * Sends one audio file to every public server in `servers` (the owner's 10063, upload.js mediaServers).
 * `onRows({ order, rows })` follows each server's row. -> { urls, mime, sha256, size, duration, order, rows, vaultNote };
 * throws when the file isn't audio, no server is public, or none took it (with every server's reason).
 * `fetch` / `duration` / `wait` are for the tests.
 */
export async function publishAudio(file, { ctx, servers, fetch = (u, o) => globalThis.fetch(u, o), duration = audioDuration, wait = ms => new Promise(r => setTimeout(r, ms)), onRows, signal, limits = { precheck: PRECHECK_MS, upload: uploadLimit, mirror: mirrorLimit } } = {}) {
  const mime = (file?.type?.startsWith("audio/") ? file.type : null) ?? audioMime(file?.name)
  if (!mime) throw new Error("That isn't an audio file we can publish (mp3, m4a, ogg, opus, wav or flac).")
  const order = publicServers(servers)
  if (!order.length) throw new Error("None of your media servers is a public https server.")
  const bytes = new Uint8Array(await file.arrayBuffer())
  const sha256 = await sha256Hex(bytes)
  const size = bytes.length
  const seconds = await duration(file).catch(() => null)
  const rows = Object.fromEntries(order.map(s => [s, { state: "waiting" }]))
  const set = (server, row) => { rows[server] = row; onRows?.({ order, rows: { ...rows } }) }
  const stopped = () => { if (signal?.aborted) throw Object.assign(new Error("Stopped"), { name: "AbortError" }) }
  stopped()
  const template = uploadAuthTemplate(sha256, undefined, [], order)
  const auth = authHeader(checkSigned(await ctx.signer.signEvent(template), template, ctx.session.pubkey))
  const upload = async server => {
    const no = await withLimit(limits.precheck, s => precheck(server, { sha256, size, mime, auth, fetch, signal: s }), { signal })
    if (no) return { reason: no }
    return withLimit(limits.upload(size), async s => hosted(await fetch(`${server}/upload`, { method: "PUT", signal: s, headers: { Authorization: auth, "Content-Type": mime }, body: bytes }), sha256, size), { signal })
  }
  const tryOne = async (server, step) => {
    set(server, { state: "sending" })
    try {
      let r = await step(server)
      if (r.url && await fileMissing(r.url, { fetch, signal, wait })) r = { reason: "said it took the file, but the link doesn't load" }
      set(server, r.url ? { state: "done", url: r.url } : { state: "failed", reason: r.reason })
      return r.url ?? null
    } catch (e) {
      if (e?.name === "AbortError") throw e
      set(server, { state: "failed", reason: String(e?.message ?? e) })
      return null
    }
  }

  // Upload once, to the first server that takes it.
  let first = null
  for (const server of order) {
    stopped()
    first = await tryOne(server, upload)
    if (first) break
  }
  if (!first) throw new Error(`No media server took it. ${order.map(s => `${hostOf(s)}: ${rows[s].reason}`).join(" · ")}`)

  // Everyone else fetches it from there; the file goes up again only where mirroring isn't offered.
  const mirror = async server => {
    try {
      const got = await withLimit(limits.mirror(size), async s => {
        const r = await fetch(`${server}/mirror`, { method: "PUT", signal: s, headers: { Authorization: auth, "Content-Type": "application/json" }, body: JSON.stringify({ url: first }) })
        return NO_MIRROR.has(r?.status) ? {} : { answer: await hosted(r, sha256, size) }
      }, { signal, why: LATE })
      if (got.answer) return got.answer
    } catch (e) {
      if (e?.name === "AbortError" || e?.message === LATE) throw e
    }
    return upload(server) // it doesn't mirror, or the page can't reach its /mirror
  }
  await Promise.all(order.filter(s => rows[s].state === "waiting").map(s => tryOne(s, mirror)))

  return { urls: hostedUrls(order, rows), mime, sha256, size, duration: seconds, order, rows: { ...rows }, vaultNote: vaultSkip(size) }
}

// ---- Events (§1b-§1d). Unsigned templates: { kind, created_at, content, tags }. Every template carries its created_at:
// the local signer (finalizeEvent) refuses one without it ("can't serialize event"), unlike a NIP-07 extension. ----
const nowSec = () => Math.floor(Date.now() / 1000)

/** NIP-92 imeta for a published file, with one `fallback` per mirror (PublishedAudio.imeta). */
export function audioImeta(a) {
  const [primary, ...rest] = a?.urls ?? []
  if (!primary) return null
  const t = ["imeta", `url ${primary}`, `m ${a.mime}`, `x ${a.sha256}`, `size ${a.size}`]
  if (a.duration > 0) t.push(`duration ${a.duration}`)
  for (const f of rest) t.push(`fallback ${f}`)
  return t
}

const lowerUniq = xs => uniq((xs ?? []).map(x => String(x ?? "").toLowerCase()).filter(Boolean))
export const newGuid = () => crypto.randomUUID().toLowerCase()

/** The show (10154). `owner` is written as `p` host; readers check it against the owner's 10064/10164 (R0).
 *  show: { title, description?, image?, websites?, owner, cohosts?, guid, categories?, language? } */
export function showEvent(s) {
  const owner = String(s.owner).toLowerCase()
  const tags = [["title", s.title]]
  if (s.image) tags.push(["image", s.image])
  if (s.description) tags.push(["description", s.description])
  for (const w of s.websites ?? []) if (w) tags.push(["website", w])
  tags.push(["p", owner, "host"])
  for (const c of lowerUniq(s.cohosts)) if (c !== owner) tags.push(["p", c, "cohost"])
  tags.push(["i", podcastValue(showId(s.guid))], ["k", podcastKind(showId(s.guid))])
  for (const c of s.categories ?? []) if (c) tags.push(["t", c.toLowerCase()])
  if (s.language) tags.push(["language", s.language])
  tags.push(["alt", `Podcast: ${s.title}`])
  return { kind: KIND.nativeShow, created_at: s.at ?? nowSec(), content: "", tags }
}

/** An episode (54). An edit keeps `guid` (readers keep the newest 54 per item guid).
 *  episode: { title, description?, notes?, image?, audio: publishAudio's result, publishedAt, guid } */
export function episodeEvent(e) {
  const tags = [["title", e.title]]
  if (e.image) tags.push(["image", e.image])
  if (e.description) tags.push(["description", e.description])
  for (const url of e.audio.urls) tags.push(["audio", url, e.audio.mime])
  const im = audioImeta(e.audio)
  if (im) tags.push(im)
  if (e.audio.duration > 0) tags.push(["duration", String(e.audio.duration)])
  tags.push(["published_at", String(e.publishedAt)])
  tags.push(["i", podcastValue(episodeId(e.guid))], ["k", podcastKind(episodeId(e.guid))])
  tags.push(["alt", `Podcast episode: ${e.title}`])
  return { kind: KIND.nativeEpisode, created_at: e.at ?? nowSec(), content: e.notes ?? "", tags }
}

/** The owner's shows under both 10064 and 10164 until nips PR 2535 settles (§1d). `shows` is the whole list: these
 *  are replaceable, so a show left out is removed. */
export function ownerListEvents(shows, at = nowSec()) {
  const tags = lowerUniq(shows).map(pk => ["p", pk])
  return OWNER_LIST_KINDS.map(kind => ({ kind, created_at: at, content: "", tags: tags.map(t => [...t]) }))
}

/** The owner's list with `show` added, keeping every show already there. */
export const addingShow = (show, current) => lowerUniq([...(current ?? []), show])

/** A song (36787) under the owner's own npub, with the tags our Music tab reads (nostr-music.js parseSong).
 *  song: { d, title, artist?, album?, image?, audio, trackNumber?, genres?, notes?, splits?, splitRelay? }. `splits` ([{ pubkey,
 *  relay, weight }], readers/zap-splits.js splitsFromDraft) become NIP-57 zap tags: who a zap on the song pays. */
export function songEvent(s) {
  const [url, ...fallbacks] = s.audio.urls
  const tags = [["d", s.d], ["title", s.title]]
  if (s.artist) tags.push(["artist", s.artist])
  if (s.album) tags.push(["album", s.album])
  if (s.image) tags.push(["image", s.image])
  if (url) tags.push(["url", url])
  const im = audioImeta(s.audio)
  if (im) tags.push(im)
  for (const f of fallbacks) tags.push(["fallback", f])
  if (s.audio.duration > 0) tags.push(["duration", String(s.audio.duration)])
  if (Number.isInteger(s.trackNumber) && s.trackNumber > 0) tags.push(["track_number", String(s.trackNumber)])
  for (const g of s.genres ?? []) if (g) tags.push(["t", g.toLowerCase()])
  tags.push(...zapSplitTags(s.splits, s.splitRelay ?? "wss://relay.primal.net"))
  tags.push(["alt", `Song: ${s.title}${s.artist ? ` by ${s.artist}` : ""}`])
  return { kind: SONG_KIND, created_at: s.at ?? nowSec(), content: s.notes ?? "", tags }
}
