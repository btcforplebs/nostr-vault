// A livestream's reactions on screen (voice room plan §5b): the kind 7 feed (live-reactions.js) into one burst
// (net/reaction-burst.js), and sending one. Faces in a bubble load only for people inside your web and the host
// (useWebTrust, the chat's gate); blocked and muted people's reactions are dropped.
import { useEffect } from "preact/hooks"
import { useBlocks } from "../components/useBlocks.js"
import { useWebTrust } from "../components/useWebTrust.js"
import { useReactionBurst } from "../components/ReactionOverlay.jsx"
import { pool } from "../net/pool.js"
import { appendClientTag } from "../net/client-tag.js"
import { checkSigned } from "../net/sync.js"
import { chatRelays } from "./live.js"
import { openReactionFeed, reactionRow, reactionTemplate } from "./live-reactions.js"

/** -> { bubbles, faceOk(pubkey), canSend, send(emoji) } */
export function useLiveReactions(ctx, s) {
  const reactions = useReactionBurst(s.address)
  const { blocked } = useBlocks(ctx)
  const web = useWebTrust(ctx)
  const me = ctx.session?.pubkey ?? null
  useEffect(() => openReactionFeed({ pool, relays: chatRelays(s), stream: s,
    onEvent: ev => { const r = reactionRow(ev, s.address, { hidden: blocked, me }); if (r) reactions.add(r) } }), [s.address, blocked.size, me])
  const canSend = !!ctx.signer && !ctx.signer.readOnly
  const host = [s.host, s.author].filter(Boolean)
  return {
    bubbles: reactions.bubbles,
    faceOk: pk => web.inside(pk, host),
    canSend,
    /** Signs a kind 7 for the stream and sends it the way a chat line goes (the chat relays). It shows at once; the
     *  relays' echo is the same id, so it isn't counted twice. -> true when a relay took it */
    async send(emoji) {
      if (!canSend || !reactions.allow()) return false
      const t = reactionTemplate(s, emoji)
      const template = { ...t, tags: appendClientTag(t.tags, t.kind) }
      const ev = checkSigned(await ctx.signer.signEvent(template), template, me)
      reactions.add({ id: ev.id, from: ev.pubkey, emoji, at: Date.now(), mine: true })
      const results = await Promise.allSettled(pool.publish(chatRelays(s), ev))
      return results.some(r => r.status === "fulfilled")
    },
  }
}
