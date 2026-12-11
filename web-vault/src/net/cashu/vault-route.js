// The in-page Vault's /private route, where the built-in wallet's NIP-60 events live (design §2a pick b), and the
// quiet "bring the Vault copy up to date" every change to the wallet ends with (the iPhone's walletChanged).
import { routeClient, deviceKey } from "../../haven/vault.js"
import { actionContext } from "../actions.js"
import { cashuEngine } from "./engine.js"
import { publishWallet } from "./setup.js"

const routes = new WeakMap() // vault -> its /private client
export function privateRoute(vault) {
  if (!routes.has(vault)) routes.set(vault, routeClient(vault.haven, "/private", deviceKey()))
  return routes.get(vault)
}

/** Send what the engine plans to the Vault for the signed-in account. -> publishWallet's result, or null when it
 *  can't run here (no in-page Vault, no signer). */
export async function walletChanged(ctx = actionContext()) {
  const me = ctx?.session?.pubkey
  if (!me || !ctx?.vault?.haven || !ctx.signer) return null
  const engine = await cashuEngine(me)
  return publishWallet({ engine, vault: privateRoute(ctx.vault), signer: ctx.signer, me,
    held: () => actionContext()?.session?.pubkey === me })
}
