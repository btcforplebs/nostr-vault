// Leaving a composer: nothing goes out after Discard, nothing is lost without a word, and Cancel always closes it.
import test, { mock } from "node:test"
import assert from "node:assert/strict"
import { account, mediaServer, nav, picture } from "./support/composers.mjs"
import { draw, settle } from "./support/screen.mjs"
const { currentToasts } = await import("../src/components/Toast.jsx")

const { ComposeScreen } = await import("../src/screens/ComposeScreen.jsx")
const { ArticleCompose } = await import("../src/screens/compose/ArticleCompose.jsx")
const { RecipeCompose } = await import("../src/screens/compose/RecipeCompose.jsx")
const { PollCompose } = await import("../src/screens/compose/PollCompose.jsx")
const { HighlightCompose } = await import("../src/screens/compose/HighlightCompose.jsx")
const { ListingCompose } = await import("../src/screens/compose/ListingCompose.jsx")
const { EMPTY_RECIPE } = await import("../src/screens/compose/recipe.js")
const { emptyPoll } = await import("../src/screens/compose/poll.js")

const area = c => c.root.all(n => n.on.drop)[0]
const drop = (c, ...files) => c.fire(area(c), "drop", { dataTransfer: { files } })
const submit = c => c.fire(c.first("form"), "submit")

test("Cancel with only a photo still going up asks first, and says the draft won't have it", async t => {
  nav.start(); mediaServer(t)
  const c = await draw(ComposeScreen, { ctx: account().ctx })
  await drop(c, picture())
  await c.press("Cancel")
  assert.equal(nav.backs, 0, "not closed without a question")
  assert.match(c.text(), /Save this note as a draft\?/)
  assert.match(c.text(), /One attachment hasn't uploaded, so the draft won't have it\./)
  c.unmount()
})

test("Cancel on the first page opened goes to the feed: there is nothing to go back to", async () => {
  nav.start(0)
  const c = await draw(ComposeScreen, { ctx: account().ctx })
  await c.press("Cancel")
  assert.equal(nav.backs, 0)
  assert.equal(location.hash, "#/feed")
  c.unmount()
})

test("leaving during the countdown says the note wasn't posted and is a draft", async t => {
  mock.timers.enable({ apis: ["setInterval", "Date"] })
  t.after(() => mock.timers.reset())
  nav.start()
  const a = account(), c = await draw(ComposeScreen, { ctx: a.ctx })
  await c.type(c.first("textarea"), "left too soon")
  await c.press("Post")
  assert.match(c.text(), /Posting in/)
  c.unmount(); await settle()
  assert.equal(a.asked().length, 0)
  assert.equal(currentToasts().find(x => x.key === "compose-left")?.message, "Not posted. Your note is saved as a draft.")
})

const photoUp = { url: "https://media.example/x.png", sha256: "ab".repeat(32), mime: "image/png", size: 3 }
const KINDS = [
  ["article", ArticleCompose, { title: "T", summary: "", body: "Words" }, "Publish"],
  ["recipe", RecipeCompose, { ...EMPTY_RECIPE, title: "Eggs", ingredients: "2 eggs", directions: "Cook" }, "Publish"],
  ["poll", PollCompose, { ...emptyPoll(), question: "Q?", options: ["a", "b"] }, "Post"],
  ["highlight", HighlightCompose, { passage: "words to keep", link: "", comment: "" }, "Post"],
  ["listing", ListingCompose, { title: "Bike", price: "10", currency: "SATS", photos: [photoUp] }, "List it"],
]
for (const [kind, Screen, draft] of KINDS) {
  for (const answer of ["Discard", "Save Draft"]) {
    test(`${kind}: ${answer} while the signer still has it: approved later, it isn't stored or posted`, async () => {
      nav.start()
      let sign
      const a = account({ gate: new Promise(r => { sign = r }), draft: { [kind]: draft } })
      const c = await draw(Screen, { ctx: a.ctx })
      await submit(c)
      assert.equal(a.asked().length, 1, "the signer has it")
      await c.press("Cancel"); await c.press(answer)
      assert.equal(nav.backs, 1)
      c.unmount()
      sign(); await settle()
      assert.equal(a.stored.length, 0)
      assert.equal(a.published.length, 0)
      assert.equal(nav.backs, 1, "and no other page moves")
      assert.equal(a.drafts().has(kind), answer === "Save Draft")
    })
  }
}

for (const [kind, Screen, draft] of KINDS.slice(0, 2)) {
  test(`${kind}: a cover that didn't upload stops Publish, with everything still there`, async t => {
    nav.start()
    const server = mediaServer(t); server.take(false)
    const a = account({ draft: { [kind]: draft } }), c = await draw(Screen, { ctx: a.ctx })
    const input = c.root.all(n => n.localName === "input" && n.attributes.type === "file")[0]
    input.files = [picture()]
    await c.fire(input, "change"); await settle(8)
    await submit(c)
    assert.equal(a.asked().length, 0)
    assert.match(c.text(), /The cover photo didn't upload\. Retry it or remove it, then publish\./)
    c.unmount()
  })
}

for (const [kind, Screen, draft] of KINDS.slice(0, 2)) {
  for (const answer of ["Discard", "Save Draft"]) {
    test(`${kind}: ${answer} while the signer is asked about the cover: approved later, the cover isn't uploaded`, async t => {
      nav.start()
      const server = mediaServer(t), a = account({ draft: { [kind]: draft } }), signEvent = a.ctx.signer.signEvent
      let approve, asked = 0
      a.ctx.signer.signEvent = async e => { if (e.kind === 24242) { asked++; await new Promise(r => { approve = r }) } return signEvent(e) }
      const c = await draw(Screen, { ctx: a.ctx })
      const input = c.root.all(n => n.localName === "input" && n.attributes.type === "file")[0]
      input.files = [picture()]
      await c.fire(input, "change"); await settle(8)
      assert.equal(asked, 1, "the signer has it")
      await c.press("Cancel"); await c.press(answer)
      c.unmount()
      approve(); await settle(8)
      assert.equal(server.puts, 0)
      assert.equal(a.drafts().has(kind), answer === "Save Draft")
    })
  }

  test(`${kind}: a cover going up stops when it's removed, and when the page is left`, async t => {
    nav.start()
    const server = mediaServer(t), a = account({ draft: { [kind]: draft } }), c = await draw(Screen, { ctx: a.ctx })
    const pick = async () => { const input = c.root.all(n => n.localName === "input" && n.attributes.type === "file")[0]; input.files = [picture()]; await c.fire(input, "change"); await settle(8) }
    await pick(); assert.equal(server.puts, 1)
    await c.fire(c.root.all(n => n.localName === "button" && n.attributes["aria-label"] === "Remove cover photo")[0], "click")
    assert.equal(server.stopped, 1); assert.doesNotMatch(c.text(), /Didn't upload/)
    await pick(); c.unmount(); await settle()
    assert.equal(server.stopped, 2)
  })
}

test("listing: a photo that didn't upload stops List it and can be retried; one going up stops when the page is left", async t => {
  nav.start()
  const server = mediaServer(t)
  const a = account({ draft: { listing: KINDS[4][2] } }), c = await draw(ListingCompose, { ctx: a.ctx })
  const input = c.root.all(n => n.localName === "input" && n.attributes.type === "file")[0]
  const pick = async () => { input.files = [picture()]; await c.fire(input, "change"); await settle() }
  server.take(false)
  await pick(); await settle(8)
  await submit(c)
  assert.equal(a.asked().length, 0)
  assert.match(c.text(), /A photo didn't upload\. Retry it or remove it, then list it\./)
  const before = server.puts
  await c.press("Retry"); await settle(8)
  assert.ok(server.puts > before, "Retry sends it again")
  c.unmount()

  const held = mediaServer(t), d = await draw(ListingCompose, { ctx: a.ctx })
  const again = d.root.all(n => n.localName === "input" && n.attributes.type === "file")[0]
  again.files = [picture()]
  await d.fire(again, "change"); await settle(8)
  assert.equal(held.puts, 1)
  d.unmount(); await settle()
  assert.equal(held.stopped, 1)
})
