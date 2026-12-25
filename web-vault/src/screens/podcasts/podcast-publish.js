// The web podcast publish forms' logic (PodcastShowScreen.jsx, PodcastEpisodeScreen.jsx; Apple "Publish as me" #3132:
// ShowPublishFlow.swift, PodcastPublisher.publishShow/asMeSlot, PodcastShowEditorView, PodcastNewEpisodeView). The web
// signs "as me" shows only: the show is the account itself, so its 10154 and 54s are signed by the account's own signer,
// and a show with its own key publishes from the phone or a box (net/audio-publish.js SHOW_KEY_ELSEWHERE, Tron S5).
// 10154 is replaceable, so one "as me" show per account: the forms check the account's relays for it first. Kept free
// of the pages so the tests can build every event.
import { addingShow, episodeEvent, newGuid, ownerListEvents, showEvent } from "../../net/audio-publish.js"
import { publishAction } from "../../net/actions.js"
import { askRelay } from "../../net/follows.js"
import { uniq } from "../../net/pool.js"
import { KIND } from "../../readers/podcasts/podcast-discovery-index.js"
import { OWNER_LIST_KINDS, isNewer, listedShows } from "../../readers/podcasts/podcast-host-claims.js"
import { podcastIdsInTags } from "../../readers/podcasts/podcast-id.js"

export const EMPTY_SHOW = { title: "", description: "", image: "", website: "", category: "", language: "" }
export const EMPTY_EPISODE = { title: "", description: "", notes: "", image: "" }

/** Whether the account already has its own 10154 (ShowPublishFlow.asMeSlot): "taken" when one was found, "free" when
 *  a relay answered without one, "unknown" when none answered (treated as taken, so nothing gets replaced). */
export const asMeSlot = (found, answered) => (found ? "taken" : answered > 0 ? "free" : "unknown")

/** What the show page says when it can't start a new show here, or null (ShowPublishFlow.asMeBlocked; on the web there
 *  is no "Separate show key" to fall back on). */
export const asMeBlocked = slot =>
  slot === "unknown" ? "Couldn't check your relays for a show on your account, so nothing was changed. Try again." : null

const tagValue = (ev, name) => ev?.tags?.find(t => Array.isArray(t) && t[0] === name)?.[1] ?? ""

/** The show's guid from its own 10154 (`i podcast:guid:…`), or "". */
export const showGuidOf = ev => podcastIdsInTags(ev?.tags ?? []).find(x => x.id.type === "show")?.id.guid ?? ""

/** The form an existing "as me" show starts from, so an edit keeps everything it had. */
export function showFormFrom(ev) {
  if (!ev) return { ...EMPTY_SHOW }
  return { title: tagValue(ev, "title"), description: tagValue(ev, "description"), image: tagValue(ev, "image"),
    website: tagValue(ev, "website"), category: tagValue(ev, "t"), language: tagValue(ev, "language") }
}

/**
 * The account's own show and its list of shows, from its relays: { show: newest 10154 or null, list: newest
 * 10064/10164 or null, slot, listKnown, silent }. `answered` counts relays that sent their EOSE (askRelay), so a relay
 * that timed out is never read as "no show". `ask` is for tests.
 *
 * `listKnown`: whether `list` is safe to build on. Saving a show signs the whole list again, so one built on an old copy,
 * or on none, drops every other show in it (web bug hunt 2026-12-22, #3). Your own write relays decide it, where the
 * list lives: none of them may be silent (`silent`: asked, no answer in time, so it may hold a newer copy). One that's
 * down (its socket failed) only passes when a list was found and more than half of the others answered, as for follows.
 * This browser's vault copy counts as a copy, not as an answer.
 */
export async function findOwnShow(ctx, { ask = askRelay } = {}) {
  const owner = String(ctx?.session?.pubkey ?? "").toLowerCase()
  const relays = uniq([...(ctx?.account?.relays?.write ?? []), ...(ctx?.account?.relays?.read ?? [])])
  const filter = { kinds: [KIND.nativeShow, ...OWNER_LIST_KINDS], authors: [owner] }
  const [kept, ...replies] = await Promise.all([
    Promise.resolve(ctx?.vault?.outbox?.query({ ...filter, kinds: OWNER_LIST_KINDS })).catch(() => []),
    ...relays.map(url => ask(url, filter).catch(() => ({ events: [], answered: false }))),
  ])
  let show = null, list = null
  for (const ev of [...(kept ?? []), ...replies.flatMap(r => r.events ?? [])]) {
    if (String(ev?.pubkey ?? "").toLowerCase() !== owner) continue
    if (ev.kind === KIND.nativeShow && isNewer(ev, show)) show = ev
    else if (OWNER_LIST_KINDS.includes(ev.kind) && isNewer(ev, list)) list = ev
  }
  const listed = ctx?.account?.relays?.listed ?? []
  const own = relays.map((url, i) => ({ url, ...replies[i] })).filter(r => (listed.length ? listed : ctx?.account?.relays?.write ?? []).includes(r.url))
  const answered = own.filter(r => r.answered).length
  const silent = own.filter(r => !r.answered && r.connected !== false).map(r => r.url)
  const listKnown = own.length > 0 && !silent.length && (answered === own.length || (!!list && answered * 2 > own.length))
  return { show, list, slot: asMeSlot(!!show, replies.filter(r => r.answered).length), listKnown, silent }
}

/** Why the show's Publish is off, or null. */
export const showProblem = (form, art) => (form.title.trim() ? pictureProblem(art) : "Give the show a title.")

/** Why a picture stops Publish, or null. A song or an episode can't be edited on the web afterwards, so it never goes
 *  out without the cover that was picked for it. `art`: "sending" | "failed" | anything else. */
export const pictureProblem = art =>
  art === "sending" ? "Wait for the picture to finish uploading." : art === "failed" ? "The picture didn't upload. Choose it again or remove it." : null

/**
 * What publishing the show signs, in order: its 10154 (the account is the host, `p … host`), then the owner's 10064 and
 * 10164 with the account added to the shows already listed, so the host claim verifies (R0). Never the owner's kind 0,
 * 10002 or 10063 (ShowPublishFlow.showTemplates, as me). `guid`: the show's own when editing, else new.
 */
export function showTemplates(form, owner, { guid = newGuid(), list = null, previous = null } = {}) {
  const me = String(owner).toLowerCase()
  const kept = keptFromShow(previous)
  const first = (v, rest) => uniq([v.trim(), ...rest].filter(Boolean))
  const show = showEvent({
    title: form.title.trim(), description: form.description.trim() || undefined, image: form.image || undefined,
    websites: first(form.website, kept.websites), owner: me, guid, cohosts: kept.cohosts,
    categories: first(form.category.toLowerCase(), kept.categories.map(c => c.toLowerCase())), language: form.language.trim() || undefined,
  })
  const host = show.tags.findIndex(t => t[0] === "i")
  show.tags.splice(host, 0, ...kept.people.filter(t => !(t[1].toLowerCase() === me && t[2] === "host")).map(t => [...t]))
  show.tags.splice(show.tags.length - 1, 0, ...kept.other.map(t => [...t]))
  show.content = kept.content
  return [show, ...ownerListEvents(addingShow(me, [...listedShows(list)]))]
}

// The tags showEvent writes; any other tag an edit carries over as it was.
const SHOW_TAGS = new Set(["title", "image", "description", "website", "p", "i", "k", "t", "language", "alt"])
/** What the form doesn't edit but an edit must keep (showFormFrom reads only the first website and category):
 *  cohosts, everyone else it names with their role (a guest, another host), the websites and categories after the
 *  first, tags from other apps, and the event's own text. */
function keptFromShow(ev) {
  const tags = (ev?.tags ?? []).filter(t => Array.isArray(t) && typeof t[0] === "string")
  const values = name => tags.filter(t => t[0] === name && t[1]).map(t => String(t[1]))
  return {
    cohosts: tags.filter(t => t[0] === "p" && t[2] === "cohost" && t[1]).map(t => String(t[1])),
    people: tags.filter(t => t[0] === "p" && t[2] !== "cohost" && typeof t[1] === "string" && t[1]), content: typeof ev?.content === "string" ? ev.content : "",
    websites: values("website").slice(1), categories: values("t").slice(1),
    other: tags.filter(t => !SHOW_TAGS.has(t[0])),
  }
}

/** Why the episode's Publish is off, or null. `upload`: { state: "none" | "sending" | "done" | "failed" }. */
export function episodeProblem(form, upload, art) {
  if (upload?.state !== "done") return upload?.state === "sending" ? "Wait for the upload to finish." : "Choose an audio file."
  if (!form.title.trim()) return "Give the episode a title."
  return pictureProblem(art)
}

/** The unsigned episode (54), signed by the account as its own show. `audio`: publishAudio's result. */
export function episodeTemplate(form, audio, { guid = newGuid(), now = Math.floor(Date.now() / 1000) } = {}) {
  return episodeEvent({ title: form.title.trim(), description: form.description.trim() || undefined, notes: form.notes,
    image: form.image || undefined, audio, publishedAt: now, guid })
}

/** Said when a new show would replace the account's own 10154 (PublishError.asMeTaken). */
export const AS_ME_TAKEN = "Your account already is a show. Open it again to edit that one."

/** Said when the list of shows can't be read: `silent`, the relays that didn't answer in time. */
export const listUnknown = (silent = []) => `Your list of shows couldn't be checked${silent.length ? ` (no answer from ${silent.map(u => u.replace(/^wss?:\/\//, "")).join(", ")})` : ""}, so nothing was changed. Saving now could drop your other shows. Try again.`

/**
 * Signs and sends the show. The relays are read once more first: a new show (`found.show` null) is refused unless the
 * slot is still free, as Apple's publishShow does, and any save is refused, with nothing signed, while your list of
 * shows isn't known (findOwnShow `listKnown`). An edit keeps its guid. A show that went out without its list throws with
 * the 10154 as `show`: saving again with that as `found.show` finishes it. -> the 10154 sent. `publish` / `find` are
 * for tests.
 */
export async function publishShow(ctx, form, found, { publish = publishAction, find = findOwnShow } = {}) {
  let { show, list } = found ?? {}
  const now = await find(ctx)
  if (!show && now.slot !== "free") throw new Error(now.slot === "taken" ? AS_ME_TAKEN : asMeBlocked(now.slot))
  if (!now.listKnown) throw new Error(listUnknown(now.silent))
  if (now.list && isNewer(now.list, list)) list = now.list
  const [showTemplate, ...lists] = showTemplates(form, ctx.session.pubkey, { guid: showGuidOf(show) || newGuid(), list, previous: show })
  const sent = await publish(ctx, showTemplate)
  // The owner's lists after the show: a reader finds the host claim once both are out. A list that no relay took
  // leaves the show "claimed" until the next save, so it is said, not hidden.
  const failed = []
  for (const t of lists) { try { await publish(ctx, t) } catch { failed.push(t.kind) } }
  if (failed.length === lists.length) throw Object.assign(new Error("Your show went out, but your list of shows didn't. Save again to fix it."), { show: sent.event })
  return sent.event
}
