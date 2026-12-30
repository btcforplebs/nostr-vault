// Web Settings parity with the iPhone (Logen, 2026-11-05): Feed, Appearance, Media & Cache, Privacy and Notifications
// pages, the (i) help words, notification names, and Block Someone by npub.
import test from "node:test"
import assert from "node:assert/strict"
import { readFileSync } from "node:fs"
import { generateSecretKey, getPublicKey } from "nostr-tools/pure"
import { npubEncode } from "nostr-tools/nip19"
import { HELP, helpTopic } from "../src/net/settings-help.js"
import { popAt } from "../src/components/setting-info.js"
import { blockTarget, blockedSections } from "../src/screens/settings/block-someone.js"

const src = f => readFileSync(new URL(`../src/${f}`, import.meta.url), "utf8")

test("every (i) on the web says word for word what the iPhone's says (SettingsHelp.swift)", () => {
  const swift = readFileSync(new URL("../../HavenApp/HavenApp/Models/SettingsHelp.swift", import.meta.url), "utf8")
  const names = Object.fromEntries([...swift.matchAll(/case (\w+) = "([\w.]+)"/g)].map(m => [m[2], m[1]]))
  const said = (part, name) => {
    const block = swift.slice(swift.indexOf(`var ${part}: String`))
    return block.match(new RegExp(`case \\.${name}: return "((?:[^"\\\\]|\\\\.)*)"`))?.[1]
  }
  for (const [key, [title, text]] of Object.entries(HELP)) {
    assert.ok(names[key], `${key} is an iPhone topic`)
    assert.equal(title, said("title", names[key]), `${key} title`)
    assert.equal(text, said("text", names[key]), `${key} text`)
  }
  assert.equal(helpTopic("nope"), null, "no words, no (i)")
})

test("the bubble sits under its button, inside the window", () => {
  assert.deepEqual(popAt({ left: 100, bottom: 50 }, 1440), { top: 56, left: 88, width: 280 })
  assert.equal(popAt({ left: 380, bottom: 50 }, 390).left, 102, "kept 8px inside a phone's right edge")
  assert.equal(popAt({ left: 2, bottom: 50 }, 390).left, 8)
})

test("Block Someone takes an npub, nprofile or hex key, never your own", () => {
  const me = getPublicKey(generateSecretKey()), them = getPublicKey(generateSecretKey())
  assert.equal(blockTarget(npubEncode(them), me), them)
  assert.equal(blockTarget(`  ${them}  `, me), them)
  assert.equal(blockTarget(npubEncode(me), me), null)
  assert.equal(blockTarget("npub1nope", me), null)
  assert.equal(blockTarget("", me), null)
  assert.match(src("screens/SettingsScreen.jsx"), /page === "blocked" && <><BlockSomeone ctx=\{ctx\} \/><Blocked ctx=\{ctx\} \/><\/>/)
  assert.match(src("screens/settings/BlockSomeone.jsx"), /<BlockDialog ctx=\{ctx\} pubkey=\{target\}/, "the same confirmation as Block on a note")
})

test("the index lists pages, as the iPhone; its old inline sections moved to them", () => {
  const screen = src("screens/SettingsScreen.jsx")
  for (const gone of ["NotifySwitch", "LineLimitSteppers", "SendDelayPicker", "AutoplaySwitch", "PostButtonsSwitch", "DefaultReactionRow", "NostrVaultLogoSwitch"])
    assert.doesNotMatch(screen, new RegExp(`<${gone} `), gone)
  for (const [page, comp] of [["feed", "FeedSettingsPage"], ["appearance", "AppearancePage"], ["media", "MediaCachePage"], ["privacy", "PrivacyPage"], ["notifications", "NotificationsPage"]])
    assert.match(screen, new RegExp(`page === "${page}" && <${comp}( ctx={ctx})? />`))
  assert.match(screen, /const ORDER = \["Account", "Feed & Display", "Notifications", "Relays"/)
})

test("Privacy keeps Fanfares off and says why; Follower Counts from Vertex is a live switch in Appearance", () => {
  const p = src("screens/settings/privacy-sections.js") + src("screens/settings/PrivacyPage.jsx")
  assert.match(p, /VERTEX_SECTION = \{ label: "Profiles", [^}]*title: "Follower Counts from Vertex", info: "privacy.vertex", key: "vertex" \}/)
  assert.match(src("screens/settings/AppearancePage.jsx"), /<VertexSection ctx=\{ctx\} \/>/, "the switch sits in Appearance (Logen 2026-12-02)")
  assert.doesNotMatch(src("screens/settings/PrivacyPage.jsx"), /setVertexLookups|VERTEX_KEY_NOTE/, "and not in Privacy")
  assert.match(p, /title: "Check Fanfares Articles", info: "privacy.fanfares" \}/, "Fanfares has no setting on the web")
  assert.match(p, /checked=\{false\} disabled/, "no switch that would do nothing")
  assert.match(p, /doesn't check Fanfares articles yet/)
})

test("Media & Cache doesn't offer cache switches the web can't honour", () => {
  const p = src("screens/settings/MediaCachePage.jsx").split("\n").filter(l => !l.startsWith("//")).join("\n")
  assert.doesNotMatch(p, /Disable Media Cache|Keep Media For|Clear Media Cache/)
  assert.match(p, /keeps up to 150 MB of photos in this browser/) // net/media-engine.js CACHE_BYTES
  assert.match(p, /deletes them when you sign out/)
})

test("help buttons sit on the rows that have iPhone words", () => {
  for (const [file, topic] of [["components/SendDelayPicker.jsx", "post.sendDelay"],
    ["components/NotifySwitch.jsx", "notify.enable"], ["components/NotifySwitch.jsx", "notify.perAccount"], ["screens/settings/FeedSettingsPage.jsx", "feed.relays"],
    ["screens/settings/BlockSomeone.jsx", "account.blocked"]])
    assert.match(src(file), new RegExp(`<SettingInfo topic="${topic.replace(".", "\\.")}" />`), `${file} ${topic}`)
  assert.match(src("components/LineLimitSteppers.jsx"), /display\.threadedLines/)
  assert.doesNotMatch(src("components/LineLimitSteppers.jsx"), /compact/i, "Compact View is gone (2026-11-11)")
})

test("Settings › Blocked: Public and Private sections, and Block Someone can block privately", () => {
  const a = "a".repeat(64), b = "b".repeat(64), c = "c".repeat(64)
  // Someone in both parts shows once, under Public (iPhone BlockedPeople.sections).
  assert.deepEqual(blockedSections({ publicBlocked: new Set([a, b]), privateBlocked: new Set([b, c]) }), { publicBlocks: [a, b], privateBlocks: [c] })
  assert.deepEqual(blockedSections({}), { publicBlocks: [], privateBlocks: [] })
  const screen = src("screens/SettingsScreen.jsx")
  assert.match(screen, />Public<\/div>[\s\S]*No public blocks\.[\s\S]*>Private<\/div>[\s\S]*No private blocks\./, "drawn and tapped in blocked-fold.test.mjs")
  const someone = src("screens/settings/BlockSomeone.jsx")
  assert.match(someone, /Block privately/)
  assert.match(someone, /<BlockDialog [^>]*isPrivate=\{canPrivate && priv\}/, "the confirmation starts on the private choice")
  assert.match(src("components/Moderation.jsx"), /useState\(isPrivate \|\| privateOnly\)/)
})
