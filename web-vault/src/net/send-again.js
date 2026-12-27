// Trying again after "no relay took it": a relay may have had the post without answering, so the try sends the same
// signed post, which every relay counts once, instead of signing a second one (Apple #4269; Compose has its own,
// sync.js sameUnsent). Remembered until it goes out or the page closes.
import { publishAction } from "./actions.js"

const unsent = new Map() // "<pubkey>:<slot>" -> { made, event }

/** publishAction for `template`. The last try under `slot` that no relay took is sent again as it was signed, when it
 *  says the same (its time aside). Changed since, it is signed as it is now. */
export async function publishSame(ctx, slot, template, { publish = publishAction } = {}) {
  const key = `${ctx.session.pubkey}:${slot}`, made = JSON.stringify([template.kind, template.content, template.tags])
  const held = unsent.get(key)
  try {
    const sent = await publish(ctx, template, held?.made === made ? { signed: held.event } : {})
    unsent.delete(key)
    return sent
  } catch (e) {
    if (e?.unsent) unsent.set(key, { made, event: e.unsent })
    throw e
  }
}
