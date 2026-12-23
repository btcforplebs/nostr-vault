// The Podcasts tab's discovery (Audio plan B5 + B6): asks the relays once per account and follow list for 15 minutes
// (podcast-discovery.js), and judges what came back with the open account's gate every time it changes, so a follow,
// block or mute re-sorts the rows without asking again.
import { useEffect, useMemo, useState } from "preact/hooks"
import { useBlocks } from "../../components/useBlocks.js"
import { useGateWeb } from "../../components/useGateWeb.js"
import { DEFAULT_RELAYS } from "../../net/pool.js"
import { discoverPodcasts } from "./podcast-discovery.js"
import { discoveryResult, KIND } from "./podcast-discovery-index.js"
import { boostedRows } from "./podcast-boosts.js"

export const STALE_AFTER_MS = 15 * 60_000
let held = null // { key, at, index: Promise }
let found = null // the newest judged result
/** What the Podcasts page found this page load, or null (boost-lookup.js). */
export const foundPodcasts = () => found

export function usePodcastDiscovery(ctx) {
  const { blocked } = useBlocks(ctx)
  const gate = useGateWeb(ctx, blocked)
  const follows = ctx?.account?.follows ?? []
  const read = ctx?.account?.relays?.read?.length ? ctx.account.relays.read : DEFAULT_RELAYS
  const key = `${ctx?.session?.pubkey}|${follows.length}|${follows[0] ?? ""}`
  const [index, setIndex] = useState(held?.key === key ? held.done ?? null : null)
  const [tick, setTick] = useState(0)
  useEffect(() => {
    let live = true
    if (held?.key !== key || Date.now() - held.at > STALE_AFTER_MS || tick) {
      const run = { key, at: Date.now(), done: null }
      run.index = discoverPodcasts({ vault: ctx.vault, follows, readRelays: read, gate }).catch(() => null)
      run.index.then(i => { run.done = i })
      held = run
      setIndex(null)
    }
    held.index.then(i => live && setIndex(i))
    return () => { live = false }
  }, [key, tick])
  const result = useMemo(() => (index ? (found = discoveryResult(index, gate)) : null), [index, gate])
  const boosted = useMemo(() => (index ? boostedFrom(index, follows, gate) : []), [index, gate, key])
  return { result, boosted, loading: !index, refresh: () => setTick(t => t + 1), gate }
}

/** "Boosted by people you follow" from what discovery already holds (podcast-boosts.js). */
export function boostedFrom(index, follows, gate, now) {
  const notes = [...index.others.values()].filter(e => e.kind === KIND.note)
  return boostedRows({ receipts: [...(index.receipts?.values() ?? [])], notes, follows, gate, now })
}

/** For tests: forget the held discovery. */
export const forgetPodcastDiscovery = () => { held = null; found = null }
