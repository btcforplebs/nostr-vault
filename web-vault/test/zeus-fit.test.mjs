// Zeus replaces Minibits as the recommended wallet (RESEARCH/NV_ZEUS_NWC_FIT_2026_12_13.md §3-§6, Logen 95ee7fc2):
// the wallet app tag saved with the link, Zeus's wording for no answer, a missed zap and an expired connection, the
// budget note, and the tutorial cards word for word as the iPhone and Android apps show them. Throwaway keys and fakes:
// nothing is paid and nothing is published.
import test from "node:test"
import assert from "node:assert/strict"
import { registerHooks } from "node:module"
import { readFileSync, existsSync } from "node:fs"
import { fileURLToPath } from "node:url"
import { transformSync } from "rolldown/utils"
import { generateSecretKey, getPublicKey, finalizeEvent } from "nostr-tools/pure"
import { bytesToHex } from "nostr-tools/utils"
import {
  WalletError, WalletTimeout, appName, connectWallet, isMinibits, loadWallet, walletApp, walletName, walletState,
} from "../src/net/wallet.js"
import { zap } from "../src/net/zaps.js"
import { ZEUS_EXPIRED_TEXT, readTimeoutText, walletErrorText, zeusExpired } from "../src/screens/wallet-read-text.js"

registerHooks({ load(url, context, next) {
  if (!url.endsWith(".jsx")) return next(url, context)
  const { code } = transformSync(fileURLToPath(url), readFileSync(fileURLToPath(url), "utf8"), { jsx: { runtime: "automatic", importSource: "preact" } })
  return { format: "module", source: code, shortCircuit: true }
} })
const { ZEUS_TUTORIAL, ZEUS_HOW, testWalletUri, checkingText } = await import("../src/screens/WalletConnect.jsx")
const { missedText, zapFeedback } = await import("../src/components/ZapButton.jsx")

const walletPk = getPublicKey(generateSecretKey()), secret = bytesToHex(generateSecretKey())
const link = relay => `nostr+walletconnect://${walletPk}?relay=${relay}&secret=${secret}`
const alby = { walletPubkey: walletPk, relay: "wss://relay.getalby.com/v1", secret }
const memStore = () => { let v; return { get: async () => v, put: async x => { v = structuredClone(x) }, peek: () => v } }

test("the wallet app is the paste button used, saved with the link; a Minibits link is still known by its relay", async () => {
  assert.equal(walletApp({ ...alby, app: "zeus" }), "zeus")
  assert.equal(walletApp(alby), "other", "a Zeus link can't be told from the link")
  assert.equal(walletApp({ ...alby, relay: "wss://relay.minibits.cash" }), "minibits", "links saved before the tag keep Minibits' words")
  assert.equal(walletApp({ ...alby, app: "minibits" }), "minibits")
  assert.ok(isMinibits({ ...alby, app: "minibits" }))
  assert.deepEqual([appName({ ...alby, app: "zeus" }), appName(alby)], ["Zeus", null])
  assert.deepEqual([walletName({ ...alby, app: "zeus" }), walletName(alby)], ["Zeus", "Your wallet"])

  const s = memStore()
  await loadWallet("c".repeat(64), s)
  await connectWallet(link("wss://relay.getalby.com/v1"), { app: "zeus" })
  assert.equal(walletState().conn.app, "zeus")
  assert.equal(s.peek().app, "zeus")
  await loadWallet("c".repeat(64), s) // a reload
  assert.equal(walletApp(walletState().conn), "zeus")
  // A link restored from a backup has no button: the tag goes, and the relay decides as before.
  await connectWallet(link("wss://relay.getalby.com/v1"))
  assert.equal("app" in s.peek(), false)
  assert.equal(walletApp(walletState().conn), "other")
  await connectWallet(link("wss://relay.getalby.com/v1"), { app: "junk" })
  assert.equal("app" in s.peek(), false, "only zeus, minibits or other is kept")
})

test("Zeus's link test: Checking Zeus…, and no answer says to keep Zeus in the background", async () => {
  const uri = link("wss://relay.getalby.com/v1")
  assert.equal(checkingText(uri, "zeus"), "Checking Zeus…")
  assert.equal(checkingText(uri, "other"), "Checking the wallet…")
  await assert.rejects(testWalletUri(uri, async () => { throw new WalletTimeout("late") }, "zeus"),
    e => e.message === "Zeus didn't answer, so the link wasn't saved. Open Zeus, leave it in the background (don't swipe it away), and try again. On Android, turn on Persistent Mode in Zeus too."
      && !e.message.includes(secret))
  await testWalletUri(uri, async () => 1000, "zeus")
})

test("Zeus reads that got no answer, and an expired or deleted Zeus connection, say what to do (M2, Z1)", () => {
  const zeus = { ...alby, app: "zeus" }
  assert.equal(readTimeoutText(zeus, new WalletTimeout("late"), true), "Zeus didn't answer. Open Zeus, then pull to refresh.")
  assert.equal(readTimeoutText(alby, new WalletTimeout("late"), false), "Your wallet didn't answer. Open your wallet, then try again.")
  for (const code of ["RESTRICTED", "UNAUTHORIZED"]) {
    assert.ok(zeusExpired(zeus, new WalletError(code, "Connection expired")))
    assert.equal(walletErrorText(zeus, new WalletError(code, "x")), ZEUS_EXPIRED_TEXT)
    assert.ok(!zeusExpired(alby, new WalletError(code, "x")), "another wallet's RESTRICTED stays what it was")
  }
  assert.equal(ZEUS_EXPIRED_TEXT, "Your Zeus connection expired or was deleted. Make a new one in Zeus and paste it.")
  assert.equal(walletErrorText(zeus, new WalletError("INSUFFICIENT_BALANCE", "Over budget")), "Over budget")
  const history = readFileSync(new URL("../src/screens/WalletHistory.jsx", import.meta.url), "utf8")
  assert.ok(history.indexOf("zeusExpired(wallet.conn, e)") < history.indexOf("isUnsupported(e)"), "History says expired before 'doesn't share history'")
})

test("a missed zap names Zeus (M4); Minibits and other wallets keep their words", () => {
  assert.equal(missedText("zeus"), "Zeus never got this zap. Open Zeus and zap again.")
  assert.equal(missedText("zeus", true), "Zeus never got this zap")
  assert.equal(missedText("minibits"), "Minibits never got this zap. Open Minibits and zap again.")
  assert.equal(missedText(true, true), "Minibits never got this zap")
  assert.equal(missedText("other", true), "No receipt for this zap")
  assert.equal(missedText(false), "No receipt for this zap. Check your wallet before you zap again.")
  assert.equal(zapFeedback("missed", "Bob", 21, { minibits: false, app: "zeus" }).message, "Zeus never got this zap · 21 sats")
})

test("zap() names the wallet app on a zap that may still pay", async () => {
  const me = generateSecretKey(), bob = generateSecretKey(), service = generateSecretKey()
  const ctx = { session: { pubkey: getPublicKey(me) }, signer: { signEvent: async t => finalizeEvent(t, me) },
    account: { relays: { read: ["wss://relay.example.com"], write: [] } }, vault: { feed: { query: async () => [] } } }
  const fetchImpl = async u => {
    const url = new URL(u)
    const json = url.pathname.startsWith("/.well-known/")
      ? { tag: "payRequest", callback: "https://zaps.example/cb", minSendable: 1000, maxSendable: 1e9, metadata: "[]", allowsNostr: true, nostrPubkey: getPublicKey(service) }
      : { pr: `lnbc${Number(url.searchParams.get("amount")) / 100}n1qqqqfake` }
    return { ok: true, url: u, json: async () => json }
  }
  const n = finalizeEvent({ kind: 1, created_at: 1, tags: [], content: "hi" }, bob)
  const err = await zap(ctx, { recipient: n.pubkey, note: n, sats: 21 }, { fetchImpl, lnOf: async () => ({ lud16: "bob@zaps.example" }),
    wallet: { status: "ready", conn: { ...alby, app: "zeus" }, defaultSats: 21 }, pay: async () => { throw new WalletTimeout("late") } }).catch(e => e)
  assert.equal(err.zap.app, "zeus")
  assert.equal(err.zap.minibits, false)
})

// Tory 7fa0aca5 (cc Tao): one card list on every platform. › is U+203A; apostrophes are plain ASCII.
const CARDS = [
  ["Zaps need a wallet", "Nostr Vault sends zaps from a wallet app you choose. We suggest Zeus: it's free, and it grows with you, from a simple ecash wallet to your own node."],
  ["Set up Zeus", "Open Zeus and create a wallet. Write down your recovery words and keep them somewhere safe."],
  ["Add some sats", "Receive at least 1,000 sats in Zeus. The budget you give Nostr Vault can't be more than what's in Zeus."],
  ["Make the connection", "In Zeus, open Menu › Tools › Nostr Wallet Connect service › +. Name it Nostr Vault, choose Wallet Access, set Budget 1000, Budget Renewal Daily and Connection expiration Never. Tap Create Connection, then the copy icon."],
  ["Keep Zeus listening", "On iPhone, Zeus stays reachable in the background by playing a quiet sound and showing a Live Activity on the Lock Screen. Don't swipe it away, and open it once after a restart. On Android, turn on Persistent Mode in Zeus's Nostr Wallet Connect settings, then restart Zeus."],
  ["Paste it here", "Tap Paste link from Zeus. Nostr Vault says Connected within a few seconds."],
]

// "Keep Zeus listening" is the one card that differs (Logen via Tod, 2026-12-30): each phone's card has only its own
// steps, and the web's has both, because someone on the web can have Zeus on either phone.
const KEEP = "Keep Zeus listening"
const APPLE = "../../HavenApp/HavenApp/Models/TutorialContent.swift", ANDROID = "../../NostrVault/app/src/main/java/com/nostrvault/tutorials/TutorialContent.kt"
/** A phone's own Keep Zeus listening steps, read from its file: the string that follows the title. */
const keepSteps = text => text.match(new RegExp(`"${KEEP}",\\s*(?:body:\\s*)?"([^"\\n]+)"`))?.[1]
const lowerFirst = t => t[0].toLowerCase() + t.slice(1)
/** The web card from the two phones' steps. */
const keepOnWeb = (apple, android) => `On iPhone, ${apple} On Android, ${lowerFirst(android)}`

test("the Zeus tutorial is the iPhone's and Android's, card for card and byte for byte; Keep Zeus listening has both phones' steps", () => {
  assert.deepEqual(ZEUS_TUTORIAL.map(c => [c.title, c.body]), CARDS)
  assert.equal(ZEUS_HOW, CARDS[3][1])
  const s = readFileSync(new URL("../src/screens/WalletConnect.jsx", import.meta.url), "utf8")
  assert.match(s, /"Paste link from Zeus"/)
  assert.doesNotMatch(s, /\\u2019|’/, "plain ASCII apostrophes")
  // Once the Apple and Android cards are on this branch, they must say the same.
  const steps = {}
  for (const f of [APPLE, ANDROID]) {
    const url = new URL(f, import.meta.url)
    if (!existsSync(url)) continue
    const other = readFileSync(url, "utf8")
    if (!other.includes(KEEP)) continue
    for (const [title, body] of CARDS) {
      assert.ok(other.includes(`"${title}"`), `${f}: ${title}`)
      if (title === KEEP) continue // its own steps only: checked below
      assert.ok(other.includes(body.replaceAll("›", "›")) || other.includes(body.replaceAll("›", "\\u{203A}")), `${f}: ${title} body`)
    }
    steps[f] = keepSteps(other)
    assert.ok(steps[f], `${f}: ${KEEP} steps not found`)
  }
  // The web card is both phones' current steps, each from its own file: a change to either one fails here.
  if (steps[APPLE] && steps[ANDROID]) assert.equal(CARDS.find(c => c[0] === KEEP)[1], keepOnWeb(steps[APPLE], steps[ANDROID]), `${KEEP}: the web card is not Apple's steps then Android's`)
})

test("Keep Zeus listening: a change to either phone's steps is caught", () => {
  const apple = "Zeus stays reachable in the background.", android = "Turn on Persistent Mode, then restart Zeus."
  assert.equal(keepSteps(`title: "${KEEP}",\n            body: "${apple}"\n`), apple, "Swift's shape")
  assert.equal(keepSteps(`WALLET_EMPTY, "${KEEP}",\n            "${android}",\n`), android, "Kotlin's shape")
  assert.equal(keepOnWeb(apple, android), "On iPhone, Zeus stays reachable in the background. On Android, turn on Persistent Mode, then restart Zeus.")
  assert.notEqual(keepOnWeb(apple + " Open it daily.", android), keepOnWeb(apple, android))
  assert.notEqual(keepOnWeb(apple, android + " Twice."), keepOnWeb(apple, android))
})
