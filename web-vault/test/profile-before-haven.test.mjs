// Profile load audit 2026-12-07 #5: a link to someone's profile draws it from the relays while Haven is still starting,
// instead of "Starting your relay…" until haven.wasm (4.9 MB) is in.
import test from "node:test"
import assert from "node:assert/strict"
import { readFileSync } from "node:fs"
import { generateSecretKey, getPublicKey, finalizeEvent } from "nostr-tools/pure"
import { registerHooks } from "node:module"
import { fileURLToPath } from "node:url"
import { transformSync } from "rolldown/utils"
import { accountFrom } from "../src/net/sync.js"

registerHooks({
  load(url, context, next) {
    if (url.endsWith(".css")) return { format: "module", source: "", shortCircuit: true }
    if (!url.endsWith(".jsx")) return next(url, context)
    const p = fileURLToPath(url)
    const { code, errors } = transformSync(p, readFileSync(p, "utf8"), { jsx: { runtime: "automatic", importSource: "preact" } })
    if (errors.length) throw new Error(errors.map(e => e.message).join("\n"))
    return { format: "module", source: code, shortCircuit: true }
  },
})
const { opensOnPerson } = await import("../src/screens/EarlyPerson.jsx")

const me = getPublicKey(generateSecretKey()), them = getPublicKey(generateSecretKey())

test("only someone else's profile, by hex key, opens early", () => {
  assert.equal(opensOnPerson("profile", them, me), true)
  assert.equal(opensOnPerson("profile", me, me), false, "your own profile reads Haven's outbox")
  assert.equal(opensOnPerson("profile", "", me), false)
  assert.equal(opensOnPerson("profile", "npub1xyz", me), false)
  assert.equal(opensOnPerson("feed", them, me), false)
})

test("the early account carries the follows and relays the web of trust needs", () => {
  const sk = generateSecretKey()
  const k3 = finalizeEvent({ kind: 3, created_at: 10, tags: [["p", them]], content: "" }, sk)
  const rl = finalizeEvent({ kind: 10002, created_at: 10, tags: [["r", "wss://read.example", "read"]], content: "" }, sk)
  const a = accountFrom([k3, rl])
  assert.deepEqual(a.follows, [them])
  assert.ok(a.relays.read.includes("wss://read.example"))
})

test("main.jsx draws EarlyPerson ahead of the starting splash, never on a box", () => {
  const src = readFileSync(new URL("../main.jsx", import.meta.url), "utf8")
  const early = src.indexOf("opensOnPerson(route, arg, session.pubkey)) return <EarlyPerson")
  const splash = src.indexOf("if (!vault || !account) return <Splash>Starting your relay…</Splash>")
  assert.ok(early > 0 && splash > early, "EarlyPerson comes first")
  assert.match(src.slice(early - 80, early), /!BOX/)
  assert.match(src, /setEarlyAsk\(early\)/)
})
