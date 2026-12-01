// Settings › Calls (Logen 2026-12-01): how long a call rings, and how old a call signal may be before it's ignored
// (net/calls/call-settings.js). Both apply to the next call. The note says what a call shows the other person.
import { useState } from "preact/hooks"
import { Section } from "./Section.jsx"
import { RING_CHOICES, STALE_CHOICES, ringSeconds, setRingSeconds, staleSeconds, setStaleSeconds } from "../../net/calls/call-settings.js"
import { CALLS_NOTE } from "../../components/calls/call-view.js"

export function CallsPage() {
  const [ring, setRing] = useState(ringSeconds)
  const [stale, setStale] = useState(staleSeconds)
  return (
    <Section label="Calls" note={CALLS_NOTE}>
      <label class="settings-row static">
        <span class="settings-title">Ring for</span>
        <select class="settings-select" value={ring} onChange={e => setRing(setRingSeconds(e.currentTarget.value))}>
          {RING_CHOICES.map(s => <option key={s} value={s}>{s} seconds</option>)}
        </select>
      </label>
      <label class="settings-row static">
        <span class="settings-title">Ignore call signals older than</span>
        <select class="settings-select" value={stale} onChange={e => setStale(setStaleSeconds(e.currentTarget.value))}>
          {STALE_CHOICES.map(s => <option key={s} value={s}>{s} seconds</option>)}
        </select>
      </label>
    </Section>
  )
}
