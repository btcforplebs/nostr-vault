// Settings › Relays › Recommended (RESEARCH/NV_RELAY_SETTINGS_SIMPLE_2026_12_11.md §1.1): one section on the Relays
// page, not a tab. First the recommended starter relays you don't use in all three lists (Add = all three), then up to
// 3 relays your follows post to, most follows first (Add = Where you read), then up to 2 well-known public relays that
// answer fastest from this browser (Add = Where your posts go + Where you read). Hidden when there's nothing to add.
// Add edits RelaysPage's draft; Save publishes it.
import { useEffect, useMemo, useState } from "preact/hooks"
import { pool, RECOMMENDED_RELAYS } from "../net/pool.js"
import { sameRelay } from "../net/list-edit.js"
import { WELL_KNOWN_RELAYS, followOutboxes, followSuggestions, fastest, relayKey } from "../net/relay-suggestions.js"
import { RELAYS_WORDS as W, host } from "./settings/relays-draft.js"

export const FOLLOWS_SHOWN = 3, FAST_SHOWN = 2

/** `rows`/`urls`: the 10002 and 10050 drafts; `probes`: url -> probe result; `probe(urls)` times relays not yet asked;
 *  `add(url, target)`: target "all" | "read" | "fast". */
export function RelaysRecommended({ ctx, rows, urls, probes, probe, add, locked, readOnly }) {
  const follows = ctx.account?.follows ?? []
  const [outbox, setOutbox] = useState(null) // Map pubkey -> write relays, null while loading
  useEffect(() => {
    let live = true
    probe(WELL_KNOWN_RELAYS.filter(u => !blocked(u)))
    followOutboxes({ vault: ctx.vault, follows, relays: ctx.account?.relays?.read ?? [] })
      .then(m => { if (live) setOutbox(m) }, () => { if (live) setOutbox(new Map()) })
    return () => { live = false }
  }, [])

  const taken = rows.filter(r => r.read || r.write).map(r => r.url)
  const everywhere = u => rows.some(r => sameRelay(r.url, u) && r.read && r.write) && urls.some(x => sameRelay(x, u))
  const starters = RECOMMENDED_RELAYS.filter(u => !everywhere(u) && !blocked(u))
  // Ranked once the lists are in; one you add drops out without the rest moving.
  const suggestions = useMemo(() => outbox ? followSuggestions({ follows, outbox, taken: [...taken, ...RECOMMENDED_RELAYS], blocked }) : [], [outbox])
  useEffect(() => { if (suggestions.length) probe(suggestions.map(s => s.url)) }, [suggestions])
  const yours = new Set(taken.map(relayKey))
  const people = suggestions.filter(s => !yours.has(relayKey(s.url)) && !probes[s.url]?.why).slice(0, FOLLOWS_SHOWN)

  const ms = {}
  for (const [url, r] of Object.entries(probes)) if (r?.ms != null) ms[relayKey(url)] = r.ms
  const quick = fastest(WELL_KNOWN_RELAYS, ms, { taken: [...taken, ...RECOMMENDED_RELAYS, ...people.map(s => s.url)], blocked, limit: FAST_SHOWN })

  const picks = [
    ...starters.map(url => ({ url, sub: W.starterSub, target: "all", badge: true })),
    ...people.map(s => ({ url: s.url, sub: W.followsSub(s.follows), target: "read" })),
    ...quick.map(url => ({ url, sub: W.fastSub(ms[relayKey(url)]), target: "fast" })),
  ]
  if (!picks.length) return null
  return (
    <section class="settings-group relay-list relays-section" aria-labelledby="relays-recommended">
      <h3 class="section-label relays-head" id="relays-recommended"><span>{W.recommended}</span></h3>
      {picks.map(p => (
        <div key={p.url} class="settings-row static relay-edit-row relays-pick">
          <span class="settings-title relay-name" title={p.url}>
            <span class="relay-name-head">
              <span class="mono">{host(p.url)}</span>
              {p.badge && <span class="tag on relay-recommended">{W.recommended}</span>}
            </span>
            <span class="settings-sub muted small">{p.sub}</span>
          </span>
          {!readOnly && <button type="button" class="small primary" disabled={locked} aria-label={`${W.addButton} ${host(p.url)}`} onClick={() => add(p.url, p.target)}>{W.addButton}</button>}
        </div>
      ))}
      <p class="settings-note muted small">{W.recommendedFooter}</p>
    </section>
  )
}

/** On your blocked relays: never suggested. */
const blocked = url => !!pool.neverConnect?.(url)
