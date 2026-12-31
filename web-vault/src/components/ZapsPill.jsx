// The Dashboard's Zaps card: Logen's lightning pill (PLANS/NV_DASHBOARD_SATS_MOCK_2026_12_31, round 2, way 1). Always
// full: gold is zapped to you, orange is what you zapped, and the bolt sits where they meet. The numbers under it say
// how much; screen readers get those, not the picture. `toYou`, `youSent`: rows (net/dashboard-zaps.js), null when they
// couldn't be checked, undefined while still being looked for.
import { useLayoutEffect, useRef } from "preact/hooks"
import { pillPlace, sumSats } from "../net/dashboard-zaps.js"
import { move } from "./motion.js"

export const fullSats = n => n.toLocaleString("en-US")
const ARROW = { in: "M18 6 6 18M6 9v9h9", out: "M6 18 18 6M9 6h9v9" }
export const ZapArrow = ({ side, size = 18 }) => <svg class={`zpill-arrow ${side}`} viewBox="0 0 24 24" width={size} height={size} fill="none" stroke="currentColor" stroke-width="2.4" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d={ARROW[side]} /></svg>

const WORDS = { in: ["sats zapped to you", "zaps to you"], out: ["sats you zapped", "zaps you sent"] }

/** One side's number, which opens its zaps, or "Couldn't check", which looks again. */
function Side({ side, sats, onOpen, onRetry }) {
  const [label, short] = WORDS[side]
  if (sats === null) return (
    <button type="button" class={`zpill-num ${side}`} onClick={onRetry} aria-label={`Couldn’t check ${short}. Try again`}>
      <strong class="zpill-miss">Couldn’t check</strong><span>{short} · Try again</span></button>
  )
  return (
    <button type="button" class={`zpill-num ${side}`} data-side={side} onClick={() => onOpen(side)}
      aria-label={sats === undefined ? `Looking for ${short}` : `${fullSats(sats)} ${label}, last 24 hours`}>
      <strong><ZapArrow side={side} />{sats === undefined ? "…" : fullSats(sats)}</strong><span>{label}</span></button>
  )
}

/** `moved`: a ref the dashboard keeps, so the bolt slides once each time it opens, not on the way back from the list. */
export function ZapsCard({ toYou, youSent, onOpen, onRetry, moved }) {
  const box = useRef(null)
  const looking = toYou === undefined || youSent === undefined
  const sum = rows => (rows === undefined ? undefined : sumSats(rows))
  const a = sum(toYou), b = sum(youSent)
  const { state, bolt } = looking ? { state: "empty", bolt: "50%" } : pillPlace(a, b)
  // The sides fill from their ends and the bolt slides from the middle, once. Reduce Motion: already there (motion.js).
  useLayoutEffect(() => {
    if (looking || moved.current || !box.current) return
    moved.current = true
    const el = box.current
    return move(el, left => el.style.setProperty("--left", String(Math.max(0, left))))
  }, [looking])
  const fill = (side, sats) => sats === null ? <i class={`zpill-fill ${side} missing`} onClick={onRetry} />
    : sats > 0 && !looking && <i class={`zpill-fill ${side}`} onClick={() => onOpen(side)} />
  return (
    <section class="fdash-card zpill-card">
      <h3 class="fdash-card-head"><svg class="zpill-arrow in" viewBox="0 0 24 24" width="16" height="16" fill="currentColor" aria-hidden="true"><path d="M13 2 4 14h7l-1 8 9-12h-7z" /></svg>Zaps<span class="zpill-when">last 24 hours</span></h3>
      <div class={`zpill is-${state}`} ref={box} style={{ "--bolt": bolt }} aria-hidden="true">
        <div class="zpill-rim"><div class="zpill-well">{fill("in", a)}{fill("out", b)}</div></div>
        <svg class="zpill-bolt" viewBox="-20 -39 40 78" width="40" height="78"><polygon points="9,-36 -15,5 -2,5 -9,36 15,-5 2,-5" /></svg>
      </div>
      <div class="zpill-nums">
        <Side side="in" sats={a} onOpen={onOpen} onRetry={onRetry} />
        <Side side="out" sats={b} onOpen={onOpen} onRetry={onRetry} />
      </div>
      {!looking && a === 0 && b === 0 && <p class="zpill-note">No zaps in the last 24 hours</p>}
    </section>
  )
}
