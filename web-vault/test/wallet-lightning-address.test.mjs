// The lightning address (lud16) moved from Edit Profile to Wallet & Zaps, the page the top-left bolt on Profile opens
// (Logen 8064d0c2). Saving it publishes a kind 0 through Edit Profile's save with only lud16 changed. Throwaway keys,
// fake relays: nothing leaves the machine.
import test from "node:test"
import assert from "node:assert/strict"
import { readFileSync } from "node:fs"
import { registerHooks } from "node:module"
import { fileURLToPath } from "node:url"
import { transformSync } from "rolldown/utils"
import { generateSecretKey, getPublicKey, finalizeEvent } from "nostr-tools/pure"

registerHooks({
  load(url, context, next) {
    if (!url.endsWith(".jsx")) return next(url, context)
    const path = fileURLToPath(url)
    const { code } = transformSync(path, readFileSync(path, "utf8"), { jsx: { runtime: "automatic", importSource: "preact" } })
    return { format: "module", source: code, shortCircuit: true }
  },
})
const { saveLightningAddress, lightningAddressError } = await import("../src/screens/WalletLightningAddress.jsx")

const src = f => readFileSync(new URL(`../src/${f}`, import.meta.url), "utf8")
const me = generateSecretKey(), mePk = getPublicKey(me)
const route = () => ({ evs: [], async query() { return [] }, async event(ev) { this.evs.push(ev) } })
const ctx = {
  vault: { outbox: route(), feed: route() }, session: { pubkey: mePk },
  account: { relays: { read: ["wss://r.example"], write: ["wss://w.example"] } },
  signer: { signEvent: async t => finalizeEvent(t, me) },
}
const okPublish = urls => urls.map(() => Promise.resolve(""))

test("saving the address publishes the newest kind 0 with only lud16 changed: other fields, lud06 and tags kept", async () => {
  const prev = finalizeEvent({ kind: 0, created_at: Math.floor(Date.now() / 1000) - 60, tags: [["i", "github:sat", "p"]],
    content: JSON.stringify({ name: "sat", about: "newer on relays", lud06: "lnurl1x", lud16: "old@zaps.example", bot: false }) }, me)
  const lookup = async () => ({ event: prev, asked: 1, answered: 1, netFound: true, fromNet: true })
  const { event } = await saveLightningAddress(ctx, "old@zaps.example", "  new@zaps.example ", { shareList: async () => [], lookup, publish: okPublish })
  assert.deepEqual(JSON.parse(event.content), { name: "sat", about: "newer on relays", lud06: "lnurl1x", lud16: "new@zaps.example", bot: false })
  assert.deepEqual(event.tags, [["i", "github:sat", "p"]])
  assert.equal(event.kind, 0)
  // Cleared: the key goes, nothing else moves.
  const cleared = await saveLightningAddress(ctx, "old@zaps.example", "", { shareList: async () => [], lookup, publish: okPublish })
  assert.deepEqual(JSON.parse(cleared.event.content), { name: "sat", about: "newer on relays", lud06: "lnurl1x", bot: false })
})

test("it goes through Edit Profile's saveProfile, so the same guards and relays apply", async () => {
  let args
  await saveLightningAddress(ctx, "a@b.co", "c@d.co", { save: async (...a) => { args = a; return {} } })
  assert.equal(args[0], ctx)
  assert.equal(args[1].lud16, "a@b.co"); assert.equal(args[2].lud16, "c@d.co")
  for (const k of Object.keys(args[1])) if (k !== "lud16") assert.equal(args[1][k], args[2][k], `${k} unchanged`)
  assert.match(src("screens/WalletLightningAddress.jsx"), /import \{ formFields, refreshNewestProfile, saveProfile \} from "\.\.\/net\/profile-edit\.js"/)
})

test("an address must look like name@domain; empty clears it", () => {
  for (const ok of ["", "  ", "me@walletofsatoshi.com", "a.b@zaps.example"]) assert.equal(lightningAddressError(ok), "")
  for (const bad of ["me", "me@", "@x.com", "me@host", "me @x.com", "lnurl1abc"]) assert.ok(lightningAddressError(bad))
})

test("Wallet & Zaps shows it (with or without a wallet), Receive no longer does, and Edit Profile has no lud16 field", () => {
  const w = src("screens/WalletScreen.jsx")
  assert.match(w, /<Connected wallet=\{wallet\} \/><WalletLightningAddress ctx=\{actionContext\(\)\} \/><WalletReceive /)
  assert.match(w, /<Connect \/><WalletLightningAddress ctx=\{actionContext\(\)\} \/>/)
  assert.doesNotMatch(src("screens/WalletReceive.jsx"), /lud16|Lightning address/)
  const e = src("screens/EditProfile.jsx")
  assert.doesNotMatch(e, /\["lud16"|LIGHTNING/)
  // The top-left Profile button still opens Wallet & Zaps.
  assert.match(src("screens/ProfileScreen.jsx"), /<a class="vault-pill-btn hud-accent" href="#\/wallet" aria-label="Wallet"/)
  // A read-only sign-in can't sign a kind 0: no Edit / Add.
  assert.match(src("screens/WalletLightningAddress.jsx"), /const canEdit = !!ctx && !ctx\.signer\?\.readOnly/)
})
