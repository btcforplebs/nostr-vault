// People for a new person to follow, from the iPhone's starter packs, so the first feed has posts. Each pack picks or
// drops all of its people; each person can be dropped on their own. Continue asks for FOLLOWS_NEEDED; Skip for Now
// follows nobody.

/** Five people is what builds a web of trust: the iPhone and Android rule (Logen 2026-11-26, #2601/#2602). */
export const FOLLOWS_NEEDED = 5
/** How many more people to pick before Continue turns on (0 once there are enough). */
export const followsStillNeeded = count => Math.max(0, FOLLOWS_NEEDED - count)
/** The follows step's button: "Pick N more" until 5, then "Continue with N people". */
export function followsButtonLabel(count) {
  const left = followsStillNeeded(count)
  return left ? `Pick ${left} more` : `Continue with ${count} people`
}

/** `picked`: a Set of pubkeys. */
export function FollowsStep({ packs, picked, setPicked, onContinue, onSkip }) {
  const left = followsStillNeeded(picked.size)
  const toggle = pks => {
    const s = new Set(picked), all = pks.every(pk => s.has(pk))
    pks.forEach(pk => (all ? s.delete(pk) : s.add(pk)))
    setPicked(s)
  }
  return (
    <>
      <h1 class="onboard-title">Fill Your Feed</h1>
      <p class="onboard-sub">Pick at least {FOLLOWS_NEEDED} people to start with, or skip this. Your web of trust grows from the people you follow, so your feeds show who they vouch for.</p>
      {packs.map(p => {
        const pks = p.accounts.map(a => a.pubkey)
        const all = pks.every(pk => picked.has(pk))
        return (
          <section key={p.id} class="onboard-pack">
            <label class="onboard-pack-head">
              <span><strong>{p.name}</strong><span class="muted small">{p.description}</span></span>
              <input type="checkbox" checked={all} onChange={() => toggle(pks)} aria-label={`Follow everyone in ${p.name}`} />
            </label>
            <ul>
              {p.accounts.map(a => (
                <li key={a.pubkey}>
                  <label class="onboard-person">
                    {a.picture ? <img class="avatar" src={a.picture} alt="" width="36" height="36" loading="lazy" referrerpolicy="no-referrer" onError={e => { e.currentTarget.style.visibility = "hidden" }} />
                      : <span class="avatar avatar-blank" />}
                    <span class="onboard-person-names"><span class="author-name">{a.name}</span><span class="muted small">{a.about}</span></span>
                    <input type="checkbox" checked={picked.has(a.pubkey)} onChange={() => toggle([a.pubkey])} aria-label={`Follow ${a.name}`} />
                  </label>
                </li>
              ))}
            </ul>
          </section>
        )
      })}
      <p class="muted small onboard-follow-count" aria-live="polite">
        {left ? `${picked.size} of ${FOLLOWS_NEEDED} picked: ${left} more to go.` : `${picked.size} picked. You're ready.`}
      </p>
      {/* A solid bar under the sticky Continue: the packs scroll behind it, never half-showing under the button (phones). */}
      <div class="onboard-sticky-bar">
        <button type="button" class="primary onboard-main sticky" disabled={left > 0} onClick={() => { if (!followsStillNeeded(picked.size)) onContinue() }}>
          {followsButtonLabel(picked.size)}
        </button>
        <button type="button" class="onboard-skip" onClick={onSkip}>Skip for Now</button>
      </div>
    </>
  )
}
