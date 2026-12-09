// The Relays feed in the Reader (the desktop layout's Feed; the phone layout's is FeedScreen with RelaysBar, #3304,
// plan RESEARCH/NV_RELAYS_FEED_PLAN_2026_12_08.md): the one feed the Reader doesn't read through the outbox. The shell
// reads exactly the relays picked on this browser (net/relays-feed.js, never synced) with the classic feed's own rule
// (net/feeds.js fetchStrangerFeed, mode "relays": web-of-trust gated, no fallback to other relays, none picked: none)
// and hands the Reader the signed events. The picker is the shell's own sheet (components/RelayPicker.jsx). While the
// Reader shows this feed, a new post goes only to those relays (relays-feed.js setComposeRelays; ReaderPane keeps it).
//   napplet:relays/state {}          -> { data: { relays: [{ url, name }], label, max } }
//   napplet:relays/page { until? }   -> { data: { events, why } }; why: "" | "none-picked" | "no-web"
//   napplet:relays/pick {}           -> opens the relay picker; a new set comes as inc nv.relays.changed
//   napplet:relays/shown { on }      -> the Reader shows (or left) the Relays feed
// The Reader's only.
import { READER_DTAG as READER } from "./first-party-list.js"
import { MAX_RELAYS, cleanRelays, hostOf, relaysLabel } from "../net/relays-feed.js"

export const RELAYS_TOPIC = "nv.relays.changed"
export const RELAYS_PAGE = 40 // the Reader's page (napplets/reader PAGE)

/** The picked set as the Reader names it. */
export function relaysState(selected) {
  const urls = cleanRelays(selected, MAX_RELAYS)
  return { relays: urls.map(url => ({ url, name: hostOf(url) })), label: urls.length ? relaysLabel(urls) : "", max: MAX_RELAYS }
}

/**
 * One page, newest first, from `selected` and nowhere else. `trust()` -> the web of trust (readers/trust.js
 * globalTrust); `blocked()` -> a Set of pubkeys; `fetch`: feeds.js fetchStrangerFeed. Nothing picked or no web: nothing
 * is asked of any relay.
 */
export async function relaysPage({ selected, until, trust, blocked, fetch }) {
  const urls = cleanRelays(selected, MAX_RELAYS)
  if (!urls.length) return { events: [], why: "none-picked" }
  const web = await trust().catch(() => null)
  if (!web?.size) return { events: [], why: "no-web" }
  const page = { limit: RELAYS_PAGE, trust: web, ...(Number.isInteger(until) && until > 0 ? { until } : {}) }
  const evs = await fetch({ mode: "relays", relays: urls }, [], page).catch(() => [])
  const out = blocked()
  return { events: evs.filter(e => !out.has(e.pubkey)), why: "" }
}

/** `selected()` -> the picked relays now. `openPicker()`, `setShown(on)`: the shell's. -> off() */
export function relaysIntents({ bus, selected, trust, blocked, fetch, openPicker, setShown }) {
  const reader = (action, run) => bus.register({ id: `shell-relays-${action}`, title: "Relays feed", archetype: "relays", actions: [action], conventions: [], deliver: (p, from) =>
    (from?.dTag !== READER ? { ok: false, error: "the Reader's only" } : run(p ?? {})) })
  const offs = [
    reader("state", () => ({ ok: true, data: relaysState(selected()) })),
    reader("page", async p => ({ ok: true, data: await relaysPage({ selected: selected(), until: p.until, trust, blocked, fetch }) })),
    reader("pick", () => { openPicker(); return { ok: true } }),
    reader("shown", p => { setShown(p.on === true); return { ok: true } }),
  ]
  return () => offs.forEach(off => off())
}

/** Whether the address is the Feed's (the Reader's feed is on screen): "#/feed", "#/feed?note=…", or none. */
export const onFeedRoute = (hash = globalThis.location?.hash ?? "") => /^(#\/?(feed([/?].*)?)?)?$/.test(hash)
/** The relays a new post goes to: the picked set while the Reader shows the Relays feed and the Feed is on screen,
 *  else null (the usual way). */
export const composeRelaysFor = ({ shown, hash, selected }) => (shown && onFeedRoute(hash) && selected.length ? cleanRelays(selected, MAX_RELAYS) : null)
