// Quotes of the user's notes that don't tag them (notifications.js fetchQuotes): the user's recent note ids they are
// asked for by, and the ones found, kept in this browser. Haven's inbox takes such a quote only from an engine that
// counts it as tagging the user, and a `#p` read never brings it back, so the Vault lists read them from here.
import { quoteTarget, rememberQuote, QUOTE_DAYS, QUOTE_MAX_IDS } from "./notifications.js"

/** The user's own note ids of the last QUOTE_DAYS, newest first, from Haven's outbox: what quotes are asked for by. */
export async function myNoteIds(vault, me, { now = Math.floor(Date.now() / 1000), max = QUOTE_MAX_IDS } = {}) {
  const evs = await vault?.outbox?.query({ kinds: [1, 1068], authors: [me], since: now - QUOTE_DAYS * 86400, limit: max }).catch(() => []) ?? []
  return [...new Set(evs.filter(e => e?.pubkey === me).sort((a, b) => b.created_at - a.created_at).map(e => e.id))].slice(0, max)
}

const QUOTES = "nv-vault-quotes"
/** Quotes kept in this browser: Haven's inbox takes them only from an engine that counts a quote as tagging the
 *  user, and even then a `#p` read can't find them, so the lists read them from here. */
export const KEEP_QUOTES = 150
/** The kept quotes, each remembered as quoting the note it was found for. -> [event] */
export function readQuotes(me, storage = globalThis.localStorage) {
  let v
  try { v = JSON.parse(storage?.getItem(`${QUOTES}:${me}`) ?? "[]") } catch { return [] }
  if (!Array.isArray(v)) return []
  const out = []
  for (const q of v) {
    const ev = q?.ev
    if (!ev || typeof ev.id !== "string" || !Array.isArray(ev.tags) || !ev.tags.some(t => (t[0] === "q" || t[0] === "e") && t[1] === q.on)) continue
    rememberQuote(ev, q.on)
    out.push(ev)
  }
  return out
}
/** Adds quotes to the kept ones (each with the note it quotes, quoteTarget), the newest KEEP_QUOTES kept. */
export function keepQuotes(me, evs, { storage = globalThis.localStorage, mine = null } = {}) {
  const fresh = evs.map(ev => ({ ev, on: quoteTarget(ev, me, mine) })).filter(q => q.on)
  if (!fresh.length) return
  let held = []
  try { const v = JSON.parse(storage?.getItem(`${QUOTES}:${me}`) ?? "[]"); if (Array.isArray(v)) held = v } catch {}
  const byId = new Map()
  for (const q of [...fresh, ...held]) if (q?.ev?.id && !byId.has(q.ev.id)) byId.set(q.ev.id, q)
  const newest = [...byId.values()].sort((a, b) => b.ev.created_at - a.ev.created_at).slice(0, KEEP_QUOTES)
  try { storage?.setItem(`${QUOTES}:${me}`, JSON.stringify(newest)) } catch {}
}
