// The message hold bar (BubbleReact.jsx) in Apple's and Android's order: emoji, More emoji, Reply, Copy; and Copy's
// clipboard + "Copied" pill (copy-message.js). No relay, no key: nothing is published.
import test from "node:test"
import assert from "node:assert/strict"
import { registerHooks } from "node:module"
import { readFileSync } from "node:fs"
import { fileURLToPath } from "node:url"
import { transformSync } from "rolldown/utils"

registerHooks({ load(url, context, next) {
  if (!url.endsWith(".jsx")) return next(url, context)
  const { code } = transformSync(fileURLToPath(url), readFileSync(fileURLToPath(url), "utf8"), { jsx: { runtime: "automatic", importSource: "preact" } })
  return { format: "module", source: code, shortCircuit: true }
} })
const { copyMessage } = await import("../src/components/copy-message.js")
const src = name => readFileSync(new URL(`../src/${name}`, import.meta.url), "utf8")

test("Copy puts the text on the clipboard and says Copied", async () => {
  const wrote = [], pills = []
  const ok = await copyMessage("hello there", { clip: { writeText: async t => { wrote.push(t) } }, toast: t => pills.push(t) })
  assert.equal(ok, true)
  assert.deepEqual(wrote, ["hello there"])
  assert.equal(pills[0].message, "Copied")
  assert.equal(pills[0].tone, "success")
})

test("Copy without clipboard access says why, never throws", async () => {
  const pills = []
  assert.equal(await copyMessage("x", { clip: undefined, toast: t => pills.push(t) }), false)
  assert.equal(await copyMessage("x", { clip: { writeText: async () => { throw new Error("denied") } }, toast: t => pills.push(t) }), false)
  assert.equal(pills.length, 2)
  assert.ok(pills.every(p => p.tone === "error" && /^Couldn't copy/.test(p.message)))
})

test("hold bar order: emoji, More emoji, Reply, Copy; emoji labelled React X", () => {
  const s = src("components/BubbleReact.jsx")
  const at = k => { const i = s.indexOf(k); assert.ok(i > 0, k); return i }
  const order = [at("TAPBACK.map(e =>"), at('aria-label="More emoji"'), at('aria-label="Reply"'), at('aria-label="Copy"')]
  assert.deepEqual([...order].sort((a, b) => a - b), order)
  assert.match(s, /`React \$\{e\}`/)
  assert.doesNotMatch(s, /More reactions/)
})

test("right-click opens the same bar, and both chats pass the text for Copy", () => {
  assert.match(src("components/BubbleReact.jsx"), /onContextMenu: e => \{ e\.preventDefault\(\); clear\(\); setOpen\(true\) \}/)
  assert.match(src("screens/GroupChatScreen.jsx"), /copyText=\{m\.text\}/)
  assert.match(src("screens/ConversationScreen.jsx"), /copyText=\{m\.content\}/)
})
