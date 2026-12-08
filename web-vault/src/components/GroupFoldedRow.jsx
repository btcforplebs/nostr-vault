// A group message held back by net/group-web-fold.js (Apple Views/Groups/GroupFoldedRow.swift): where its bubble would
// be, a muted pill saying what it holds and who sent it, and Reveal. No words, no photos or videos, no avatar picture
// (a plain glyph instead), no reactions or hold menu until Reveal.
import { AuthorName } from "./NoteCard.jsx"
import { ago } from "./time.js"
import { FOLDS, foldContents, foldLabel } from "../net/group-web-fold.js"

export function GroupFoldedRow({ m, fold, onReveal }) {
  const label = foldLabel(fold, foldContents(m.text))
  return (
    <div class="dm-line group-folded">
      <span class="dm-face group-folded-face" aria-hidden="true">{fold === FOLDS.blocked ? "✋" : "?"}</span>
      <div class="group-folded-body">
        <span class="group-sender small"><AuthorName pubkey={m.from} /></span>
        <button type="button" class="group-folded-pill" onClick={onReveal} aria-label={`${label}. Reveal`}>
          <span class="group-folded-label">{label}</span><span class="group-folded-reveal">Reveal</span>
        </button>
        <span class="dm-meta">{ago(m.at)}</span>
      </div>
    </div>
  )
}
