// The wallet screen as on the iPhone (WalletLightningTab): the balance is the hero, and the cards come in its order.
import test from "node:test"
import assert from "node:assert/strict"
import { readFileSync } from "node:fs"

const src = f => readFileSync(new URL(`../src/${f}`, import.meta.url), "utf8")

test("the balance is the hero: SPENDABLE, large sats, a spinner while it reads and -- when it can't", () => {
  const s = src("screens/WalletScreen.jsx")
  // Minibits shares what one mint can pay, not its total (fit doc M6): the number is called what it is.
  assert.match(s, />SPENDABLE</)
  assert.doesNotMatch(s, /LIGHTNING BALANCE/)
  assert.match(s, /\{app === "minibits" && !err && <p class="muted small">Minibits shares what one mint can pay\.<\/p>\}/)
  // Zeus shares the budget left, not the wallet's balance (Zeus fit doc M6).
  assert.match(s, /\{app === "zeus" && !err && <p class="muted small">Zeus shares what's left of the budget you gave Nostr Vault\.<\/p>\}/)
  assert.match(s, /busy && <Spinner label="Reading the balance" \/>/)
  assert.doesNotMatch(s, /Refresh balance/, "no Refresh button: the balance is read again on its own")
  assert.match(s, /useAutoLook\(async \(\) => \{ if \(!busy\) got\(await balanceOf\(wallet\.conn\)\) \}/)
  assert.match(s, /class="wallet-sats-big">\{Math\.floor\(balance \/ 1000\)\.toLocaleString\(\)\}/)
  assert.match(s, /!busy && <p class="wallet-balance"><span class="wallet-sats-big muted">--<\/span>/)
  assert.match(src("styles/wallet.css"), /\.wallet-sats-big \{ font: 700 28px/)
})

test("the cards come Balance, Receive (headed by the lightning address), Send, History, then the linked wallet", () => {
  const s = src("screens/WalletScreen.jsx")
  const order = ["<Connected ", "<WalletReceive ", "<WalletSend ", "<WalletHistory ", "<Linked "].map(t => s.indexOf(t))
  assert.ok(order.every(i => i > 0), "every card is there")
  assert.deepEqual([...order].sort((a, b) => a - b), order)
})

test("with no wallet linked the screen says so first, and the link form opens from Zeus or another wallet", () => {
  const s = src("screens/WalletConnect.jsx")
  assert.match(s, /if \(!open\) return \(/)
  assert.match(s, /<h3 id="wallet-connect-head">No Wallet Connected<\/h3>/)
  assert.match(s, /Link a wallet to send and receive zaps\./)
  assert.match(s, /onConnect=\{\(\) => setOpen\("zeus"\)\}/)
  assert.match(s, /onClick=\{\(\) => setOpen\("other"\)\}>Connect another wallet<\/button>/)
})

test("Send uses the iPhone's words: who it went to, and the range hints", () => {
  const s = src("screens/WalletSend.jsx")
  assert.match(s, /`Sent \$\{n\.toLocaleString\(\)\} sats to \$\{target\.address \?\? pay\.host\}\.`/)
  assert.match(s, /`The smallest amount it accepts is \$\{check\.minSats\.toLocaleString\(\)\} sats\.`/)
  assert.match(s, /`The largest amount it accepts is \$\{check\.maxSats\.toLocaleString\(\)\} sats\.`/)
  assert.match(s, /`Between \$\{check\.minSats\.toLocaleString\(\)\} and \$\{check\.maxSats\.toLocaleString\(\)\} sats\.`/)
  assert.doesNotMatch(s, /At least|At most/)
})
