// One-to-one DM "not delivered" lines match Apple DMDelivery: no relays, all timed out, none took it.
import test from "node:test"
import assert from "node:assert/strict"
import { notDeliveredText, RELAY_TIMEOUT } from "../src/net/dm-delivery.js"

test("no relays, all timed out, or refused (a mix with a timeout counts as refused)", () => {
  assert.equal(notDeliveredText([]), "Not delivered: no relays found for them.")
  assert.equal(notDeliveredText([{ ok: false, message: RELAY_TIMEOUT }, { ok: false, message: RELAY_TIMEOUT }]), "Not delivered: their relays didn't answer.")
  assert.equal(notDeliveredText([{ ok: false, message: "blocked" }]), "Not delivered: none of their 1 relay took it.")
  assert.equal(notDeliveredText([{ ok: false, message: RELAY_TIMEOUT }, { ok: false, message: "closed" }]), "Not delivered: none of their 2 relays took it.")
})
