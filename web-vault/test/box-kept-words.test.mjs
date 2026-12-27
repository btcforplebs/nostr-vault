// On a box (the Linux app, Start9, Umbrel) the vault isn't in this browser: sign-in, Vault, sign-out and Reset say what
// stays there. In a browser every word stays as it was. Nothing is sent or deleted.
import test from "node:test"
import assert from "node:assert/strict"
import { registerHooks } from "node:module"
import { readFileSync } from "node:fs"
import { fileURLToPath } from "node:url"
import { transformSync } from "rolldown/utils" // Vite 8's own transformer
import { fakeDom, all } from "./box-accounts-fake.mjs"

fakeDom()
registerHooks({
  load(url, context, next) {
    if (!url.endsWith(".jsx")) return next(url, context)
    const path = fileURLToPath(url)
    const { code, errors } = transformSync(path, readFileSync(path, "utf8"), { jsx: { runtime: "automatic", importSource: "preact" } })
    if (errors.length) throw new Error(errors.map(e => e.message).join("\n"))
    return { format: "module", source: code, shortCircuit: true }
  },
})
const { h, render } = await import("preact")
const { keptWords } = await import("../src/box/kept-words.js")
const { StorageNote } = await import("../src/components/StorageNote.jsx")
const { Database, resetBrowser, resetAll, RESET_QUESTION } = await import("../src/screens/SettingsScreen.jsx")
const { RESET_ALL_QUESTION } = await import("../src/net/reset-all.js")

const LINUX = "Mozilla/5.0 AppleWebKit/605.1.15 NostrVaultLinux/1", OTHER = "Mozilla/5.0 Firefox/140.0"
const shown = vnode => { const el = document.createElement("div"); render(vnode, el); return el }
const ctx = { signOut: () => assert.fail("nothing was agreed to"), session: { method: "nip46" } }

test("a browser's words stay as they are", () => {
  assert.equal(keptWords({ box: false }), null)
  assert.equal(keptWords(), null) // no box build here
  assert.match(shown(h(StorageNote, {})).textContent, /This browser keeps a copy of your notes.*Your phone's vault is the real one/)
  const page = shown(h(Database, { ctx })).textContent
  assert.match(page, /This browser's copy.*Signing out deletes it all: notes, messages, keys and paired vaults.*Sign out and delete this browser's copy/)
  const asked = []
  resetBrowser(ctx, q => { asked.push(q); return false }); resetAll(ctx, q => { asked.push(q); return false })
  assert.deepEqual(asked, [RESET_QUESTION, RESET_ALL_QUESTION])
})

test("on Linux and on a box: what stays, where, and no phone or browser copy", () => {
  for (const [ua, at] of [[LINUX, "this computer"], [OTHER, "this box"]]) {
    const words = keptWords({ box: true, ua }), stays = `Your notes, messages and files stay in the vault on ${at}.`
    for (const k of ["signOutNote", "signOutAsk", "resetNote", "resetAsk"]) assert.ok(words[k].endsWith(stays), k)
    for (const w of Object.values(words)) assert.doesNotMatch(w, /phone|relay|deletes? (all|every|it all|your notes)/)
    assert.equal(shown(h(StorageNote, { words, safari: "ios" })).textContent, `Your notes, messages and files are kept in the vault on ${at}.`)
    const el = shown(h(Database, { ctx, words }))
    assert.ok(el.textContent.includes(stays))
    assert.doesNotMatch(el.textContent, /MB|This browser's copy|phone/)
    assert.deepEqual(all(el).filter(n => n.localName === "button").map(b => b.textContent), ["Sign out", "Reset Everything"])
    const asked = []
    assert.equal(resetBrowser(ctx, q => { asked.push(q); return false }, words), false)
    assert.equal(resetAll(ctx, q => { asked.push(q); return false }, words), false)
    assert.deepEqual(asked, [words.signOutAsk, words.resetAsk])
  }
})

test("a key the Linux app keeps goes with a sign-out, and the words say so", () => {
  assert.match(keptWords({ box: true, ua: LINUX, app: true }).signOutAsk, /with your key: the app asks you about it first/)
  assert.doesNotMatch(keptWords({ box: true, ua: LINUX }).signOutAsk, /your key/)
  const gone = method => keptWords({ box: true, ua: LINUX, method, name: "Ann" }).removeNote
  assert.equal(gone("app"), "This removes Ann from Nostr Vault here, with its drafts and its key (the app asks you about the key first). Your notes, messages and files stay in the vault on this computer. You will need the copy of its key you saved again to sign back in.")
  assert.match(gone("nip46"), /and its bunker connection\. .* its signer again/)
  assert.match(gone("nip07"), /with its drafts\. Your notes/)
})
