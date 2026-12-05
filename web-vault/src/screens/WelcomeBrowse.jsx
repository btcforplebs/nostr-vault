// Welcome's "Just look around": find anyone by name, npub or NIP-05 and open their profile as a guest.
import { useEffect, useRef, useState } from "preact/hooks"
import { namesAKey, resolvePubkey } from "../signer/readonly.js"
import { searchPeople } from "../net/search.js"
import { putProfile } from "../net/profiles.js"
import { PersonRow } from "../components/PersonRow.jsx"

const SEARCH = "M11 18a7 7 0 1 0 0-14 7 7 0 0 0 0 14zM20 20l-4-4"

/** An npub, NIP-05 or hex opens that profile; a name is searched, and tapping a person opens theirs. */
export function Browse() {
  const [q, setQ] = useState("")
  const [people, setPeople] = useState(null) // null: no search yet; []: searched, nobody
  const [busy, setBusy] = useState(false)
  const [err, setErr] = useState("")
  const seq = useRef(0) // a slow answer to an older search must not replace a newer one
  const open = pk => { location.hash = `#/profile/${pk}` }
  const input = useRef(null)
  useEffect(() => input.current?.focus(), []) // opened by "Just look around": ready to type

  const submit = async e => {
    e.preventDefault()
    const text = q.trim()
    if (!text) return
    const n = ++seq.current
    setBusy(true); setErr(""); setPeople(null)
    try {
      if (namesAKey(text)) return open(await resolvePubkey(text))
      const found = await searchPeople(text)
      if (n !== seq.current) return
      found.forEach(putProfile)
      setPeople(found.map(ev => ev.pubkey))
    } catch (e) { if (n === seq.current) setErr(String(e?.message ?? e)) } finally { if (n === seq.current) setBusy(false) }
  }

  return (
    <form class="welcome-browse" role="search" onSubmit={submit}>
      <label class="welcome-search">
        <span class="sr-only">Find anyone on Nostr by name, npub or NIP-05</span>
        <svg viewBox="0 0 24 24" width="18" height="18" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" aria-hidden="true"><path d={SEARCH} /></svg>
        <input type="search" value={q} onInput={e => { setQ(e.currentTarget.value); setPeople(null); setErr("") }} placeholder="Name, npub or NIP-05"
          ref={input} autocapitalize="off" autocorrect="off" spellcheck={false} enterkeyhint="search" />
        <button type="submit" class="small" disabled={busy || !q.trim()} aria-busy={busy || undefined}>{busy ? "Looking…" : "Go"}</button>
      </label>
      <div class="welcome-results" aria-live="polite">
        {people?.length === 0 && <p class="muted small">Nobody found by that name. Try their npub or NIP-05.</p>}
        {people?.length > 0 && people.map(pk => <PersonRow key={pk} pubkey={pk} onClick={() => open(pk)} />)}
        {err && <p class="error small">{err}</p>}
      </div>
    </form>
  )
}
