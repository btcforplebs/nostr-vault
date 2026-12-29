// A .fips address is never a link in the web app, on any port: a click goes to the normal browser and would send the
// name, and the npub in it, to DNS. It is drawn as plain text wherever another link would be clickable.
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
const { meshHost } = await import("../src/net/mesh-host.js")
const { linksIn } = await import("../src/net/search.js")
const { links } = await import("../src/net/vault-search.js")
const { LinkRow } = await import("../src/screens/SearchResults.jsx")
const { Row } = await import("../src/screens/VaultSearch.jsx")
const { linkUrls, plainText } = await import("../src/components/CondensedNote.jsx")
const { parseInline } = await import("../src/readers/longform.js")
const { splitMedia } = await import("../src/readers/live-chat.js")
const { linkTarget } = await import("../src/napplet/reader-intents.js")
const { noteParts } = await import("../thread-page/page.js")

const HOST = "npub1qqxjlqqqlr465efdc65pdqjzlm0tew3f3ca34u6p4yh6yn0edu6s79wkc6.fips"
const MESH = [`http://${HOST}`, `http://${HOST}/`, `http://${HOST}:8080/page?x=1`, `https://${HOST.toUpperCase()}:443/a`, `http://${HOST}./x`]
const WEB = ["https://example.com/a", "https://fips.example.com", "https://x.fips.example.com:8080/", "https://example.com/x.fips", "https://x.fipsy"]
const note = content => ({ id: "a".repeat(64), pubkey: "b".repeat(64), kind: 1, created_at: 1, tags: [], content })
const hrefs = (node, out = []) => {
  if (Array.isArray(node)) node.forEach(n => hrefs(n, out))
  else if (node && typeof node === "object") { if (node.props?.href) out.push(node.props.href); hrefs(node.props?.children, out) }
  return out
}

test("the host rule: any port, any case, punctuation after it; not a name that only contains .fips", () => {
  for (const url of [...MESH, `http://${HOST}),`, `http://${HOST}:8080).`, `http://${HOST}**`]) assert.equal(meshHost(url), true, url)
  for (const url of [...WEB, "", null, "hello.fips"]) assert.equal(meshHost(url), false, String(url))
})

test("Search → Links: a .fips row is text, any other row still opens", () => {
  for (const url of MESH) {
    const [l] = linksIn([note(`see ${url} now`)])
    assert.equal(l.url, url)
    const row = LinkRow({ link: l })
    assert.deepEqual(hrefs(row), [], url)
    assert.match(JSON.stringify(row), new RegExp(HOST, "i"), "still shown")
  }
  assert.deepEqual(hrefs(LinkRow({ link: linksIn([note(`(http://${HOST}:8080).`)])[0] })), [])
  for (const url of WEB) assert.deepEqual(hrefs(LinkRow({ link: linksIn([note(url)])[0] })), [url])
})

test("Vault search → Links: a .fips row is text, and its note is still a tap away", () => {
  const thread = `#/thread/${"a".repeat(64)}`
  for (const url of MESH) assert.deepEqual(hrefs(Row({ kind: "links", item: links([note(url)])[0] })), [thread], url)
  assert.deepEqual(hrefs(Row({ kind: "links", item: links([note(WEB[0])])[0] })), [WEB[0], thread])
})

test("a condensed line keeps a .fips address in its text, with no link chip for it", () => {
  const n = note(`look ${MESH[2]} and ${WEB[0]}`)
  assert.deepEqual(linkUrls(n), [WEB[0]])
  assert.equal(plainText(n.content), `look ${MESH[2]} and`)
})

test("an article: bare and named .fips links are text, the address shown", () => {
  const parts = parseInline(`a ${MESH[2]} b [my site](${MESH[0]}) c [web](${WEB[0]})`)
  assert.deepEqual(parts.filter(p => p.type === "link").map(p => p.url), [WEB[0]])
  assert.ok(parts.some(p => p.type === "text" && p.text === `my site (${MESH[0]})`))
})

test("live chat, the Reader's links and the shared post page", () => {
  const photo = `http://${HOST}:8080/p.jpg`
  assert.deepEqual(splitMedia(`hi ${photo}`), { text: `hi ${photo}`, media: [] })
  assert.equal(linkTarget(MESH[2]), null)
  assert.equal(linkTarget(WEB[0]), WEB[0])
  const { parts, media } = noteParts(`see ${MESH[2]} ${photo}`, [["imeta", `url https://${HOST}/q.jpg`]])
  assert.deepEqual(media, [])
  assert.ok(parts.every(p => p.type === "text"))
})

test("link cards, profile websites, sign-in pages, files and podcast pages ask the same rule", () => {
  for (const f of ["components/LinkCard", "components/ProfileHeader", "components/AuthPrompt", "screens/BlossomGallery", "readers/podcasts/PodcastEpisodePage", "readers/podcasts/PodcastShowPage"])
    assert.match(readFileSync(new URL(`../src/${f}.jsx`, import.meta.url), "utf8"), /mesh(Host|Away)\([^)]+\)( \?|\) return| &&)/, f)
})
