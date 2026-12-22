// The shell runtime: from a napplet's bytes (and its manifest, when it has one) to a running, answered frame.
// Order: artifact hash -> manifest check -> domains -> grant (asked once, kept per account) -> mount through the
// loader -> dispatch. Plan P1 (RESEARCH/NV_WEB_NAPPLET_PLAN.md §6); the pieces: manifest.js, policy.js, dispatch.js,
// bus.js, host.js.
import { mountNapplet, artifactHash, LOADER_PATH } from "./host.js"
import { parseManifest, checkArtifact, domainsFor, nappletKey, SHELL_DOMAINS } from "./manifest.js"
import { defaultGrant, outsideGrant } from "./policy.js"
import { createHandlers } from "./dispatch.js"
import { nappletOrigin, originSalt, accountScope } from "./origin.js"
import { themeHead } from "./theme.js"

/** A napplet with no manifest (a file the user picked): asks for every domain the shell has; the user trims it. */
export const localManifest = (name, hash, title = name, domains = SHELL_DOMAINS) => ({ kind: 0, publisher: "local", dTag: name, hash, required: ["shell"], optional: domains.filter(d => d !== "shell" && SHELL_DOMAINS.includes(d)), roles: [], intents: [], title })

/**
 * openNapplet({ html, manifestEvent?, name?, title?, firstParty?, container, grants, consent, makeDeps, loader?, onRevoke? })
 *   grants:   policy.js grantStore for the account.
 *   consent:  ({ ident, domains }) -> Promise<grant | null>: the user's answer the first time (GrantSheet's sheet).
 *   makeDeps: (grantSaver) -> deps for dispatch.js (shell-deps.js shellDeps).
 *   origin:   where it runs (origin.js; tests pass their own). An outside napplet runs only on its own origin, behind
 *             the loader's guards (P2): this site without a napplet host runs our own napplets only.
 *   account, installedAt: for an outside napplet, whose card this is: its origin is that account's own (origin.js
 *             accountScope, salt kept in saltStore), so accounts in one browser never share its saved data.
 * -> { ident, grant, domains, mounted } or throws (bad manifest, wrong hash, can't run here, the user said no).
 */
export async function openNapplet({ html, manifestEvent, name = "napplet", title, firstParty = false, domains: only, container, grants, consent, makeDeps, loader = new URL(LOADER_PATH, document.baseURI).href, onRevoke, origin, account, installedAt, saltStore = globalThis.localStorage }) {
  const hash = await artifactHash(html)
  if (!origin && !firstParty) {
    if (!nappletOrigin(hash)) throw new Error("This site can't wall off an outside napplet yet (no napplet host), so it won't open one.")
    if (!account || !saltStore) throw new Error("An outside napplet opens only as one account's card (its storage is kept per account).")
    origin = nappletOrigin(hash, { scope: await accountScope(hash, originSalt(saltStore, account), installedAt) })
  }
  origin ??= nappletOrigin(hash)
  if (!origin && !firstParty) throw new Error("This site can't wall off an outside napplet yet (no napplet host), so it won't open one.")
  const manifest = manifestEvent ? parseManifest(manifestEvent) : localManifest(name, hash, title, firstParty && only ? only : undefined)
  if (manifestEvent) checkArtifact(manifest, hash)
  const asked = domainsFor(manifest)
  const ident = { publisher: firstParty ? "nostr-vault" : manifest.publisher, dTag: manifest.dTag, hash, title: manifest.title }
  const key = nappletKey(ident)
  // First-party comes from the bytes being ours (the caller's built-in list), never from a saved grant.
  const saved = firstParty ? null : grants.get(key)
  let grant = firstParty ? defaultGrant({ firstParty: true, domains: asked }) : saved && outsideGrant(saved)
  if (!grant) {
    const said = await consent({ ident, domains: asked })
    if (!said) throw new Error("not opened: the user said no")
    grant = outsideGrant({ domains: said.domains })
    grants.set(key, grant)
  }
  const domains = ["shell", ...asked.filter(d => d !== "shell" && grant.domains.includes(d))]
  const deps = makeDeps(g => grants.set(key, g))
  const { handlers, close } = createHandlers({ ident, grant, domains, deps })
  let mounted = null
  // The theme (theme.js), for a napplet given it: in the document before its first paint, then theme.changed on every
  // change, so a page in Light is never black for a frame and follows Mode and the accent with no reload.
  const themed = domains.includes("theme") && typeof deps.theme === "function"
  let stopTheme = null, gone = false
  mounted = await mountNapplet({
    html, dTag: ident.dTag, domains, handlers, container, loader, origin: origin || undefined, needGuards: !firstParty, outside: !firstParty, title: ident.title, expectHash: hash,
    // Only ours: the block outranks a napplet's own :root, and an outside napplet styles itself (it still gets theme.get
    // and theme.changed, and follows if it wants).
    head: themed && firstParty ? themeHead(deps.theme()) : "",
    onClose: () => { gone = true; stopTheme?.(); close(); if (mounted) deps.bus.forget(mounted.napplet) },
    onRevoke,
  })
  if (themed && deps.themeChanges && !gone) stopTheme = deps.themeChanges(() => mounted.send({ type: "theme.changed", theme: deps.theme() }))
  return { ident, grant, domains, mounted }
}
