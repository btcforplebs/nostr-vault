// Web first run (net/first-run.js, Logen's plan 2026-11-05): the front door's two choices and New to Nostr Vault?'s words, the tour shown once per new
// account, and the notification question asked once, after you're in, never over the tour.
import test from "node:test"
import assert from "node:assert/strict"
import { readFileSync } from "node:fs"
import { BRING_ACCOUNT, TOUR, tourDone, markTourDone, oweTour, tourOwed, notifyAction, notifyAsked, markNotifyAsked, QUIET_MS, NOTIFY_ASKED } from "../src/net/first-run.js"

const mem = () => { const m = new Map(); return { m, get length() { return m.size }, key: i => [...m.keys()][i] ?? null, getItem: k => (m.has(k) ? m.get(k) : null), setItem: (k, v) => m.set(k, String(v)), removeItem: k => m.delete(k) } }
const src = f => readFileSync(new URL(`../${f}`, import.meta.url), "utf8")

test("the front door has no Create an account: the web app makes no keys, so Bring an account is the way in", () => {
  assert.equal(BRING_ACCOUNT, "Bring an account")
  const welcome = src("src/screens/WelcomeScreen.jsx")
  assert.match(welcome, /<button class="welcome-door primary" onClick=\{onSignIn\}>\{BRING_ACCOUNT\}</)
  assert.ok(!/onCreate|CREATE_ACCOUNT|Create an account</.test(welcome), "no door that makes a key here")
  assert.ok(!/CREATE_ACCOUNT/.test(src("src/net/first-run.js")))
  assert.ok(!/New to Nostr\?|welcome-question|already use Nostr/.test(welcome), "no question above the choices")
  // No "copy from my other vault" question: that linked this browser over the mesh, which the web no longer has.
  assert.ok(!/SetupBringOver|setAskOther/.test(src("main.jsx")), "setup asks nothing before the relay import")
  assert.match(src("src/components/dashboard/KeepFullSection.jsx"), /title="Restore from a backup" href="#\/settings\/backup"/)
})

test("the tour: once per new account, kept per account so sign-out forgets it", async () => {
  const { accountKeys } = await import("../src/haven/vault.js")
  const s = mem(), A = "a".repeat(64), B = "b".repeat(64)
  assert.equal(tourDone(A, s), false)
  markTourDone(A, s)
  assert.equal(tourDone(A, s), true)
  assert.equal(tourDone(B, s), false)
  assert.ok(accountKeys(A, s).includes(`nv-tour-done:${A}`))
  assert.equal(TOUR.length, 3)
  const main = src("main.jsx")
  assert.match(main, /if \(madeHere && !tourDone\(session\.pubkey\)\) setTour\(true\)/, "only an account made here")
  assert.match(main, /<NotifyAsk busy=\{tour\} \/>/, "the notification question waits for the tour")
})

test("a reload or a closed window before the first notes doesn't lose the tour; once closed it never comes back", async () => {
  const { accountKeys } = await import("../src/haven/vault.js")
  const s = mem(), A = "a".repeat(64), B = "b".repeat(64)
  assert.equal(tourOwed(A, s), false, "an existing account is never owed one")
  oweTour(A, s)
  assert.equal(tourOwed(A, s), true, "kept, so the next page load still shows it")
  assert.equal(tourOwed(B, s), false, "another account after a switch isn't")
  assert.ok(accountKeys(A, s).includes(`nv-tour-owed:${A}`), "sign-out forgets it")
  markTourDone(A, s)
  assert.equal(tourOwed(A, s), false, "finished, skipped or Escape: never again")
  assert.equal(accountKeys(A, s).includes(`nv-tour-owed:${A}`), false)
  oweTour(A, s)
  assert.equal(tourOwed(A, s), false, "done wins even if the mark came back")
  const broken = { getItem() { throw new Error("no storage") }, setItem() { throw new Error("no storage") } }
  assert.equal(tourOwed(A, broken), false, "storage that can't be read shows no tour")
  const main = src("main.jsx")
  assert.match(main, /const madeHere = !!firstEvents \|\| tourOwed\(session\.pubkey\)/, "this page load or an earlier one")
  const step = src("src/screens/new-person/StartStep.jsx")
  assert.match(step, /oweTour\(session\.pubkey\)[^\n]*\n\s*endNewPerson\(session\.pubkey\)\n\s*onDone\(events\)/, "owed before the steps end, only when this page made the account's first events")
  assert.equal((step.match(/oweTour\(/g) ?? []).length, 1, "not for an account a relay already knew (onDone(null))")
})

test("the notification question: once, after you're in, never over the tour, after 2 s of quiet", () => {
  const base = { permission: "default", asked: false, inApp: true, busy: false, quietForMs: QUIET_MS }
  assert.equal(notifyAction(base), "ask")
  assert.equal(notifyAction({ ...base, inApp: false }), "wait", "not before you're in")
  assert.equal(notifyAction({ ...base, busy: true }), "wait", "never over the tour")
  assert.equal(notifyAction({ ...base, quietForMs: QUIET_MS - 1 }), "wait", "the tour just closed: a moment first")
  assert.equal(notifyAction({ ...base, asked: true }), "answered", "asked once")
  for (const p of ["granted", "denied", "unsupported"]) assert.equal(notifyAction({ ...base, permission: p }), "answered", p)
  const s = mem()
  assert.equal(notifyAsked(s), false)
  markNotifyAsked(s)
  assert.equal(notifyAsked(s), true)
  assert.equal(s.getItem(NOTIFY_ASKED), "1")
  // The switch follows the answer: Turn on asks the browser from the tap (turnOn), Not now leaves it off.
  const ask = src("src/components/NotifyAsk.jsx")
  assert.match(ask, /const answer = async on => \{ markNotifyAsked\(\); setShow\(false\); if \(on\) await turnOn\(\)/)
  assert.ok(!/requestPermission/.test(ask), "never asks the browser without the tap")
  assert.match(ask, /useEffect\(\(\) => \{ quietSince\.current = Date\.now\(\) \}, \[busy\]\)/, "the 2 s count from when the tour closes")
})

test("the tour closes with Skip, Done or Escape, and each way out is the one that marks it done", async () => {
  const tour = src("src/components/WelcomeTour.jsx")
  assert.match(tour, /class="tour-skip" onClick=\{onDone\}>Skip</, "Skip on every card")
  assert.match(tour, /last \? onDone\(\) : setI\(i \+ 1\)/, "Done on the last card")
  assert.match(tour, /if \(e\.key === "Escape"\) onDone\(\)/, "Escape closes it")
  assert.match(tour, /return \(\) => removeEventListener\("keydown", esc\)/, "and stops listening once it's closed")
  const main = src("main.jsx")
  assert.match(main, /<WelcomeTour onDone=\{\(\) => \{ markTourDone\(session\.pubkey\); setTour\(false\) \}\} \/>/, "any way out is kept, so a reload never shows it again")
})

test("the notification card sits above the phone's Post button, not over it", async () => {
  const css = src("src/styles/first-run.css")
  const tabbar = src("src/styles/tabbar.css")
  // The Post button: 48px tall, 6px above the tab bar (tabbar.css). The card's bottom edge is above its top edge.
  assert.match(tabbar, /a\.post-button \{[^}]*bottom: calc\(var\(--tabbar-h\) \+ var\(--tabbar-gap\) \+ 6px \+ env\(safe-area-inset-bottom\)\);[^}]*height: 48px/)
  assert.match(css, /body:has\(a\.post-button\) \.notify-ask \{ bottom: calc\(var\(--tabbar-h\) \+ var\(--tabbar-gap\) \+ 6px \+ 48px \+ 10px \+ env\(safe-area-inset-bottom\)\); \}/)
})
