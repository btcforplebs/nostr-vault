// Box screen, Update: the running version, and whether there is a newer one. The box looks when asked, checks that the
// release is signed and its package is the signed one, and answers the command for this system (box/api-update.js). It
// installs nothing: the owner runs the command. `state`: the status call's { value } | { error }.
import { useEffect, useRef, useState } from "preact/hooks"
import { copyText } from "../../net/copy-text.js"
import { bytes } from "../format.js"
import { Part, Row } from "./Parts.jsx"

export function UpdateSection({ api, state }) {
  const status = state?.value
  return (
    <Part title="Update" state={state}>
      {status && <Update api={api} version={status.version} store={STORES[status.update_via]} />}
    </Part>
  )
}

const RELEASES = "https://github.com/btcforplebs/nostr-vault/releases"
// NV_UPDATE_VIA: a store installed the box and updates it; the box then answers { state: "managed", via }.
const STORES = { startos: "the StartOS Marketplace", umbrel: "the Umbrel App Store" }
const POLL_MS = 1500

/** A release's page, only when it is one of ours. */
const releasePage = page => (typeof page === "string" && page.startsWith(`${RELEASES}/tag/`) ? page : RELEASES)
/** "v3.5.4-linux" or "3.5.4+10050" -> "3.5.4". */
const short = v => /\d+\.\d+\.\d+/.exec(v ?? "")?.[0] ?? v

// What to say when there is no command. `bad`: someone may be handing out a package that isn't ours.
const WORDS = {
  current: () => ({ text: "You have the newest version." }),
  noPackage: r => ({ text: `Version ${short(r.version)} is out and signed by us, but your vault doesn't know which package this system takes. Get it from the release page.`, link: true }),
  unsigned: r => ({ text: `Version ${short(r.tag)} is out, but your vault can't check that it's ours, so it gives no command. You can read about it on the release page.`, link: true }),
  badSignature: r => ({ text: `Don't install version ${short(r.tag)}. Its signature isn't ours.`, bad: true }),
  badFile: r => ({ text: `Don't install version ${short(r.version)}. The package on the release page isn't the one we signed.`, bad: true }),
  unreachable: () => ({ text: "Couldn't check for updates: GitHub didn't answer. Try again in a while.", bad: true }),
}

function Update({ api, version, store: given }) {
  const [res, setRes] = useState(null)
  const [error, setError] = useState("")
  const [hookMsg, setHookMsg] = useState("")
  const live = useRef(true)
  const say = e => live.current && setError(String(e?.message ?? e))
  // The last check's answer, if the box still has one; never starts a check.
  useEffect(() => {
    live.current = true
    if (!given) api.updateState().then(r => live.current && setRes(r), say)
    return () => { live.current = false }
  }, [api, given])
  const checking = res?.state === "checking"
  useEffect(() => {
    if (!checking) return
    const t = setInterval(() => api.updateState().then(r => { if (live.current) { setRes(r); setError("") } }, say), POLL_MS)
    return () => clearInterval(t)
  }, [api, checking])

  const check = () => { setError(""); setRes({ state: "checking" }); api.checkUpdate().then(r => live.current && setRes(r), e => { if (live.current) setRes(null); say(e) }) }
  const runHook = () => api.update().then(r => live.current && setHookMsg(r.started ? "Update started." : "This box has no update program."), say)
  const store = given ?? (res?.state === "managed" ? STORES[res.via] ?? "the app store that installed it" : null)
  const words = WORDS[res?.state]?.(res)
  return (
    <div class="settings-rows">
      <Row label="Running" value={version ? `Version ${version}` : "—"} />
      {store ? <p class="muted small box-pad">Updates come from {store}: update Nostr Vault there.</p>
        : <>
          <button type="button" class="settings-row box-action" disabled={checking} aria-busy={checking || undefined} onClick={check}>{checking ? "Checking…" : "Check for update"}</button>
          {checking && <p class="muted small box-pad" role="status">Your vault is looking for a newer version. If there is one, it downloads the package to check it, so this can take a few minutes.</p>}
          {words && <p class={`small box-pad ${words.bad ? "error" : "muted"}`} role={words.bad ? "alert" : "status"}>{words.text}{words.link && <> <a href={releasePage(res.page)} target="_blank" rel="noopener noreferrer">Release page</a></>}</p>}
          {res?.state === "available" && <Newer r={res} />}
          {res?.hook && <button type="button" class="settings-row box-action" onClick={runHook}>Run this box's update program</button>}
          {hookMsg && <p class="muted small box-pad" role="status">{hookMsg}</p>}
        </>}
      {error && <p class="small box-pad error" role="alert">{error}</p>}
    </div>
  )
}

// Where and how to run the command, by the system the box found.
const HOW = {
  alpine: "Run this as root on the computer your vault runs on:",
  flatpak: "Run this in a terminal on this computer, then quit Nostr Vault from its tray icon and open it again:",
  docker: "Run this in the folder with your compose.yml, on the computer your vault runs on:",
}

function Newer({ r }) {
  const shown = useRef(null)
  const [copied, setCopied] = useState("")
  const copy = async () => { setCopied((await copyText(r.command, shown.current)) ? "Copied" : "Selected: copy it by hand"); setTimeout(() => setCopied(""), 2000) }
  return (
    <div class="box-update">
      <Row label="New version" value={`Version ${r.version}`} />
      {r.runningUnknown && <p class="muted small box-pad">Your vault doesn't know its own version number, so it can't tell if this one is newer.</p>}
      {r.notes && <><p class="small box-pad box-update-head">What's new</p><p class="small box-pad box-update-notes">{r.notes}</p></>}
      <p class="small box-pad box-update-head">To update</p>
      <p class="muted small box-pad">{HOW[r.system] ?? "Run this in a terminal on the computer your vault runs on:"}</p>
      <pre class="box-update-command" ref={shown}>{r.command}</pre>
      <div class="box-buttons box-pad"><button type="button" class="small" onClick={copy}>{copied || "Copy command"}</button></div>
      <p class="muted small box-pad">{r.system === "docker" ? "Signed by us." : `Signed by us, and the package matches (${bytes(r.size)}). The command checks it again before it installs.`} Your vault, owner and port stay. There is no automatic way back to the old version.</p>
    </div>
  )
}
