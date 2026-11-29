// W-O11 (RESEARCH/NV_RELAYS_PAGE_PLAN_2026_11_29.md, Logen's yes to question 2): the profile picture's menu has App
// settings, Mesh settings and Relay settings rows above the accounts, and opens with one account too.
import test from "node:test"
import assert from "node:assert/strict"
import { registerHooks } from "node:module"
import { readFileSync } from "node:fs"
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
const { MENU_SETTINGS } = await import("../src/components/AccountSwitch.jsx")

test("the profile menu: App settings, Mesh settings and Relay settings, each opening its page", () => {
  assert.deepEqual(MENU_SETTINGS.map(m => [m.title, m.href]), [["App settings", "#/settings"], ["Mesh settings", "#/settings/relay-access"], ["Relay settings", "#/settings/relays"]])
  const src = readFileSync(new URL("../src/components/AccountSwitch.jsx", import.meta.url), "utf8")
  assert.ok(!/loadAccounts\(\)\.length > 1/.test(src), "the menu opens with one account too")
})
