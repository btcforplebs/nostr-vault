// Who on your web is live, for the globe's rings, the Live button and the trust card (net/wot-live.js), while the Web of
// Trust tab is on screen. Your web here is everyone on it at every hop: your circle, whoever the globe is showing, and
// all of your ranking, so a room's key prefixes are matched against everyone they could be.
import { useEffect, useMemo, useState } from "preact/hooks"
import { wotLive } from "../net/wot-live.js"
import { byPerson } from "../net/wot-live-sessions.js"
import { fetchProfiles } from "../net/profiles.js"
import { rankCopyFor } from "../net/rank-copy-store.js"
import { DEFAULT_RELAYS, uniq } from "../net/pool.js"

const NOBODY = new Set()

/** Everyone on your web. `webs`: the webs on the globe; `outer`: its far rings. -> Set */
export function everyoneOn(me, webs, outer, copy) {
  const all = new Set([me])
  for (const w of webs) if (w) for (const list of [w.follows, w.extended, w.further]) for (const pk of list) all.add(pk)
  if (copy) for (const pk of copy.people.keys()) all.add(pk)
  if (outer?.source === "ranked") for (const r of outer.rings) for (const list of [r.top, r.haze]) for (const pk of list) all.add(pk)
  return all
}

/** -> { sessions, looked, people: Map(pk -> session), or null with nobody live } */
export function useWotLive(ctx, { web, showing, outer, blocked }) {
  const me = ctx.session.pubkey, relays = ctx.account.relays.read
  const all = useMemo(() => everyoneOn(me, [web, showing === web ? null : showing], outer, rankCopyFor(me)), [me, web, showing, outer])
  const [state, setState] = useState(wotLive.get)
  useEffect(() => wotLive.on(() => setState(wotLive.get())), [])
  useEffect(() => { wotLive.set({ account: me, relays, web: all, blocked: blocked ?? NOBODY }); setState(wotLive.get()) }, [me, relays.join(), all, blocked])
  useEffect(() => wotLive.start(), []) // after `set`, so the first round asks for this account
  const people = useMemo(() => (state.sessions.length ? byPerson(state.sessions) : null), [state.sessions])
  // Their names and pictures, so a ring never waits on initials. Strangers', so kept in memory only.
  const key = people ? [...people.keys()].sort().join() : ""
  useEffect(() => { if (key) fetchProfiles(ctx.vault, key.split(","), uniq([...relays, ...DEFAULT_RELAYS]), { save: false }).catch(() => {}) }, [key])
  return { ...state, people }
}
