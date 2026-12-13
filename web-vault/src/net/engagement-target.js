// Which note a reaction, repost or zap receipt is for (the iPhone's EngagementTarget.swift). A relay answers
// `#e: [id]` with every event that names `id` in any `e` tag, and older clients copy the note's own `e` tags into
// their reaction, so an event must be counted on its target only, or a note shows its root's or a reply's reactions.

/** The note id: for a reaction (7) the last `e` tag (NIP-25), for a repost (6) or zap receipt (9735) the first. */
export function engagementTarget(ev) {
  const es = (Array.isArray(ev?.tags) ? ev.tags : []).filter(t => Array.isArray(t) && t.length >= 2 && t[0] === "e")
  if (ev?.kind === 7) return es.at(-1)?.[1] ?? null
  if (ev?.kind === 6 || ev?.kind === 9735) return es[0]?.[1] ?? null
  return null
}
