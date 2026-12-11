// Tapping the face beside a DM or group bubble opens that person's profile, the same #/profile/<pk> the feed opens.
import test from "node:test"
import assert from "node:assert/strict"
import { readFileSync } from "node:fs"
import { registerHooks } from "node:module"
import { fileURLToPath } from "node:url"
import { transformSync } from "rolldown/utils"

registerHooks({
  load(url, context, next) {
    if (url.endsWith(".css")) return { format: "module", source: "", shortCircuit: true }
    if (!url.endsWith(".jsx")) return next(url, context)
    const path = fileURLToPath(url)
    const { code, errors } = transformSync(path, readFileSync(path, "utf8"), { jsx: { runtime: "automatic", importSource: "preact" } })
    if (errors.length) throw new Error(errors.map(e => e.message).join("\n"))
    return { format: "module", source: code, shortCircuit: true }
  },
})
const { ChatFace, chatFaceHref } = await import("../src/components/ChatFace.jsx")
const PK = "a".repeat(64)

test("the chat face is a link to the sender's profile", () => {
  const el = ChatFace({ pubkey: PK, load: false })
  assert.equal(el.type, "a")
  assert.equal(el.props.href, `#/profile/${PK}`)
  assert.equal(el.props.class, "dm-face")
  assert.equal(el.props["aria-label"], "Open profile")
  assert.equal(el.props.children.props.pubkey, PK)
  assert.equal(el.props.children.props.load, false)
  assert.equal(chatFaceHref(PK), `#/profile/${PK}`)
})

test("DM and group rows draw their faces through ChatFace", () => {
  for (const f of ["ConversationScreen.jsx", "GroupChatScreen.jsx"]) {
    const src = readFileSync(new URL(`../src/screens/${f}`, import.meta.url), "utf8")
    assert.match(src, /<ChatFace pubkey=\{m\.from\}/, f)
    assert.doesNotMatch(src, /<span class="dm-face">/, f)
  }
})
