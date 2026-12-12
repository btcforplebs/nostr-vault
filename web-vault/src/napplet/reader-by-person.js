// The By person feed in the Reader (the desktop layout's Feed; the phone layout's is readers/ByPersonScreen.jsx). The
// shell works the list out from Haven /feed with the phone layout's own rules (net/by-person.js) and keeps last-seen
// in its own storage, so both layouts on this browser agree on who is new. Nothing here asks a relay: /feed is filled
// by the Following feed's sync (net/by-person-sync.js runs it when none ran lately; a list it changed comes as inc
// nv.byperson.changed).
//   napplet:byperson/rows {}                 -> { data: { rows: [{ pubkey, count, latest }] } }
//   napplet:byperson/notes { pubkey, until? } -> { data: { events } }; marks that person seen on the first page
// The Reader's only.
import { READER_DTAG as READER } from "./first-party-list.js"
import { loadSeen, markSeen, personRows, readByPerson, readPerson } from "../net/by-person.js"

export const BY_PERSON_TOPIC = "nv.byperson.changed"
const HEX = /^[0-9a-f]{64}$/
const nowS = () => Math.floor(Date.now() / 1000)

/** The list for `me`: followed people who posted this week (count 0 once read), blocked people left out. */
export async function byPersonRows({ vault, me, follows, blocked, storage = globalThis.localStorage, now = nowS() }) {
  const evs = await readByPerson(vault, follows, now).catch(() => [])
  const out = blocked()
  return personRows(evs, follows, loadSeen(me, storage), now).filter(r => !out.has(r.pubkey))
}

/** One person's notes; the first page (no `until`) marks them seen. A bad pubkey or `until` asks nothing. */
export async function byPersonNotes({ vault, me, pubkey, until, storage = globalThis.localStorage, now = nowS() }) {
  if (!HEX.test(pubkey ?? "")) return []
  const page = Number.isInteger(until) && until > 0 ? until : undefined
  if (!page) markSeen(me, pubkey, now, storage, now)
  return readPerson(vault, pubkey, { until: page }).catch(() => [])
}

/** `ctx()` -> { vault, me, follows }; `blocked()` -> a Set; `freshen()` -> Promise<boolean> (a sync ran), then
 *  `tell()` emits BY_PERSON_TOPIC to the Reader. -> off() */
export function byPersonIntents({ bus, ctx, blocked, freshen = async () => false, tell = () => {} }) {
  const reader = (action, run) => bus.register({ id: `shell-byperson-${action}`, title: "By person", archetype: "byperson", actions: [action], conventions: [], deliver: (p, from) =>
    (from?.dTag !== READER ? { ok: false, error: "the Reader's only" } : run(p ?? {})) })
  const offs = [
    reader("rows", async () => {
      freshen().then(ran => { if (ran) tell() }).catch(() => {})
      return { ok: true, data: { rows: await byPersonRows({ ...ctx(), blocked }) } }
    }),
    reader("notes", async p => ({ ok: true, data: { events: await byPersonNotes({ ...ctx(), pubkey: p.pubkey, until: p.until }) } })),
  ]
  return () => offs.forEach(off => off())
}
