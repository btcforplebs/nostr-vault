// The Song form's "Split zaps" part (Apple SongSplitEditor, Android ZapSplitEditor): people who share this song's zaps
// (NIP-57 zap tags), each with a weight from 1 to 100 and their share shown. Empty: every zap goes to you, as before.
// Adding the first person adds you too, at weight 1 (song-publish.js addSplit).
import { useEffect, useState } from "preact/hooks"
import { Avatar } from "../../components/Avatar.jsx"
import { useProfile } from "../../components/useProfile.js"
import { actionContext } from "../../net/actions.js"
import { fetchProfiles } from "../../net/profiles.js"
import { addSplit, clampWeight, splitPercent } from "./song-publish.js"

export function SongSplitEditor({ splits, owner, onChange }) {
  const [entry, setEntry] = useState("")
  const [problem, setProblem] = useState("")
  const pks = splits.map(s => s.pubkey).join(",")
  useEffect(() => {
    const ctx = actionContext()
    if (ctx && pks) fetchProfiles(ctx.vault, pks.split(","), ctx.account.relays.read, { save: false }).catch(() => {})
  }, [pks])
  const add = () => {
    const r = addSplit(splits, entry, owner)
    setProblem(r.error ?? "")
    if (!r.error) { onChange(r.splits); setEntry("") } else if (r.error === "Already in the split.") setEntry("")
  }
  const weigh = (pk, w) => onChange(splits.map(s => (s.pubkey === pk ? { ...s, weight: clampWeight(w) } : s)))
  return (
    <fieldset class="song-splits">
      <legend>Split zaps</legend>
      <p class="muted small">{splits.length ? "Each zap is shared by weight." : "Zaps for this song go to you. Add people to share them."}</p>
      {splits.length > 0 && <ul class="song-split-rows">{splits.map(s => <SplitRow key={s.pubkey} split={s} me={s.pubkey === owner}
        percent={splitPercent(s, splits)} onWeight={w => weigh(s.pubkey, w)} onRemove={() => onChange(splits.filter(x => x.pubkey !== s.pubkey))} />)}</ul>}
      <div class="song-row">
        <input class="grow" name="split-add" placeholder="npub of someone to add" value={entry} autocomplete="off" autocapitalize="off" spellcheck={false}
          onInput={e => setEntry(e.currentTarget.value)} onKeyDown={e => { if (e.key === "Enter") { e.preventDefault(); if (entry.trim()) add() } }} />
        <button type="button" class="small" disabled={!entry.trim()} onClick={add}>Add</button>
      </div>
      {problem && <p class="small song-err" role="alert">{problem}</p>}
    </fieldset>
  )
}

function SplitRow({ split, me, percent, onWeight, onRemove }) {
  const p = useProfile(split.pubkey)
  const name = me ? "You" : p?.name || `${split.pubkey.slice(0, 8)}…`
  return (
    <li class="song-split-row">
      <Avatar pubkey={split.pubkey} size={28} />
      <span class="song-split-name">{name}</span>
      <span class="muted song-split-pct">{percent}%</span>
      <input type="number" min="1" max="100" step="1" class="song-split-weight" aria-label={`Weight for ${name}`} value={split.weight}
        onChange={e => onWeight(e.currentTarget.value)} />
      <button type="button" class="small song-split-remove" aria-label={`Remove ${name}`} title="Remove" onClick={onRemove}>✕</button>
    </li>
  )
}
