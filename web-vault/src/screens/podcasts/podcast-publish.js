// The web podcast publish forms' logic (PodcastShowScreen.jsx, PodcastEpisodeScreen.jsx; Apple "Publish as me" #3132:
// ShowPublishFlow.swift, PodcastPublisher.publishShow/asMeSlot, PodcastShowEditorView, PodcastNewEpisodeView). The web
// signs "as me" shows only: the show is the account itself, so its 10154 and 54s are signed by the account's own signer,
// and a show with its own key publishes from the phone or a box (net/audio-publish.js SHOW_KEY_ELSEWHERE, Tron S5).
// 10154 is replaceable, so one "as me" show per account: the forms check the account's relays for it first. Kept free
// of the pages so the tests can build every event.
import { episodeEvent, newGuid, ownerListEvents, showEvent } from "../../net/audio-publish.js"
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
 * 10064/10164 or null, lists: the newest of each of the two, slot, listKnown, silent, down }. `answered` counts relays
 * that sent their EOSE (askRelay), so a relay that timed out is never read as "no show". `down`: your own relays whose
 * socket failed. With one down, "no show" isn't known either: it may have the only copy. `ask` is for tests.
 *
 * `listKnown`: whether `list` is safe to build on. Saving a show signs the whole list again, so one built on an old copy,
 * or on none, drops every other show in it (web bug hunt 2026-12-22, #3). Your own write relays decide it, where the
 * list lives: none of them may be silent (`silent`: asked, no answer in time, so it may hold a newer copy). One that's
 * down (its socket failed) only passes when a list was found and more than half of the others answered, as for follows.
 * This browser's vault copy, of the show or a list, counts as a copy, not as an answer.
 */
export async function findOwnShow(ctx, { ask = askRelay } = {}) {
  const owner = String(ctx?.session?.pubkey ?? "").toLowerCase()
  const relays = uniq([...(ctx?.account?.relays?.write ?? []), ...(ctx?.account?.relays?.read ?? [])])
  const filter = { kinds: [KIND.nativeShow, ...OWNER_LIST_KINDS], authors: [owner] }
  const [kept, ...replies] = await Promise.all([
    Promise.resolve(ctx?.vault?.outbox?.query(filter)).catch(() => []),
    ...relays.map(url => ask(url, filter).catch(() => ({ events: [], answered: false }))),
  ])
  let show = null, list = null
  const kinds = new Map()
  for (const ev of [...(kept ?? []), ...replies.flatMap(r => r.events ?? [])]) {
    if (String(ev?.pubkey ?? "").toLowerCase() !== owner) continue
    if (ev.kind === KIND.nativeShow && isNewer(ev, show)) show = ev
    else if (OWNER_LIST_KINDS.includes(ev.kind)) { if (isNewer(ev, list)) list = ev; if (isNewer(ev, kinds.get(ev.kind))) kinds.set(ev.kind, ev) }
  }
  const listed = ctx?.account?.relays?.listed ?? []
  const own = relays.map((url, i) => ({ url, ...replies[i] })).filter(r => (listed.length ? listed : ctx?.account?.relays?.write ?? []).includes(r.url))
  const answered = own.filter(r => r.answered).length
  const silent = own.filter(r => !r.answered && r.connected !== false).map(r => r.url)
  const down = own.filter(r => r.connected === false && !r.answered).map(r => r.url)
  const listKnown = own.length > 0 && !silent.length && (answered === own.length || (!!list && answered * 2 > own.length))
  return { show, list, lists: [...kinds.values()], slot: asMeSlot(!!show, down.length ? 0 : replies.filter(r => r.answered).length), listKnown, silent, down }
}

/** Why the show's Publish is off, or null. */
export const showProblem = (form, art) => (form.title.trim() ? pictureProblem(art) : "Give the show a title.")

/** Why a picture stops Publish, or null. A song or an episode can't be edited on the web afterwards, so it never goes
 *  out without the cover that was picked for it. `art`: "sending" | "failed" | anything else. */
export const pictureProblem = art =>
  art === "sending" ? "Wait for the picture to finish uploading." : art === "failed" ? "The picture didn't upload. Choose it again or remove it." : null

// The form's fields as the show's tags. `many`: the form edits the first one only.
const FIELDS = [["title", "title"], ["image", "image"], ["description", "description"], ["website", "website", true], ["category", "t", true], ["language", "language"]]
const written = (field, v) => { const s = String(v ?? "").trim(); return field === "category" ? s.toLowerCase() : s }
/** The fields of `form` the person changed, against the show the form was filled from. */
const changedFields = (form, base) => { const was = showFormFrom(base); return FIELDS.filter(([f]) => written(f, form[f]) !== written(f, was[f])) }

/** `form`, filled from `base` and then edited, on top of `latest`: the person's own changes, and the rest as it is now. */
export function rebasedForm(form, base, latest) {
  const out = showFormFrom(latest)
  for (const [f] of changedFields(form, base)) out[f] = form[f]
  return out
}

/** The tags of `latest` with only what the person changed: an edit made elsewhere since `base` stays, and so does
 *  every tag the form doesn't know. The same field changed in both places is the person's. */
function editedTags(form, me, { latest, base, guid }) {
  const tags = latest.tags.filter(t => Array.isArray(t)).map(t => [...t])
  const first = name => tags.findIndex(t => t[0] === name)
  const put = (at, tag) => { const end = first("alt"); tags.splice(at >= 0 ? at : end >= 0 ? end : tags.length, 0, tag) }
  for (const [f, name, many] of changedFields(form, base)) {
    const value = written(f, form[f]), at = first(name), same = v => tags.findIndex(t => t[0] === name && written(f, t[1]) === v)
    // The one the form showed. Gone since, the first one is what they put in its place, unless it was there all along.
    const shown = many ? same(written(f, showFormFrom(base)[f])) : -1
    const stood = many && at >= 0 && (base?.tags ?? []).some(t => t[0] === name && written(f, t[1]) === written(f, tags[at][1]))
    const old = shown >= 0 ? shown : stood ? -1 : at
    if (old >= 0) tags.splice(old, 1)
    if (!value) continue
    for (let i = same(value); many && i >= 0; i = same(value)) tags.splice(i, 1) // it moves to the front
    put(at, [name, value])
    if (f === "title") { const alt = first("alt"); if (alt >= 0) tags.splice(alt, 1, ["alt", `Podcast: ${value}`]) }
  }
  // Readers need these three: the account as the host, the show's guid and its kind.
  const fresh = showEvent({ title: written("title", form.title), owner: me, guid }).tags
  if (!tags.some(t => t[0] === "p" && String(t[1]).toLowerCase() === me && t[2] === "host")) put(first("p"), fresh.find(t => t[0] === "p"))
  if (!showGuidOf({ tags })) put(-1, fresh.find(t => t[0] === "i"))
  const kind = fresh.find(t => t[0] === "k")
  if (!tags.some(t => t[0] === "k" && t[1] === kind[1])) put(-1, kind)
  if (first("title") < 0) tags.unshift(fresh.find(t => t[0] === "title"))
  if (first("alt") < 0) tags.push(fresh.find(t => t[0] === "alt"))
  return tags
}

/** Newer than what it replaces, also when that was signed by a clock a little ahead. */
const after = old => Math.max(Math.floor(Date.now() / 1000), (old?.created_at ?? 0) + 1)

/** The owner's 10064 and 10164 with the account in them, the newest first. Each keeps its own shows, content and other
 *  tags; one that isn't there starts as a copy of the other, or is left out when a relay is down (`down`), as that one
 *  may have it. Readers use the newest of the two, so the one that was newest is dated last. */
function listTemplates(me, list, lists, down) {
  const held = kind => [...lists, list].reduce((had, l) => (l?.kind === kind && isNewer(l, had) ? l : had), null)
  const out = ownerListEvents([me]).filter(t => !down.length || !list || held(t.kind)).map(fresh => {
    const own = held(fresh.kind) ?? list
    return { ...fresh, created_at: after(own), content: own?.content ?? "", tags: [...(own?.tags ?? []).map(t => [...t]), ...(listedShows(own).has(me) ? [] : [["p", me]])] }
  }).sort((a, b) => (b.kind === list?.kind) - (a.kind === list?.kind))
  if (list && out[1]) out[0].created_at = Math.max(out[0].created_at, out[1].created_at + 1)
  return out
}

/**
 * What publishing the show signs, in order: its 10154 (the account is the host, `p … host`), then the owner's 10064 and
 * 10164 (listTemplates) with the account added to the shows already listed, so the host claim verifies (R0). Never the owner's kind 0,
 * 10002 or 10063 (ShowPublishFlow.showTemplates, as me). `previous`: the newest copy of the show being edited, `base`
 * the one the form was filled from; `guid`: for a show without one. `list`: the newest list, `lists` the newest of
 * each kind, `down` your relays that couldn't be asked.
 */
export function showTemplates(form, owner, { guid = newGuid(), list = null, lists = [], down = [], previous = null, base = previous } = {}) {
  const me = String(owner).toLowerCase()
  const show = previous
    ? { kind: KIND.nativeShow, created_at: after(previous), content: previous.content ?? "", tags: editedTags(form, me, { latest: previous, base, guid }) }
    : showEvent({ title: form.title.trim(), description: form.description.trim() || undefined, image: form.image || undefined, websites: [form.website.trim()],
      owner: me, guid, categories: [form.category.trim()], language: form.language.trim() || undefined })
  return [show, ...listTemplates(me, list, lists, down)]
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
 * shows isn't known (findOwnShow `listKnown`). An edit keeps its guid, and goes on top of a newer copy of the show, one
 * edited elsewhere while the page was open. A show that went out without its list throws with the 10154 as `show`:
 * saving again with that as `found.show` finishes it. -> the 10154 sent. `publish` / `find` are for tests.
 */
export async function publishShow(ctx, form, found, { publish = publishAction, find = findOwnShow } = {}) {
  let { show, list } = found ?? {}
  const now = await find(ctx)
  if (!show && now.slot !== "free") throw new Error(now.slot === "taken" ? AS_ME_TAKEN : asMeBlocked(now.slot))
  if (!now.listKnown) throw new Error(listUnknown(now.silent))
  if (now.list && isNewer(now.list, list)) list = now.list
  const latest = show && now.show && isNewer(now.show, show) ? now.show : show
  const [showTemplate, ...lists] = showTemplates(form, ctx.session.pubkey, { guid: showGuidOf(show) || newGuid(), list, lists: [...(found?.lists ?? []), ...(now.lists ?? [])], down: now.down ?? [], previous: latest, base: show })
  const sent = await publish(ctx, showTemplate)
  // The owner's lists after the show: a reader finds the host claim once both are out. A list that no relay took
  // leaves the show "claimed" until the next save, so it is said, not hidden.
  // The newest goes first. When it doesn't go out, the other would become the one readers use: only if it has every show.
  const failed = []
  for (const t of lists) {
    if (failed.some(f => [...listedShows(f)].some(pk => !listedShows(t).has(pk)))) { failed.push(t); continue }
    try { await publish(ctx, t) } catch { failed.push(t) }
  }
  if (failed.length === lists.length) throw Object.assign(new Error("Your show went out, but your list of shows didn't. Save again to fix it."), { show: sent.event })
  return sent.event
}
