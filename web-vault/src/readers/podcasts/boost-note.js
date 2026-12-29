// A note that says "I boosted this episode / track" (iPhone Models/Podcast/BoostNote.swift, Android BoostNote.kt).
// Podcasting 2.0 apps (OnlyBoosts, Boost Me Bitch, Fountain, MSP 2.0) all write the same NIP-73 tags and each its own
// text, so the tags decide:
//   ["i","podcast:guid:<show>", hint]       the show, first
//   ["i","podcast:item:guid:<item>", hint]  the boosted item, right after it (Fountain writes it right before)
//   ["t","boostagram"] / ["amount", msat] / ["q", <9735>] / nostr:nevent1…   that something was paid
// Older OnlyBoosts notes without tags still count by their text: "boosted" beside a 🎙 show line or a 🎵 track line, and
// a page to find it from. Pure, and small: every feed card asks (NoteText).
//
// boost: { showGuid, itemGuid, pageUrl, track, showTitle, label, showOnly } (null where the note doesn't say)
import { meshHost } from "../../net/mesh-host.js"
import { podcastIdFromValue } from "./podcast-id.js"

const BOOST_TOPICS = new Set(["boost", "boostagram", "value4value"])
const IMAGE = /\.(png|jpe?g|gif|webp|avif)$/i

function httpsUrl(s) {
  try { const u = new URL(String(s ?? "").trim()); return u.protocol === "https:" && u.hostname && !meshHost(u.href) ? u.href : null } catch { return null }
}
const pathOf = s => { try { return new URL(s).pathname } catch { return s } }

/** The rest of `line` after a leading `emoji` (and its variation selector), or null. */
function after(emoji, line) {
  if (!line.startsWith(emoji)) return null
  return line.slice(emoji.length).replace(/^[\s\ufe0e\ufe0f]+/, "").trim() || null
}

/** "rev.hodl boosted 121 sats to Sing For You by The Doerfels via BoostMeBitch" -> "Sing For You by The Doerfels";
 *  "Reed boosted 100 sats → Various" -> "Various". */
export function sentenceTarget(line) {
  const at = line.search(/ boosted /i)
  if (at < 0) return null
  const rest = line.slice(at + 9), to = / sats? to |→/i.exec(rest)
  if (!to) return null
  let target = rest.slice(to.index + to[0].length)
  for (const tail of [" via ", " from "]) {
    const i = target.toLowerCase().lastIndexOf(tail)
    if (i >= 0) target = target.slice(0, i)
  }
  return target.trim() || null
}

/** The boosted show and item: the first show, and the item right after it, or right before it (Fountain's order). Later
 *  pairs (the song a split paid, the playlist it was heard on) are left out. With items and no show: the first item. */
function boosted(ids) {
  const item = i => (ids[i]?.type === "episode" ? ids[i] : null)
  const first = ids.findIndex(x => x.type === "show")
  return first < 0 ? { show: null, item: item(0) } : { show: ids[first], item: item(first + 1) ?? item(first - 1) }
}

/** The boost a kind 1 is about, or null. */
export function findBoost(tags, content) {
  const list = Array.isArray(tags) ? tags : [], text = String(content ?? "")
  // The many notes that can't be one: no podcast `i` tag and no "boosted".
  if (!list.some(t => t?.[0] === "i" && String(t[1]).startsWith("podcast:")) && !/boosted/i.test(text)) return null
  const ids = []
  let r = null, paid = false
  for (const t of list) {
    if (!Array.isArray(t) || !t[1]) continue
    if (t[0] === "t") paid ||= BOOST_TOPICS.has(String(t[1]).toLowerCase())
    else if (t[0] === "amount") paid ||= /^\d+$/.test(t[1]) && Number(t[1]) > 0
    else if (t[0] === "q") paid = true
    else if (t[0] === "r") r ??= t[1]
    else if (t[0] === "i") {
      const id = podcastIdFromValue(t[1])
      if (id && id.type !== "publisher") ids.push({ ...id, hint: t[2] || null })
    }
  }
  const { show, item } = boosted(ids)
  let track = null, showLine = null, sentence = null, lastLink = null
  for (const raw of text.split(/\r?\n/)) {
    const line = raw.trim()
    track ??= after("🎵", line)
    showLine ??= after("🎙", line)
    sentence ??= sentenceTarget(line)
    if (/^https:\/\/\S+$/.test(line) && !IMAGE.test(pathOf(line))) lastLink = line
  }
  const says = /boosted/i.test(text)
  paid ||= says || /nostr:(nevent1|note1)|\b\d[\d,]* ?sats?\b/i.test(text)
  const pageUrl = [r, item?.hint, show?.hint, lastLink].map(httpsUrl).find(Boolean) ?? null
  if (show || item ? !paid || (!show && !pageUrl) : !says || !(track || showLine) || !pageUrl) return null
  const [showTitle, ...episode] = showLine?.split(" • ").map(s => s.trim()) ?? []
  const episodeTitle = episode.join(" • ") || null
  return {
    showGuid: show?.guid ?? null, itemGuid: item?.guid ?? null, pageUrl, track, episodeTitle, showTitle: showTitle || null,
    label: track ?? episodeTitle ?? sentence ?? showLine,
    showOnly: !!show && !item && !track && !showLine, // an album, say: Play starts its first item
  }
}

/** Whether `url` is the boost's own page, ignoring a trailing slash and the host's case. */
export function ownsLink(boost, url) {
  const key = s => { try { const u = new URL(s); return u.host + u.pathname.replace(/\/+$/, "") + u.search } catch { return null } }
  return !!boost?.pageUrl && key(url) === key(boost.pageUrl)
}

/** The boosted item among a feed's episodes: by GUID when the note has one, else by the 🎵 / 🎙 title. */
export function boostedItem(boost, episodes) {
  if (boost.itemGuid) return episodes.find(e => e.guid === boost.itemGuid) ?? null
  if (boost.showOnly) return episodes[0] ?? null
  const track = boost.track?.toLowerCase(), named = boost.episodeTitle?.toLowerCase()
  return episodes.find(e => {
    const title = String(e.title ?? "").trim().toLowerCase()
    return !!title && (title === named || title === track || !!track?.startsWith(`${title} - `))
  }) ?? null
}
