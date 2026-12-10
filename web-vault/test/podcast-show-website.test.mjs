// W2 (RESEARCH NV_XSS_CHECK_2026_12_10): an RSS show's "Show website" is the feed's own <channel><link>, which the
// feed's host writes. Only http(s) reaches the page's href.
import { test } from "node:test"
import assert from "node:assert/strict"
import fs from "node:fs"
import { feedWebsite } from "../src/readers/podcasts/podcast-episode-ref.js"

test("a feed's javascript: link never becomes Show website", () => {
  for (const link of ["javascript:alert(document.cookie)", " JaVaScRiPt:fetch('//x')", "\tjavascript:void(0)", "data:text/html,<script>1</script>", "vbscript:x", "nostr+walletconnect://x", "//evil.example", "/relative"]) {
    assert.equal(feedWebsite({ link }), null, link)
  }
  assert.equal(feedWebsite({}), null)
  assert.equal(feedWebsite(null), null)
  assert.equal(feedWebsite({ link: " https://show.example/ " }), "https://show.example/")
  assert.equal(feedWebsite({ link: "http://show.example/about" }), "http://show.example/about")
})

test("the show page takes the checked link, not the raw feed field", () => {
  const page = fs.readFileSync(new URL("../src/readers/podcasts/PodcastShowPage.jsx", import.meta.url), "utf8")
  assert.match(page, /link: feedWebsite\(st\.feed\)/)
  assert.doesNotMatch(page, /link: st\.feed\.link/)
})
