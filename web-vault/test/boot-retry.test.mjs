// A boot the network broke starts again by itself (net/boot-retry.js; found by the follow-5 rerun, network cut at the tap).
import test from "node:test"
import assert from "node:assert/strict"
import { readFileSync } from "node:fs"
import { networkBootError, bootRetryWait, BOOT_RETRY_MS } from "../src/net/boot-retry.js"

test("network failures are told apart from the relay's own", () => {
  assert.ok(networkBootError(new TypeError("Failed to fetch dynamically imported module: http://x/vault/assets/wasm_exec-1.js")))
  assert.ok(networkBootError("Importing a module script failed.")) // Safari
  assert.ok(networkBootError("NetworkError when attempting to fetch resource.")) // Firefox
  assert.ok(!networkBootError("haven.wasm exited before registering its entry point"))
  assert.ok(!networkBootError("haven.wasm: HTTP 404"))
  assert.equal(bootRetryWait(0), BOOT_RETRY_MS[0]); assert.equal(bootRetryWait(50), BOOT_RETRY_MS.at(-1))
})

test("main.jsx re-runs the boot on a retry, only before Haven is up", () => {
  const main = readFileSync(new URL("../main.jsx", import.meta.url), "utf8")
  assert.match(main, /\}, \[session\?\.pubkey, bootTry, person === null\]\)/)
  assert.match(main, /if \(!error \|\| !networkBootError\(error\) \|\| vault\) return/)
  assert.match(main, /addEventListener\("online", again\)/)
})
