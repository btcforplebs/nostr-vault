// A mint's NUT-06 info (GET <mint>/v1/info) and keysets, read before the wallet exists, so the set-up can show a pasted
// mint's name and whether it takes sats (design §2). The engine checks the mint again when Create adds it (add_mint).
// Twin of the iPhone's Services/Cashu/CashuMintProbe.swift (A3 #3531). Mints answer browsers (CORS *).
import { displayHost, normalizeMint } from "./mints.js"

export const PROBE_LINES = {
  notAMintURL: "That isn't a mint URL. It should start with https://.",
  unreachable: "Couldn't reach that mint. Check the URL and try again.",
  notAMint: "That address didn't answer like a Cashu mint.",
}
export const NO_SATS = "This mint doesn't take sats."

/** The mint's name from its info, or null when it isn't a mint's info. Not whether it takes sats: many mints send
 *  "methods": null, so that comes from the keysets (hasSatKeyset). */
export function parseMintName(info, url) {
  if (!info || typeof info !== "object" || info.nuts == null) return null
  const name = typeof info.name === "string" ? info.name.trim() : ""
  return name || displayHost(url)
}

/** The engine's activeKeyset rule (haven-go/wallet/keyset.go): an active keyset in unit "sat". null when it isn't a
 *  keysets reply. */
export function hasSatKeyset(reply) {
  if (!reply || !Array.isArray(reply.keysets)) return null
  return reply.keysets.some(k => k?.active === true && k?.unit === "sat")
}

/** { ok: true, info: { url, name, takesSats } } or { ok: false, why } (a PROBE_LINES key). */
export async function checkMint(raw, get = getJson) {
  const url = normalizeMint(raw)
  if (!url) return { ok: false, why: "notAMintURL" }
  const [info, sets] = await Promise.all([get(url + "/v1/info"), get(url + "/v1/keysets")])
  if (info === undefined) return { ok: false, why: "unreachable" }
  const name = parseMintName(info, url)
  const sat = hasSatKeyset(sets)
  if (name == null || sat == null) return { ok: false, why: "notAMint" }
  return { ok: true, info: { url, name, takesSats: sat } }
}

/** The JSON of a 200 answer; undefined when it didn't come, null when it wasn't JSON. */
async function getJson(url, ms = 10_000) {
  const ctl = new AbortController()
  const t = setTimeout(() => ctl.abort(), ms)
  try {
    const r = await fetch(url, { headers: { Accept: "application/json" }, signal: ctl.signal, credentials: "omit" })
    if (!r.ok) return undefined
    return await r.json().catch(() => null)
  } catch { return undefined } finally { clearTimeout(t) }
}
