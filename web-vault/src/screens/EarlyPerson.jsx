// Someone else's profile opened from a link while Haven is still starting (haven.wasm is 4.9 MB; 5 s of a cold start
// on a phone line went to it while the screen showed "Starting your relay…", profile-load audit 2026-12-07 #5). It
// draws the same PersonScreen from the relays, as the guest view does (memory vault), with the account read early
// (net/sync.js fetchAccount) for its relays and follows, so the web of trust judges them as it will once the app
// opens. Read-only until then: Follow, Zap and the rest wait for the real app, which takes over when Haven is up and
// draws the profile again from what this one already fetched (net/person.js and net/profiles.js keep it in memory).
import { useEffect, useMemo, useState } from "preact/hooks"
import { PersonScreen } from "./lazy-screens.js"
import { memoryVault } from "../guest/memory-vault.js"
import { guestSigner } from "../guest/guest.js"
import { accountFrom } from "../net/sync.js"
import { Splash } from "../components/Loading.jsx"

/** `early`: main.jsx's fetchAccount for the signed-in account; `pubkey`: the profile the link opens. */
export function EarlyPerson({ session, early, pubkey }) {
  const [account, setAccount] = useState(null)
  useEffect(() => {
    let live = true
    early?.events.then(evs => { if (live) setAccount({ ...accountFrom(evs), loaded: false }) }, () => {})
    return () => { live = false }
  }, [early])
  const ctx = useMemo(() => account && ({
    early: true, vault: memoryVault(), session, signer: guestSigner(), account, signOut: () => {}, reloadAccount: async () => {},
  }), [account, session?.pubkey])
  // Until the account is in, its follows are unknown, and the web would call everyone outside it for a moment.
  if (!ctx) return <Splash>Starting your relay…</Splash>
  return <div class="app"><PersonScreen key={pubkey} ctx={ctx} pubkey={pubkey} /></div>
}

/** Whether the app, still starting, opens on someone else's profile: a link to it. */
export const opensOnPerson = (route, arg, me) => route === "profile" && /^[0-9a-f]{64}$/.test(arg ?? "") && arg !== me
