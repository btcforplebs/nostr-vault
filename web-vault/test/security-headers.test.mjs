// W1 (RESEARCH NV_XSS_CHECK_2026_12_10): one CSP, every host. src/security/headers.js is the source; nginx (which
// can't read it) must say the same string, index.html must carry the <meta>, and the build's nv-headers.json (what
// haven-go box.WebApp and server.mjs send) comes from hostHeaders().
import { test } from "node:test"
import assert from "node:assert/strict"
import fs from "node:fs"
import { vaultCsp, hostHeaders, TRUSTED_TYPES, HEADERS_FILE } from "../src/security/headers.js"
import { loaderCsp, LOADER_FILE } from "../src/napplet/csp.js"

const read = (rel) => fs.readFileSync(new URL(rel, import.meta.url), "utf8")
const nginx = read("../../website/nginx.conf")
const mapLine = (key) => nginx.split("\n").find(l => l.trimStart().startsWith(key))

test("nginx's /vault/ CSP is headers.js vaultCsp(), Trusted Types included", () => {
  const line = mapLine("~^/vault/ ")
  assert.ok(line, "no ~^/vault/ line in nginx.conf's $nv_csp map")
  assert.ok(line.includes(`"${vaultCsp()}";`), `nginx differs from src/security/headers.js:\n${line}\n"${vaultCsp()}"`)
  assert.ok(vaultCsp().endsWith(TRUSTED_TYPES))
  // The loader's own entry comes first (a map takes its first matching regex).
  assert.ok(nginx.indexOf("~^/vault/napplet-frame") < nginx.indexOf(line))
})

test("the policy runs no inline script, no eval, no plugin, and only the site may frame the app", () => {
  for (const box of [false, true]) {
    const csp = vaultCsp({ box })
    assert.match(csp, /script-src 'self' 'wasm-unsafe-eval';/)
    assert.doesNotMatch(csp, /script-src[^;]*'unsafe-(inline|eval)'/)
    assert.match(csp, /object-src 'none'/)
    assert.match(csp, /base-uri 'none'/)
    assert.match(csp, /frame-ancestors 'self'/)
    assert.match(csp, /require-trusted-types-for 'script'; trusted-types nv-napplet nv-sw$/)
  }
  // The box is plain http on the home network: only its network sources widen, never script-src.
  assert.match(vaultCsp({ box: true }), /connect-src 'self' https: wss: http:\/\/\*\.onion http: ws:/)
  assert.match(vaultCsp({ box: true }), /img-src 'self' https: data: blob: http:;/)
  assert.doesNotMatch(vaultCsp(), /\bws:|\bhttp: |\bhttp:;/)
})

test("index.html carries the policy as a <meta> before any script; the build fills it without frame-ancestors", () => {
  const html = read("../index.html")
  const meta = html.indexOf('<meta http-equiv="Content-Security-Policy" content="%NV_CSP%">')
  assert.ok(meta > 0, "index.html has no %NV_CSP% meta")
  assert.ok(meta < html.indexOf("<script"), "the CSP <meta> must come before the first script")
  const m = vaultCsp({ meta: true })
  assert.doesNotMatch(m, /frame-ancestors/)
  assert.equal(m, vaultCsp().replace("; frame-ancestors 'self'", ""))
  assert.doesNotMatch(vaultCsp({ meta: true, trusted: false }), /trusted-types/)
  const vite = read("../vite.config.js")
  assert.match(vite, /vaultCsp\(\{ box, nappletHost, meta: true, trusted: !dev \}\)/)
  assert.match(vite, /fileName: HEADERS_FILE, source: JSON\.stringify\(hostHeaders\(\{ box, nappletHost \}\)/)
})

test("the app may frame napplet origins (origin.js) and nothing else", () => {
  assert.match(vaultCsp(), /frame-src 'self' http:\/\/\*\.localhost:\*;/)
  assert.match(vaultCsp({ nappletHost: "nvapps.example" }), /frame-src 'self' http:\/\/\*\.localhost:\* https:\/\/\*\.nvapps\.example;/)
})

test("nv-headers.json: the four headers nginx sends, and the loader's own CSP on top", () => {
  for (const box of [false, true]) {
    const h = hostHeaders({ box })
    assert.deepEqual(Object.keys(h.headers).sort(), ["Content-Security-Policy", "Referrer-Policy", "X-Content-Type-Options", "X-Frame-Options"])
    assert.equal(h.headers["Content-Security-Policy"], vaultCsp({ box }))
    assert.equal(h.headers["X-Frame-Options"], "SAMEORIGIN")
    assert.equal(h.headers["X-Content-Type-Options"], "nosniff")
    assert.equal(h.headers["Referrer-Policy"], "no-referrer")
    assert.deepEqual(h.files, { [LOADER_FILE]: { "Content-Security-Policy": loaderCsp() } })
  }
  assert.equal(HEADERS_FILE, "nv-headers.json") // haven-go/internal/box/web_headers.go HeadersFile
  assert.match(read("../../haven-go/internal/box/web_headers.go"), /const HeadersFile = "nv-headers\.json"/)
  // nginx sends the same three alongside.
  for (const l of ["add_header X-Content-Type-Options nosniff always;", "add_header Referrer-Policy no-referrer always;"]) assert.ok(nginx.includes(l))
  assert.match(mapLine("~^/(relay|vault)/  SAMEORIGIN") ?? "", /SAMEORIGIN/)
})

// Tron's #3445 review (M1): the box opened at localhost puts outside napplets on n-<id>.localhost:PORT, and havend
// answers those from nv-headers.json's napplet part. Filled in, it must be exactly what server.mjs and vite dev send.
test("the build's napplet-origin template, filled in, is nappletOriginFile's headers; havend's fixture is current", async () => {
  const { nappletOriginFile, NAPPLET_SELF, NAPPLET_VAULT, SW_FILE } = await import("../src/napplet/csp.js")
  const host = "n-0123456789abcdef0123456789abcdef.localhost:8080"
  const vaultHosts = ["localhost:8080", "127.0.0.1:8080"]
  for (const box of [false, true]) {
    const { napplet } = hostHeaders({ box })
    assert.equal(napplet.base, box ? "/" : "/vault/")
    for (const file of [LOADER_FILE, SW_FILE]) {
      const filled = JSON.parse(JSON.stringify(napplet.files[file]).replaceAll(NAPPLET_SELF, `http://${host}`).replaceAll(NAPPLET_VAULT, vaultHosts.map(h => `http://${h}`).join(" ")))
      assert.deepEqual(filled, nappletOriginFile(`${napplet.base}${file}`, { host, vaultHosts, base: napplet.base }).headers, `${file} box=${box}`)
    }
    assert.match(napplet.files[LOADER_FILE]["Content-Security-Policy"], /frame-ancestors \{\{vault\}\}; sandbox allow-scripts allow-same-origin$/)
  }
  // haven-go's web_headers_test.go reads this copy of the box build's file; regenerate it when headers.js changes.
  assert.deepEqual(JSON.parse(read("../../haven-go/internal/box/testdata/nv-headers.json")), hostHeaders({ box: true }),
    "haven-go/internal/box/testdata/nv-headers.json is stale: rewrite it from hostHeaders({ box: true })")
})
