// Reactions on a message, as chips on the bubble's corner (iMessage tapbacks; Logen 12-03): one per emoji, with a count
// past one, yours marked. A custom emoji's picture loads only when `load` (you, or people you follow sent it): from a
// stranger it would tell their server you read the message, so it shows as its :shortcode:.
import { EmojiImg } from "./CustomEmoji.jsx"
import { reactionCode } from "../net/custom-emoji.js"

/** `chips`: msg-reactions.js chipsFor. `load(pubkeys)`: may this chip's picture load. `mine`: on your bubble (left corner). */
export function ReactionChips({ chips, mine = false, load = () => false }) {
  if (!chips?.length) return null
  return (
    <div class={`msg-reactions${mine ? " mine" : ""}`} role="group" aria-label="Reactions">
      {chips.map(c => {
        const code = reactionCode(c.emoji)
        const face = code && c.url && load(c.from) ? <EmojiImg code={code} url={c.url} /> : c.emoji
        return (
          <span key={c.emoji} class={`msg-chip${c.mine ? " me" : ""}`} aria-label={`${c.emoji} ${c.count}${c.mine ? ", you reacted" : ""}`}>
            {face}{c.count > 1 && <span class="msg-chip-count">{c.count}</span>}
          </span>
        )
      })}
    </div>
  )
}
