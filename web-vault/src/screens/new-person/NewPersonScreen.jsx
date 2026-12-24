// The first screens of someone the Linux app just made a key for (net/new-person.js says who): name and photo, people to
// follow, relays, then Start Exploring. Name and photo, and relays, can be skipped, and what was skipped isn't published;
// at least 5 people to follow can't (FollowsStep.jsx). Closing the app
// halfway is fine: every change is kept, and the next open starts on the same step. The key and its password are the
// app's own windows; nothing here asks for either. Nothing is uploaded, signed or sent before the last step.
import { useEffect, useMemo, useRef, useState } from "preact/hooks"
import { NEW_ACCOUNT_RELAYS, starterPacks } from "../../net/new-account.js"
import { loadProgress, saveProgress } from "../../net/new-person.js"
import { StarterRelays } from "../../components/StarterRelays.jsx"
import { ProfileStep } from "./ProfileStep.jsx"
import { FollowsStep, followsStillNeeded } from "./FollowsStep.jsx"
import { StartStep } from "./StartStep.jsx"

if (import.meta.env) import("../../styles/onboarding.css")

export const STEPS = ["profile", "follows", "relays", "start"]

/** Where to open: what was kept (net/new-person.js), or the start. Only people the packs offer count as picked, and with
 *  too few of them it opens on the follows step at the latest, whatever step was kept. */
export function startFrom(kept, packs) {
  const offered = new Set(packs.flatMap(k => k.accounts.map(a => a.pubkey)))
  const first = packs.filter(k => k.on).flatMap(k => k.accounts.map(a => a.pubkey))
  const p = { step: "profile", name: "", photo: null, picture: null, relays: NEW_ACCOUNT_RELAYS, skipped: {}, ...kept }
  const picked = [...new Set(Array.isArray(kept?.picked) ? kept.picked : first)].filter(pk => offered.has(pk))
  const past = STEPS.indexOf(p.step) > STEPS.indexOf("follows")
  return { ...p, picked, step: past && followsStillNeeded(picked.length) ? "follows" : p.step }
}

/** `person`: useNewPerson's { at, existing }. `onDone(events)`: the first events, signed; null when the account turned out to have lists already. `send`: for tests. */
export function NewPersonScreen({ session, signer, person, onDone, send }) {
  const packs = useMemo(() => starterPacks(), [])
  const [p, setP] = useState(() => startFrom(loadProgress(session.pubkey), packs))
  const at = Math.max(0, STEPS.indexOf(p.step)), step = STEPS[at]
  const set = change => setP(old => ({ ...old, ...change }))
  useEffect(() => saveProgress(session.pubkey, p), [p])
  const top = useRef()
  // Each step starts at its heading, for a screen reader and for a long step in a small window.
  useEffect(() => { top.current?.focus(); globalThis.scrollTo?.(0, 0) }, [step])

  const go = (skip, change) => setP(old => ({ ...old, ...change, skipped: { ...old.skipped, [step]: skip }, step: STEPS[at + 1] }))
  const next = () => go(false), skip = () => go(true)
  const back = () => set({ step: STEPS[at - 1] })

  return (
    <main class="onboard">
      <header class="onboard-head">
        {at > 0 && <button type="button" class="small" onClick={back}>‹ Back</button>}
        <ol class="onboard-dots" aria-label={`Step ${at + 1} of ${STEPS.length}`}>
          {STEPS.map((s, i) => <li key={s} class={i === at ? "on" : i < at ? "done" : ""} />)}
        </ol>
      </header>
      <div class="onboard-body" ref={top} tabIndex={-1}>
        {step === "profile" && <ProfileStep name={p.name} photo={p.photo} onName={name => set({ name })} onPhoto={photo => set({ photo, picture: null })}
          onContinue={next} onSkip={() => go(true, { name: "", photo: null, picture: null })} />}
        {step === "follows" && <FollowsStep packs={packs} picked={new Set(p.picked)} setPicked={picked => set({ picked: [...picked] })} onContinue={next} />}
        {step === "relays" && <StarterRelays relays={p.relays} setRelays={relays => set({ relays })} onContinue={next} onSkip={skip} />}
        {step === "start" && <StartStep session={session} signer={signer} person={person} onDone={onDone} set={set} send={send}
          choices={{ name: p.name, photo: p.photo, picture: p.picture, follows: p.picked, relays: p.skipped.relays ? [] : p.relays }} />}
      </div>
    </main>
  )
}
