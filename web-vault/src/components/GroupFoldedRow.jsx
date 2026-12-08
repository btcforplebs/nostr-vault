// A group message held back by net/group-web-fold.js (Apple Views/Groups/GroupFoldedRow.swift): where its bubble would
// be, a muted pill saying what it holds and who sent it, and Reveal. No words, no photos or videos, no avatar picture
// (a plain glyph instead), no reactions or hold menu until Reveal.
import { npubEncode } from "nostr-tools/nip19"
import { useProfile } from "./useProfile.js"
import { ago } from "./time.js"
import { FOLDS, foldContents, foldLabel } from "../net/group-web-fold.js"

/** The sender's name as plain text: no NIP-30 :shortcode: images (AuthorName draws those from the sender's own kind 0
 *  emoji tags, so a stranger's name could make a folded row fetch from their server). */
function PlainName({ pubkey }) {
  const p = useProfile(pubkey)
  return <span class="author-name">{p?.display_name || p?.name || npubEncode(pubkey).slice(0, 12) + "…"}</span>
}

export function GroupFoldedRow({ m, fold, onReveal }) {
  const label = foldLabel(fold, foldContents(m.text, m.tags))
  return (
    <div class="dm-line group-folded" data-id={m.id}>
      <span class="dm-face group-folded-face" aria-hidden="true">{fold === FOLDS.blocked ? "✋" : "?"}</span>
      <div class="group-folded-body">
        <span class="group-sender small"><PlainName pubkey={m.from} /></span>
        <button type="button" class="group-folded-pill" onClick={onReveal} aria-label={`${label}. Reveal`}>
          <span class="group-folded-label">{label}</span><span class="group-folded-reveal">Reveal</span>
        </button>
        <span class="dm-meta">{ago(m.at)}</span>
      </div>
    </div>
  )
}
