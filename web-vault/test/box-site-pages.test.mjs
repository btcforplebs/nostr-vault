// Learn and Docs on a box: it serves only the app, so both open nostrvault.app's pages.
import test from "node:test"
import assert from "node:assert/strict"
import { readFileSync } from "node:fs"
import { sitePage } from "../src/shell.js"

test("a box sends site pages to nostrvault.app; the site keeps its own", () => {
  assert.equal(sitePage("/docs/", true), "https://nostrvault.app/docs/")
  assert.equal(sitePage("/#about", true), "https://nostrvault.app/#about")
  assert.equal(sitePage("/docs/", false), "/docs/")
})

test("no screen links to the site's pages by a bare path", () => {
  for (const f of ["screens/SettingsScreen.jsx", "desktop/Sidebar.jsx", "napplet/SettingsPane.jsx"])
    assert.doesNotMatch(readFileSync(new URL(`../src/${f}`, import.meta.url), "utf8"), /(href=|\? )"\/(docs\/|#about)"/, f)
})
