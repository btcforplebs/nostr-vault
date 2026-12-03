// "Active recently" in a group (spec RESEARCH/NV_MESSAGES_PRESENCE_2026_12_03.md §4): who posted in it in the last
// 10 minutes, from the messages already loaded. Nothing is sent and nothing new is learned, so it needs no opt-in.
// Not called "Online": someone reading without posting never shows up. Apple twin Models/Groups/GroupActivity.swift.

export const ACTIVE_WINDOW = 10 * 60

/** posts: [{ from, at }] (seconds). -> pubkeys, newest poster first, each once, never yourself or someone you block. */
export function activeRecently(posts, { me = "", now = Math.floor(Date.now() / 1000), blocked = new Set() } = {}) {
  const since = now - ACTIVE_WINDOW
  const seen = new Set([String(me).toLowerCase()])
  const out = []
  for (const p of [...(posts ?? [])].filter(p => typeof p?.from === "string" && p.from && Number.isFinite(p.at) && p.at >= since).sort((a, b) => b.at - a.at)) {
    const pk = p.from.toLowerCase()
    if (seen.has(pk) || blocked.has(pk)) continue
    seen.add(pk); out.push(pk)
  }
  return out
}
