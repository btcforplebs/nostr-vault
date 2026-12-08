// The join screen's member warning (Logen 2026-12-08, components/GroupMemberWebWarning.jsx): members outside your web
// and people you blocked or muted, judged with the one gate before you join. Apple twin: GroupMemberWebCheckTests.swift.
import test from "node:test"
import assert from "node:assert/strict"
import { registerHooks } from "node:module"
import { readFileSync } from "node:fs"
import { fileURLToPath } from "node:url"
import { transformSync } from "rolldown/utils"
import { gateWeb, judge } from "../src/net/web-gate.js"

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
const { memberWebCounts, memberWebLine } = await import("../src/components/GroupMemberWebWarning.jsx")

const key = c => c.repeat(64)
const [me, friend, stranger, hop3, blocked, muted] = ["a", "b", "c", "d", "e", "f"].map(key)
const blocks = Object.assign(new Set([blocked, muted]), { words: [], hashtags: new Set(), threads: new Set() })
const web = gateWeb({ own: [me], web: [friend], loose: [hop3], blocked: blocks })
// The same call useWebTrust makes: reach "web", no extra always-shown keys.
const verdict = pk => judge({ signer: pk, related: [], muted: [], refs: [] }, web)

test("counts outside (hop 3 included) and blocked, never me or friends", () => {
  const c = memberWebCounts([me, friend, stranger, hop3, blocked, muted], verdict)
  assert.deepEqual(c, { outside: 2, blocked: 2 })
  assert.equal(memberWebLine(c), "2 members are outside your web · 2 people you blocked or muted are here")
})

test("uppercase and duplicate members count once", () => {
  const c = memberWebCounts([stranger, stranger.toUpperCase(), me.toUpperCase()], verdict)
  assert.deepEqual(c, { outside: 1, blocked: 0 })
  assert.equal(memberWebLine(c), "1 member is outside your web")
})

test("one blocked person alone", () => {
  assert.equal(memberWebLine(memberWebCounts([friend, blocked], verdict)), "1 person you blocked or muted is here")
})

test("everyone inside: no warning", () => {
  assert.equal(memberWebLine(memberWebCounts([me, friend], verdict)), "")
})

test("a hidden member list is null, never clear", () => {
  assert.equal(memberWebCounts(null, verdict), null)
  assert.equal(memberWebCounts(undefined, verdict), null)
})
