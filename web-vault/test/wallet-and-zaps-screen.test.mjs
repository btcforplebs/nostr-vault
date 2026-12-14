// Wallet & Zaps (plan W-W1, RESEARCH/NV_WALLET_ZAP_SETUP_PLAN_2026_12_10.md §2-§4): 21 sats for new users only, the link
// tested before it is kept, the Zaps card with its switch, amounts and payer, and Settings' one "Wallet & Zaps" row.
// Throwaway keys only; the wallet is a fake.
import test from "node:test"
import assert from "node:assert/strict"
import { readFileSync } from "node:fs"
import { fileURLToPath } from "node:url"
import { createServer } from "vite"
import { generateSecretKey, getPublicKey } from "nostr-tools/pure"
import { bytesToHex } from "nostr-tools/utils"
import { SETTINGS_GROUPS } from "../src/net/settings.js"

const root = fileURLToPath(new URL("..", import.meta.url))
const vite = await createServer({ root, configFile: false, logLevel: "silent", appType: "custom", server: { middlewareMode: true, hmr: false, ws: false }, oxc: { jsx: { runtime: "automatic", importSource: "preact" } } })
const { testWalletUri, DEFAULT_ZAP_CHOICES } = await vite.ssrLoadModule("/src/screens/WalletScreen.jsx")
const { WalletError, WalletTimeout, loadWallet, connectWallet, disconnectWallet, walletState, DEFAULT_ZAP_SATS, OLD_DEFAULT_ZAP_SATS } = await vite.ssrLoadModule("/src/net/wallet.js")
test.after(() => vite.close())

const src = f => readFileSync(new URL(`../src/${f}`, import.meta.url), "utf8")
const secret = bytesToHex(generateSecretKey())
const uri = `nostr+walletconnect://${getPublicKey(generateSecretKey())}?relay=wss://relay.example&secret=${secret}`
const memStore = init => { let v = init; return { get: async () => v, put: async x => { v = structuredClone(x) }, peek: () => v } }

test("a new user starts at 21 sats, kept with the first link; an old record with no amount stays on 1", async () => {
  assert.equal(DEFAULT_ZAP_SATS, 21)
  assert.equal(OLD_DEFAULT_ZAP_SATS, 1)
  const fresh = memStore(undefined)
  await loadWallet("a".repeat(64), fresh)
  assert.deepEqual(walletState(), { status: "none", defaultSats: 21 })
  await connectWallet(uri)
  assert.equal(fresh.peek().defaultSats, 21, "written with the link, so a reload reads 21 too")
  await loadWallet("a".repeat(64), fresh)
  assert.equal(walletState().defaultSats, 21)
  await disconnectWallet()
  assert.deepEqual(fresh.peek(), { defaultSats: 21 })

  const old = memStore({ sealed: null }) // a record from before, with no amount ever set
  await loadWallet("b".repeat(64), old)
  assert.equal(walletState().defaultSats, 1)
  await connectWallet(uri)
  assert.equal(old.peek().defaultSats, 1)
  const chose = memStore({ defaultSats: 500 })
  await loadWallet("c".repeat(64), chose)
  assert.equal(walletState().defaultSats, 500, "anyone's saved value is kept")
})

test("Connect tests the link first: a wallet that answers (even with an error) passes; no answer fails without the link", async () => {
  let asked = null
  await testWalletUri(uri, async conn => { asked = conn; return 1000 })
  assert.equal(asked.secret, secret)
  await testWalletUri(uri, async () => { throw new WalletError("NOT_IMPLEMENTED", "no balance here") })
  // No answer in 45 s: still not kept (Logen e1101edd), and the way out is said (fit doc M1).
  let waited = null
  await assert.rejects(testWalletUri(uri, async (c, o) => { waited = o?.timeoutMs; throw new WalletTimeout("Your wallet didn't answer in time.") }),
    e => e.message === "Your wallet didn't answer, so the link wasn't saved. Open your wallet and try again." && !e.message.includes(secret))
  assert.equal(waited, 45_000)
  const mb = `nostr+walletconnect://${getPublicKey(generateSecretKey())}?relay=wss://relay.minibits.cash&secret=${secret}`
  await assert.rejects(testWalletUri(mb, async () => { throw new WalletTimeout("late") }),
    e => e.message === "Minibits didn't answer, so the link wasn't saved. Open Minibits and try again.")
  await assert.rejects(testWalletUri(uri, async () => { throw new Error("Your wallet's relay didn't answer.") }), /Couldn't reach that wallet: /)
  await assert.rejects(testWalletUri("nostr+walletconnect://nope", async () => assert.fail("not asked")), /missing the wallet's key/)
  const s = src("screens/WalletConnect.jsx")
  assert.match(s, /try \{ await testWalletUri\(link, undefined, app\); await connectWallet\(link, \{ app \}\); setUri\(""\) \}/)
})

test("the Zaps card comes last: the switch, 21 / 100 / 500 / 1K and a custom amount, and who pays; greyed with no wallet", () => {
  assert.deepEqual(DEFAULT_ZAP_CHOICES, [21, 100, 500, 1000])
  const s = src("screens/WalletScreen.jsx")
  assert.match(s, /wallet\.status !== "loading" && <ZapsCard wallet=\{wallet\} \/>\}\n\s*<\/main>/)
  assert.ok(s.indexOf("<WalletBackup ") < s.indexOf("<ZapsCard "), "after the wallet's own cards")
  assert.match(s, /\{none && <p class="small">Connect a wallet to zap\.<\/p>\}/)
  assert.match(s, /aria-pressed=\{current === n\}/)
  assert.match(s, /none \? "No wallet yet" : `Your wallet \(\$\{host\}\)`/)
  assert.match(s, /if \(wallet\.status === "ready"\) autoOnZapButtons\(\)/, "the first wallet turns zap buttons on")
  assert.doesNotMatch(s, /from "[^"]*cashu/i, "no Cashu on the web")
})

// Logen 2026-12-11 (Tod 9d21b53c, aaf5e5c6): NWC only. Zeus fit doc (Logen 95ee7fc2): Zeus first and recommended,
// Minibits only named under Other wallets.
test("adding a wallet: Zeus first, Recommended, Get Zeus from three stores, Connect Zeus; Other wallets below", async () => {
  const { ZEUS_STORES } = await vite.ssrLoadModule("/src/screens/WalletConnect.jsx")
  assert.deepEqual(ZEUS_STORES.map(s => [s.label, s.href]), [
    ["App Store", "https://apps.apple.com/us/app/zeus-ln/id1456038895"],
    ["Google Play", "https://play.google.com/store/apps/details?id=app.zeusln.zeus"],
    ["Zapstore", "https://zapstore.dev/apps/naddr1qvzqqqr7pvpzqdxj75n57x2clnfvkfrrm2l2mhu2y8uy4njzg8dg3qprhuzueqy4qq8kzurs9eax2atnd3hzu7n9w4essgljvy"],
  ])
  const s = src("screens/WalletConnect.jsx")
  assert.ok(s.indexOf("<Zeus ") > 0 && s.indexOf("<Zeus ") < s.indexOf("Other wallets</h4>"), "Zeus comes before other wallets")
  assert.match(s, /<span class="wallet-badge">Recommended<\/span>/)
  assert.match(s, />Get Zeus</)
  assert.match(s, /onClick=\{onConnect\}>Connect Zeus<\/button>/)
  assert.match(s, /Alby Hub, Coinos, Minibits, Primal or any wallet with Nostr Wallet Connect\./)
  assert.doesNotMatch(s, /Get Minibits|Connect Minibits|Paste link from Minibits/, "Minibits only under Other wallets")
  assert.match(s, /target="_blank" rel="noopener noreferrer"/, "store links open in a new tab without an opener")
  assert.match(src("screens/WalletScreen.jsx"), /: <><Connect \/><WalletLightningAddress ctx=\{actionContext\(\)\} \/><\/>\}/)
  // The one mint word allowed: why Minibits' Spendable can be below its own total (fit doc M6).
  const page = s + src("screens/WalletScreen.jsx").replace("Minibits shares what one mint can pay.", "")
  assert.doesNotMatch(page, /[Bb]uilt-in|[Cc]ashu|mint/, "no built-in wallet anywhere on the page")
})

test("Settings keeps one row, Wallet & Zaps, opening the same page as the Profile bolt", () => {
  const rows = SETTINGS_GROUPS.flatMap(g => g.rows).filter(r => /wallet/i.test(r.id + r.title))
  assert.deepEqual(rows.map(r => [r.title, r.href]), [["Wallet & Zaps", "#/wallet"]])
  assert.match(src("screens/ProfileScreen.jsx"), /href="#\/wallet"/)
})
